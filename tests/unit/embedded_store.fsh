import { spawnSync } from "std:child_process";
import {
  mkdtempSync,
  readFileSync,
  rmSync,
  statSync,
  unlinkSync,
  writeFileSync,
} from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import {
  EmbeddedStore,
  SqliteReader,
  parseSqliteHeader,
} from "../../src/std/modules/embedded_store.fsh";

function decode(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes.slice());
}

function pad4(n: i64): string {
  const s = String(n);
  if (s.length >= 4) return s;
  return "0".repeat(4 - s.length) + s;
}

function assertEqI64(actual: i64, expected: i64, label: string): void {
  assert(
    actual === expected,
    `${label}: expected ${expected}, got ${actual}`,
  );
}

function assertEqStr(actual: string, expected: string, label: string): void {
  assert(
    actual === expected,
    `${label}: expected "${expected}", got "${actual}"`,
  );
}

test("B-tree splits, updates, overflow values, scans, merges, and freelist reuse across 700 keys", () => {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-embedded-store-btree-"));
    const dbPath = join(dir, "btree.db");
    // Use 512-byte pages with 700 keys to force 3-level splits and merges.
    let store = EmbeddedStore.open(dbPath, {
      pageSize: 512,
      autoCheckpointFrames: 0,
    });
    try {
      // Insert 700 keys in pseudo-shuffled order inside a single transaction.
      store.begin();
      for (let i: i64 = 0; i < 700; i++) {
        const k = (i * 137) % 700;
        store.set(`key:prefix:${pad4(k)}`, `val-payload-${pad4(k)}`);
      }
      store.commit();

      assertEqI64(store.count(), 700, "count after 700 inserts");
      assert(
        store.treeHeight() >= 3,
        `expected treeHeight >= 3 for 700 keys on 512B pages, got ${store.treeHeight()}`,
      );

      for (let i: i64 = 0; i < 700; i++) {
        const got = store.getText(`key:prefix:${pad4(i)}`);
        assert(got !== null, `missing key key:prefix:${pad4(i)}`);
        assertEqStr(got!, `val-payload-${pad4(i)}`, `value for key:prefix:${pad4(i)}`);
      }
      assert(!store.has("key:prefix:9999"), "missing key should return false");

      // Overwrite keys with large overflow values (> inline limit) and verify round-trip.
      const bigVal = "X".repeat(1400);
      store.put("key:prefix:0010", bigVal);
      store.put("key:prefix:0200", bigVal + "-tail");
      assertEqI64(store.count(), 700, "count unchanged after overwrites");
      assertEqStr(store.getText("key:prefix:0010")!, bigVal, "overflow value 0010");
      assertEqStr(
        store.getText("key:prefix:0200")!,
        bigVal + "-tail",
        "overflow value 0200",
      );

      // Shrink overflow value back to inline to exercise overflow freelist reclamation.
      store.put("key:prefix:0010", "small-again");
      assertEqStr(store.getText("key:prefix:0010")!, "small-again", "shrunk value 0010");
      assert(
        store.freelistCount() > 0,
        "freeing overflow chain should populate freelist",
      );

      // Range scan (forward, reverse, limit) and prefix scan.
      const rangeFwd = store.scanText({ start: "key:prefix:0100", end: "key:prefix:0110" });
      assertEqI64(rangeFwd.length as i64, 10, "rangeFwd length");
      assertEqStr(rangeFwd[0]!.key, "key:prefix:0100", "rangeFwd first");
      assertEqStr(rangeFwd[9]!.key, "key:prefix:0109", "rangeFwd last");

      const rangeRev = store.scanText({
        start: "key:prefix:0100",
        end: "key:prefix:0110",
        reverse: true,
        limit: 3,
      });
      assertEqI64(rangeRev.length as i64, 3, "rangeRev length");
      assertEqStr(rangeRev[0]!.key, "key:prefix:0109", "rangeRev first");
      assertEqStr(rangeRev[2]!.key, "key:prefix:0107", "rangeRev third");

      const prefixScan = store.scanText({ prefix: "key:prefix:035" });
      assertEqI64(prefixScan.length as i64, 10, "prefixScan length");
      assertEqStr(prefixScan[0]!.key, "key:prefix:0350", "prefixScan first");
      assertEqStr(prefixScan[9]!.key, "key:prefix:0359", "prefixScan last");

      // Delete 685 keys to trigger leaf borrows, leaf merges, interior merges, and root collapse.
      store.begin();
      for (let i: i64 = 15; i < 700; i++) {
        const removed = store.delete(`key:prefix:${pad4(i)}`);
        assert(removed, `expected delete of key:prefix:${pad4(i)} to return true`);
      }
      store.commit();

      assertEqI64(store.count(), 15, "count after 685 deletes");
      assert(
        !store.delete("key:prefix:0300"),
        "deleting already-deleted key should return false",
      );
      assert(
        store.treeHeight() <= 2,
        `expected treeHeight to shrink after 685 deletes, got ${store.treeHeight()}`,
      );
      assert(
        store.freelistCount() > 0,
        "deleted B-tree pages should be placed on freelist",
      );

      const remaining = store.scanText();
      assertEqI64(remaining.length as i64, 15, "remaining scan count");
      for (let i: i64 = 0; i < 15; i++) {
        assertEqStr(
          remaining[i as usize]!.key,
          `key:prefix:${pad4(i)}`,
          `remaining key ${i}`,
        );
      }

      // Re-insert 200 keys and verify freelist reuse keeps pageCount bounded.
      const pagesBeforeReinsert = store.pageCount();
      store.begin();
      for (let i: i64 = 15; i < 215; i++) {
        store.set(`key:prefix:${pad4(i)}`, `re-${pad4(i)}`);
      }
      store.commit();
      assertEqI64(store.count(), 215, "count after re-insert");
      assert(
        store.pageCount() <= pagesBeforeReinsert + 4,
        `expected freelist reuse (before=${pagesBeforeReinsert}, after=${store.pageCount()})`,
      );
      for (let i: i64 = 15; i < 215; i++) {
        assertEqStr(
          store.getText(`key:prefix:${pad4(i)}`)!,
          `re-${pad4(i)}`,
          `re-inserted key:prefix:${pad4(i)}`,
        );
      }
    } finally {
      store.close();
    }
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
});

test("transactions: commit, rollback, error guards, and read-only mode", () => {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-embedded-store-tx-"));
    const dbPath = join(dir, "tx.db");
    let store = EmbeddedStore.open(dbPath, { autoCheckpointFrames: 0 });
    try {
      store.set("a", "1");
      store.set("b", "2");

      // Explicit transaction with rollback restores state completely.
      store.begin();
      assert(store.inTransaction(), "should be in transaction");
      store.set("a", "modified");
      store.set("c", "3");
      store.delete("b");
      assertEqStr(store.getText("a")!, "modified", "uncommitted update visible");
      assertEqStr(store.getText("c")!, "3", "uncommitted insert visible");
      assert(store.get("b") === null, "uncommitted delete visible");

      // Nested begin must throw.
      let nestedThrew = false;
      try {
        store.begin();
      } catch (_e) {
        nestedThrew = true;
      }
      assert(nestedThrew, "nested begin() must throw");

      store.rollback();
      assert(!store.inTransaction(), "should not be in transaction after rollback");
      assertEqI64(store.count(), 2, "count restored after rollback");
      assertEqStr(store.getText("a")!, "1", "a restored after rollback");
      assertEqStr(store.getText("b")!, "2", "b restored after rollback");
      assert(store.get("c") === null, "c absent after rollback");

      // Commit/rollback outside transaction must throw.
      let commitThrew = false;
      try {
        store.commit();
      } catch (_e) {
        commitThrew = true;
      }
      assert(commitThrew, "commit() outside tx must throw");

      let rollbackThrew = false;
      try {
        store.rollback();
      } catch (_e) {
        rollbackThrew = true;
      }
      assert(rollbackThrew, "rollback() outside tx must throw");

      // Explicit commit persists.
      store.begin();
      store.set("a", "10");
      store.set("d", "40");
      store.commit();
    } finally {
      store.close();
    }

    // Read-only open sees committed WAL data and rejects writes.
    let ro = EmbeddedStore.open(dbPath, { readOnly: true });
    try {
      assertEqStr(ro.getText("a")!, "10", "ro sees committed a");
      assertEqStr(ro.getText("b")!, "2", "ro sees committed b");
      assertEqStr(ro.getText("d")!, "40", "ro sees committed d");
      let writeThrew = false;
      try {
        ro.set("x", "y");
      } catch (_e) {
        writeThrew = true;
      }
      assert(writeThrew, "read-only store must reject writes");
    } finally {
      ro.close();
    }
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
});

test("WAL crash recovery without checkpoint and checkpoint compaction", () => {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-embedded-store-wal-"));
    const dbPath = join(dir, "wal.db");
    const walPath = `${dbPath}-wal`;

    // Write 120 keys across multiple transactions with auto-checkpoint disabled.
    let store1 = EmbeddedStore.open(dbPath, {
      pageSize: 4096,
      autoCheckpointFrames: 0,
    });
    try {
      for (let batch: i64 = 0; batch < 4; batch++) {
        store1.begin();
        for (let i: i64 = 0; i < 30; i++) {
          const idx = batch * 30 + i;
          store1.set(`row:${pad4(idx)}`, `payload-${idx}`);
        }
        store1.commit();
      }
      assert(store1.walFrameCount() > 0, "WAL should hold committed frames");
      // Main DB file should still be at initial 2-page size (8192 bytes).
      assertEqI64(statSync(dbPath).size, 8192, "main DB untouched before checkpoint");
    } finally {
      store1.close();
    }

    // Reopen without checkpoint: all 120 keys must recover from WAL.
    let store2 = EmbeddedStore.open(dbPath, {
      pageSize: 4096,
      autoCheckpointFrames: 0,
    });
    try {
      assertEqI64(store2.count(), 120, "recovered count from WAL");
      assert(store2.walFrameCount() > 0, "WAL frames still present before checkpoint");
      for (let i: i64 = 0; i < 120; i++) {
        assertEqStr(
          store2.getText(`row:${pad4(i)}`)!,
          `payload-${i}`,
          `recovered row:${pad4(i)}`,
        );
      }

      // Checkpoint compacts WAL into main DB file and resets WAL to 32-byte header.
      const stats = store2.checkpoint();
      assert(stats.framesCheckpointed > 0, "checkpointed frame count > 0");
      assertEqI64(stats.checkpointSeq, 1, "checkpointSeq incremented");
      assertEqI64(store2.walFrameCount(), 0, "WAL frame count reset to 0");
      assertEqI64(statSync(walPath).size, 32, "WAL truncated to 32-byte header");
      assert(
        statSync(dbPath).size >= stats.dbPages * 4096,
        "main DB file grew to hold checkpointed pages",
      );
    } finally {
      store2.close();
    }

    // Remove WAL completely after checkpoint and verify main DB alone has all data.
    unlinkSync(walPath);
    let store3 = EmbeddedStore.open(dbPath, {
      pageSize: 4096,
      autoCheckpointFrames: 0,
    });
    try {
      assertEqI64(store3.count(), 120, "count after WAL removal post-checkpoint");
      assertEqStr(store3.getText("row:0000")!, "payload-0", "first row intact");
      assertEqStr(store3.getText("row:0119")!, "payload-119", "last row intact");
      // Verify page 1 carries a valid SQLite3 100-byte header.
      const hdr = parseSqliteHeader(readFileSync(dbPath));
      assertEqI64(hdr.pageSize, 4096, "header pageSize");
      assertEqI64(hdr.writeVersion, 2, "header WAL writeVersion");
      assertEqI64(hdr.readVersion, 2, "header WAL readVersion");
      assertEqI64(hdr.textEncoding, 1, "header UTF-8 textEncoding");
    } finally {
      store3.close();
    }
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
});

test("corrupted WAL frame and uncommitted WAL tail rejection", () => {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-embedded-store-corrupt-"));
    const dbPath = join(dir, "corrupt.db");
    const walPath = `${dbPath}-wal`;

    let tx1EndSize: i64 = 0;
    let store1 = EmbeddedStore.open(dbPath, {
      pageSize: 4096,
      autoCheckpointFrames: 0,
    });
    try {
      store1.set("tx1", "good-v1");
      tx1EndSize = statSync(walPath).size;
      store1.set("tx2", "will-be-corrupted");
    } finally {
      store1.close();
    }

    // Corrupt a byte inside tx2's first WAL frame payload so its checksum fails.
    let walBytes = readFileSync(walPath);
    const corruptAt = tx1EndSize + 40;
    assert(
      corruptAt < (walBytes.length as i64),
      "expected tx2 WAL frame past tx1EndSize",
    );
    walBytes[corruptAt as usize] = (walBytes[corruptAt as usize] ^ 0xff) as u8;
    // Also append a torn half-frame at the end.
    for (let i: i64 = 0; i < 100; i++) walBytes.push(0xaa as u8);
    writeFileSync(walPath, walBytes);

    // Reopening must recover tx1, reject corrupted tx2 + torn tail, and truncate WAL.
    let store2 = EmbeddedStore.open(dbPath, {
      pageSize: 4096,
      autoCheckpointFrames: 0,
    });
    try {
      assertEqI64(store2.count(), 1, "only tx1 recovered after tx2 corruption");
      assertEqStr(store2.getText("tx1")!, "good-v1", "tx1 preserved");
      assert(store2.get("tx2") === null, "corrupted tx2 rejected");
      assertEqI64(
        statSync(walPath).size,
        tx1EndSize,
        "WAL truncated back to last valid commit",
      );

      // Subsequent writes after recovery must succeed and survive reopen.
      store2.set("tx3", "fresh-after-recovery");
    } finally {
      store2.close();
    }

    let store3 = EmbeddedStore.open(dbPath, {
      pageSize: 4096,
      autoCheckpointFrames: 0,
    });
    try {
      assertEqI64(store3.count(), 2, "tx1 + tx3 persisted");
      assertEqStr(store3.getText("tx1")!, "good-v1", "tx1 still intact");
      assertEqStr(
        store3.getText("tx3")!,
        "fresh-after-recovery",
        "tx3 persisted cleanly",
      );
    } finally {
      store3.close();
    }
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
});

test("SQLite3 compatibility: table B-tree, index B-tree, overflow, affinities, and live WAL overlay", () => {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-embedded-store-sqlite-"));
    const rollbackDb = join(dir, "test.db");
    const walSnapDb = join(dir, "wal_snap.db");
    const pyScript = join(dir, "make_fixtures.py");

    const scriptBody = `import os, shutil, sqlite3, sys

rollback_db = sys.argv[1]
wal_snap_db = sys.argv[2]

# 1. Rollback-journal DB with categories, items (overflow + all serial types + REAL affinity), and index
conn = sqlite3.connect(rollback_db)
cur = conn.cursor()
cur.execute("CREATE TABLE categories (id INTEGER PRIMARY KEY, slug TEXT NOT NULL UNIQUE, title TEXT)")
for i in range(1, 16):
    cur.execute("INSERT INTO categories (id, slug, title) VALUES (?, ?, ?)", (i, f"cat-{i:02d}", f"Category {i}"))

cur.execute("CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT, score REAL, payload BLOB, note TEXT, big INTEGER)")
big_ints = [0, 1, -1, 42, -300, 70000, 2000000000, 9007199254740993, -1234567890123456789]
for i in range(1, 201):
    name = f"item-{i:04d}"
    score = float(i) if (i % 10 == 0) else (i * 0.25 - 10.5)
    payload = b"" if i == 1 else (None if i % 7 == 0 else bytes([i & 255, (i * 3) & 255, 0, 255]))
    note = ("O" * 5100) if i == 200 else ("" if i == 2 else (None if i % 5 == 0 else f"note-{i}"))
    big = big_ints[i % len(big_ints)]
    cur.execute(
        "INSERT INTO items (id, name, score, payload, note, big) VALUES (?, ?, ?, ?, ?, ?)",
        (i, name, score, payload, note, big),
    )
cur.execute("CREATE INDEX idx_items_name ON items(name)")
conn.commit()
conn.close()

# 2. Live WAL-mode DB snapshotted while writer remains open so -wal is uncheckpointed
live_db = wal_snap_db + ".live"
wconn = sqlite3.connect(live_db)
wcur = wconn.cursor()
wcur.execute("PRAGMA journal_mode=WAL")
wcur.execute("PRAGMA wal_autocheckpoint=0")
wcur.execute("CREATE TABLE kv (id INTEGER PRIMARY KEY, k TEXT, v TEXT)")
for i in range(1, 21):
    wcur.execute("INSERT INTO kv (id, k, v) VALUES (?, ?, ?)", (i, f"base-{i:03d}", f"v0-{i}"))
wconn.commit()
wcur.execute("PRAGMA wal_checkpoint(TRUNCATE)")

# Now write updates + 120 new rows into uncheckpointed WAL frames
for i in range(1, 6):
    wcur.execute("UPDATE kv SET v = ? WHERE id = ?", (f"wal-updated-{i}", i))
for i in range(21, 141):
    wcur.execute("INSERT INTO kv (id, k, v) VALUES (?, ?, ?)", (i, f"wal-{i:03d}", f"v1-{i}"))
wconn.commit()

shutil.copyfile(live_db, wal_snap_db)
shutil.copyfile(live_db + "-wal", wal_snap_db + "-wal")
wconn.close()
`;
    writeFileSync(pyScript, scriptBody);
    const gen = spawnSync("python3", [pyScript, rollbackDb, walSnapDb]);
    assert(
      gen.status === 0,
      `fixture generator failed: ${decode(gen.stderr)} ${decode(gen.stdout)}`,
    );

    // Inspect rollback-journal SQLite database
    const r1 = SqliteReader.open(rollbackDb);
    const h1 = r1.header();
    assertEqI64(h1.pageSize, 4096, "sqlite rollback pageSize");
    assertEqI64(h1.textEncoding, 1, "sqlite rollback UTF-8 encoding");

    const schema1 = r1.readSchema();
    assert(schema1.length >= 3, "expected categories, items, idx_items_name in schema");

    const cats = r1.readTable("categories");
    assertEqI64(cats.length as i64, 15, "categories row count");
    assertEqI64(cats[0]!.values[0]!.intValue, 1, "categories[0].id (IPK alias)");
    assertEqStr(cats[0]!.values[1]!.textValue, "cat-01", "categories[0].slug");
    assertEqI64(cats[14]!.values[0]!.intValue, 15, "categories[14].id");

    const items = r1.readTable("items");
    assertEqI64(items.length as i64, 200, "items row count");

    // Verify integral float stored in REAL column is promoted to kind "real"
    assertEqI64(items[9]!.values[0]!.intValue, 10, "row 10 id");
    assertEqStr(items[9]!.values[2]!.kind, "real", "row 10 score REAL affinity");
    assert(items[9]!.values[2]!.realValue === 10.0, "row 10 score == 10.0");

    // Verify 64-bit signed integers (serial type 6)
    assertEqI64(items[6]!.values[5]!.intValue, 9007199254740993, "big int 9007199254740993");
    assertEqI64(items[7]!.values[5]!.intValue, -1234567890123456789, "big int negative");

    // Verify empty blob, NULL blob, and binary blob
    assertEqStr(items[0]!.values[3]!.kind, "blob", "row 1 empty blob kind");
    assertEqI64(items[0]!.values[3]!.blobValue.length as i64, 0, "row 1 empty blob len");
    assertEqStr(items[6]!.values[3]!.kind, "null", "row 7 null blob");
    assertEqStr(items[2]!.values[3]!.kind, "blob", "row 3 binary blob kind");
    assertEqI64(items[2]!.values[3]!.blobValue.length as i64, 4, "row 3 binary blob len");
    assertEqI64(items[2]!.values[3]!.blobValue[3] as i64, 255, "row 3 blob byte 3");

    // Verify 5,100-byte overflow text on row 200
    assertEqI64(items[199]!.values[0]!.intValue, 200, "row 200 id");
    assertEqStr(items[199]!.values[4]!.kind, "text", "row 200 overflow note kind");
    assertEqI64(
      items[199]!.values[4]!.textValue.length as i64,
      5100,
      "row 200 overflow note length",
    );
    assertEqStr(
      items[199]!.values[4]!.textValue,
      "O".repeat(5100),
      "row 200 overflow note content",
    );

    // Verify multi-page index B-tree (0x02 interior + 0x0a leaf)
    const idxRows = r1.readIndex("idx_items_name");
    assertEqI64(idxRows.length as i64, 200, "idx_items_name entry count");
    assertEqStr(idxRows[0]![0]!.textValue, "item-0001", "idx first name");
    assertEqI64(idxRows[0]![1]!.intValue, 1, "idx first rowid");
    assertEqStr(idxRows[199]![0]!.textValue, "item-0200", "idx last name");
    assertEqI64(idxRows[199]![1]!.intValue, 200, "idx last rowid");

    // Inspect live WAL-mode SQLite snapshot (base DB + uncheckpointed -wal overlay)
    const r2 = SqliteReader.open(walSnapDb);
    const h2 = r2.header();
    assertEqI64(h2.pageSize, 4096, "wal snap pageSize");
    assertEqI64(h2.writeVersion, 2, "wal snap writeVersion");
    assert(r2.walCommittedFrames() > 0, "wal snap must have committed WAL frames");

    const kvRows = r2.readTable("kv");
    assertEqI64(kvRows.length as i64, 140, "wal snap total rows");
    assertEqStr(kvRows[0]!.values[2]!.textValue, "wal-updated-1", "wal overlay updated row 1");
    assertEqStr(kvRows[4]!.values[2]!.textValue, "wal-updated-5", "wal overlay updated row 5");
    assertEqStr(kvRows[5]!.values[2]!.textValue, "v0-6", "base page row 6 unchanged");
    assertEqStr(kvRows[139]!.values[1]!.textValue, "wal-140", "wal overlay inserted row 140");
    assertEqStr(kvRows[139]!.values[2]!.textValue, "v1-140", "wal overlay row 140 value");
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
});

test("zero memory leaks under FISH_LEAKS=1", () => {
  const fishc = process.env.FISHC ?? "../../build/fishc";
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-embedded-store-leaks-"));
    writeFileSync(
      join(dir, "embedded_store.fsh"),
      readFileSync("../../src/std/modules/embedded_store.fsh"),
    );
    const dbPath = join(dir, "leakcheck.db");
    const prog = `import { EmbeddedStore, StoreError, parseSqliteHeader } from "./embedded_store.fsh";
import { readFileSync } from "std:fs";

function main(): void throws StoreError | IoError {
  const path = "${dbPath}";
  let s = EmbeddedStore.open(path, { pageSize: 512, autoCheckpointFrames: 0 });
  s.begin();
  for (let i: i64 = 0; i < 150; i++) {
    s.set("k:" + String(i), "v:" + String(i));
  }
  s.commit();

  s.begin();
  s.set("rollback-me", "nope");
  s.rollback();

  s.set("big", "Z".repeat(900));
  const gotBig = s.getText("big");
  assert(gotBig !== null && gotBig!.length === 900, "big value");

  s.begin();
  for (let i: i64 = 0; i < 120; i++) {
    s.delete("k:" + String(i));
  }
  s.commit();

  const scanned = s.scanText({ prefix: "k:" });
  assert(scanned.length === 30, "remaining scanned");
  s.close();

  // Reopen from WAL, checkpoint, and verify header.
  let s2 = EmbeddedStore.open(path, { pageSize: 512, autoCheckpointFrames: 0 });
  assert(s2.count() === 31, "recovered count");
  const stats = s2.checkpoint();
  assert(stats.framesCheckpointed > 0, "checkpointed");
  s2.close();

  const hdr = parseSqliteHeader(readFileSync(path));
  assert(hdr.pageSize === 512, "header pageSize");
  console.log("ok");
}
`;
    const mainPath = join(dir, "main.fsh");
    const binPath = join(dir, "main");
    writeFileSync(mainPath, prog);

    const built = spawnSync(fishc, ["build", mainPath, "-o", binPath]);
    assert(
      built.status === 0,
      `build failed: ${decode(built.stderr)} ${decode(built.stdout)}`,
    );

    const ran = spawnSync("env", ["FISH_LEAKS=1", binPath]);
    assertEqStr(decode(ran.stderr), "", "FISH_LEAKS=1 stderr must be empty");
    assert(ran.status === 0, `leak test binary exited with ${ran.status ?? -1}`);
    assertEqStr(decode(ran.stdout).trim(), "ok", "leak test stdout");
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
});

test("mixed small and max-size keys/values on 512-byte pages (byte-balanced leaf and interior splits)", () => {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-embedded-store-mixed-"));
    const dbPath = join(dir, "mixed.db");
    let store = EmbeddedStore.open(dbPath, {
      pageSize: 512,
      autoCheckpointFrames: 0,
    });
    try {
      // Max key and inline value for 512B page is (512 - 64) / 4 = 112 bytes.
      const maxPad = "M".repeat(104);
      const maxVal = "V".repeat(112);

      // Interleave tiny keys ("a000".."a119") with max-size keys ("m000"+104B.."m119"+104B)
      // to stress both leaf byte-balanced splits and interior byte-balanced splits.
      store.begin();
      for (let i: i64 = 0; i < 120; i++) {
        store.set(`a${pad4(i)}`, "s");
        store.set(`m${pad4(i)}_${maxPad}`, maxVal);
      }
      store.commit();

      assertEqI64(store.count(), 240, "mixed count");
      assert(
        store.treeHeight() >= 3,
        `expected multi-level tree for mixed max-size keys, got height ${store.treeHeight()}`,
      );

      for (let i: i64 = 0; i < 120; i++) {
        assertEqStr(store.getText(`a${pad4(i)}`)!, "s", `tiny key a${pad4(i)}`);
        assertEqStr(
          store.getText(`m${pad4(i)}_${maxPad}`)!,
          maxVal,
          `max key m${pad4(i)}`,
        );
      }
    } finally {
      store.close();
    }

    // Reopen from WAL and verify all 240 mixed entries survived intact.
    let reopened = EmbeddedStore.open(dbPath, {
      pageSize: 512,
      autoCheckpointFrames: 0,
    });
    try {
      assertEqI64(reopened.count(), 240, "reopened mixed count");
      const all = reopened.scan();
      assertEqI64(all.length as i64, 240, "reopened scan length");
    } finally {
      reopened.close();
    }
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
});

test("delete all keys down to 0 plus empty and NUL-byte binary keys", () => {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-embedded-store-empty-"));
    const dbPath = join(dir, "empty.db");
    let store = EmbeddedStore.open(dbPath, {
      pageSize: 512,
      autoCheckpointFrames: 0,
    });
    try {
      const emptyKey: u8[] = [];
      const nulKey1: u8[] = [0 as u8];
      const nulKey2: u8[] = [0 as u8, 1 as u8, 0 as u8, 2 as u8];
      const nulVal: u8[] = [0 as u8, 255 as u8, 0 as u8];

      store.begin();
      store.set(emptyKey.slice(), "empty-key-val");
      store.set(nulKey1.slice(), nulVal.slice());
      store.set(nulKey2.slice(), "nul-embedded");
      for (let i: i64 = 0; i < 80; i++) {
        store.set(`d:${pad4(i)}`, `v:${pad4(i)}`);
      }
      store.commit();

      assertEqI64(store.count(), 83, "count with empty + NUL + 80 keys");
      assertEqStr(store.getText(emptyKey.slice())!, "empty-key-val", "empty key lookup");
      const gotNul = store.get(nulKey1.slice());
      assert(gotNul !== null && gotNul!.length === 3, "nulKey1 len");
      assertEqI64(gotNul![1] as i64, 255, "nulKey1 byte 1");
      assertEqStr(store.getText(nulKey2.slice())!, "nul-embedded", "nulKey2 lookup");

      // Delete every single key down to 0.
      store.begin();
      assert(store.delete(emptyKey.slice()), "delete emptyKey");
      assert(store.delete(nulKey1.slice()), "delete nulKey1");
      assert(store.delete(nulKey2.slice()), "delete nulKey2");
      for (let i: i64 = 0; i < 80; i++) {
        assert(store.delete(`d:${pad4(i)}`), `delete d:${pad4(i)}`);
      }
      store.commit();

      assertEqI64(store.count(), 0, "count after deleting all keys");
      assertEqI64(store.treeHeight(), 1, "treeHeight collapsed to 1");
      assertEqI64(store.scan().length as i64, 0, "empty scan");
      assert(store.get(emptyKey.slice()) === null, "empty key gone");

      // Re-insert after emptying to verify store remains healthy.
      store.set("", "back");
      assertEqI64(store.count(), 1, "count after re-insert");
      assertEqStr(store.getText("")!, "back", "re-inserted empty key");
    } finally {
      store.close();
    }
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
});

test("corrupt and cyclic SQLite3 files rejected cleanly with StoreError", () => {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-embedded-store-corrupt-sqlite-"));
    const magic = "SQLite format 3\0";

    // Helper to build a minimal 1-page (4096B) SQLite3 header buffer.
    const makeBasePage = (): u8[] => {
      let page: u8[] = new Array(4096).fill(0 as u8);
      for (let i: usize = 0; i < 16; i++) {
        page[i] = magic.charCodeAt(i) as u8;
      }
      page[16] = 0x10 as u8; // pageSize = 4096
      page[17] = 0x00 as u8;
      page[18] = 1 as u8;
      page[19] = 1 as u8;
      page[20] = 0 as u8;
      page[21] = 64 as u8;
      page[22] = 32 as u8;
      page[23] = 32 as u8;
      page[31] = 1 as u8; // pageCount = 1
      page[59] = 1 as u8; // UTF-8
      return page;
    };

    // 1. Cyclic table interior page: page 1 interior with rightMost = 1.
    let cyclicPage = makeBasePage();
    cyclicPage[100] = 0x05 as u8; // SQLITE_TABLE_INTERIOR
    cyclicPage[103] = 0 as u8;
    cyclicPage[104] = 0 as u8; // cellCount = 0
    cyclicPage[108] = 0 as u8;
    cyclicPage[109] = 0 as u8;
    cyclicPage[110] = 0 as u8;
    cyclicPage[111] = 1 as u8; // rightMost = page 1 (self-cycle)
    const cyclicPath = join(dir, "cyclic.db");
    writeFileSync(cyclicPath, cyclicPage);

    let cyclicErr = "";
    try {
      const r = SqliteReader.open(cyclicPath);
      r.readTablePage(1);
    } catch (e) {
      cyclicErr = e.message;
    }
    assert(
      cyclicErr.includes("cycle"),
      `expected cycle StoreError, got: "${cyclicErr}"`,
    );

    // 2. Huge payload varint (would OOM if unbounded before array allocation).
    let hugePage = makeBasePage();
    hugePage[100] = 0x0d as u8; // SQLITE_TABLE_LEAF
    hugePage[103] = 0 as u8;
    hugePage[104] = 1 as u8; // cellCount = 1
    // Cell pointer at offset 108 -> 0x0200 (512)
    hugePage[108] = 0x02 as u8;
    hugePage[109] = 0x00 as u8;
    // At offset 512: 5-byte varint encoding huge payload length (> 4GB) + rowid 1
    hugePage[512] = 0x8f as u8;
    hugePage[513] = 0xff as u8;
    hugePage[514] = 0xff as u8;
    hugePage[515] = 0xff as u8;
    hugePage[516] = 0x7f as u8;
    hugePage[517] = 0x01 as u8; // rowid = 1
    const hugePath = join(dir, "huge.db");
    writeFileSync(hugePath, hugePage);

    let hugeErr = "";
    try {
      const r = SqliteReader.open(hugePath);
      r.readTablePage(1);
    } catch (e) {
      hugeErr = e.message;
    }
    assert(
      hugeErr.includes("out of bounds"),
      `expected payload out of bounds StoreError, got: "${hugeErr}"`,
    );

    // 3. Truncated record body (serial type 6 = 8-byte int, only 2 bytes in payload).
    let truncPage = makeBasePage();
    truncPage[100] = 0x0d as u8; // SQLITE_TABLE_LEAF
    truncPage[103] = 0 as u8;
    truncPage[104] = 1 as u8; // cellCount = 1
    truncPage[108] = 0x02 as u8;
    truncPage[109] = 0x00 as u8; // cellOff = 512
    truncPage[512] = 0x04 as u8; // payload len = 4 bytes
    truncPage[513] = 0x01 as u8; // rowid = 1
    truncPage[514] = 0x02 as u8; // record header len = 2
    truncPage[515] = 0x06 as u8; // serial type 6 (8-byte int)
    truncPage[516] = 0x00 as u8; // only 2 bytes left!
    truncPage[517] = 0x01 as u8;
    const truncPath = join(dir, "trunc.db");
    writeFileSync(truncPath, truncPage);

    let truncErr = "";
    try {
      const r = SqliteReader.open(truncPath);
      r.readTablePage(1);
    } catch (e) {
      truncErr = e.message;
    }
    assert(
      truncErr.includes("truncated"),
      `expected truncated record StoreError, got: "${truncErr}"`,
    );

    // 4. Out-of-bounds cell pointer array (cellCount = 5000 on 4096B page).
    let oobPage = makeBasePage();
    oobPage[100] = 0x0d as u8; // SQLITE_TABLE_LEAF
    oobPage[103] = 0x13 as u8;
    oobPage[104] = 0x88 as u8; // cellCount = 5000
    const oobPath = join(dir, "oob.db");
    writeFileSync(oobPath, oobPage);

    let oobErr = "";
    try {
      const r = SqliteReader.open(oobPath);
      r.readTablePage(1);
    } catch (e) {
      oobErr = e.message;
    }
    assert(
      oobErr.includes("out of bounds"),
      `expected cell pointer array out of bounds StoreError, got: "${oobErr}"`,
    );
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
});
