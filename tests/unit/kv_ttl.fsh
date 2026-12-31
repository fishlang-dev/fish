// Expiring keys in std:kv: put(key, value, { ttl }) on KvStore and KvTx, visibility on
// expiry, overwrite semantics, persistence across reopen, space reclamation on later commits
// and compact, legacy store compatibility, and simulated clock under --sim.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, statSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { advance, enabled } from "std:sim";
import { KvStore, type KvEntry } from "../../src/std/modules/kv.fsh";

function makeTempDir(prefix: string): string {
  try {
    return mkdtempSync(join(tmpdir(), prefix));
  } catch (e) {
    assert(false, `can't make temp dir: ${e.message}`);
    return "";
  }
}

function cleanup(dir: string): void {
  try {
    rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
}

async function waitMs(ms: i64): Promise<void> {
  if (enabled()) {
    advance(ms);
  } else {
    await sleep(ms);
  }
}

function entryKeys(entries: Ref<KvEntry[]>): string[] {
  let out: string[] = [];
  for (const e of entries) {
    out.push(typeof e.key === "string" ? e.key.clone() : "<bytes>");
  }
  return out;
}

function putLE(buf: Mut<u8[]>, at: i64, value: i64, width: i64): void {
  for (let i: i64 = 0; i < width; i++)
    buf[(at + i) as usize] = ((value >> (8 * i)) & 0xff) as u8;
}

function putBytes(buf: Mut<u8[]>, at: i64, src: Ref<u8[]>): i64 {
  for (let i: i64 = 0; i < (src.length as i64); i++)
    buf[(at + i) as usize] = src[i as usize];
  return at + (src.length as i64);
}

// Builds a minimal two-page store in the pre-TTL on-disk format: header page 0 with bytes
// 40..4095 zeroed, and leaf page 1 holding legacy 7-byte-header cells (no HAS_EXPIRY bit).
function buildLegacyStoreBytes(): u8[] {
  const page: i64 = 4096;
  let file: u8[] = new Array(page * 2).fill(0 as u8);
  putBytes(file, 0, new TextEncoder().encode("fishkv01"));
  putLE(file, 8, 1, 8); // root = page 1
  putLE(file, 16, 2, 8); // pages = 2
  putLE(file, 24, 0, 8); // free = 0
  putLE(file, 32, 0, 8); // freed = 0

  // Page 1: LEAF with 2 text entries ("alpha" -> "one", "beta" -> "two").
  const p1 = page;
  file[p1 as usize] = 1 as u8; // LEAF
  putLE(file, p1 + 1, 2, 2); // count = 2
  let at = p1 + 3;
  const pairs: [string, string][] = [
    ["alpha", "one"],
    ["beta", "two"],
  ];
  for (const pair of pairs) {
    const k = new TextEncoder().encode(pair[0]);
    const v = new TextEncoder().encode(pair[1]);
    file[at as usize] = 3 as u8; // KEY_TEXT | VALUE_TEXT (no HAS_EXPIRY)
    putLE(file, at + 1, k.length as i64, 2);
    putLE(file, at + 3, v.length as i64, 4);
    at = putBytes(file, at + 7, k);
    at = putBytes(file, at, v);
  }
  return file;
}

async function withTempDir(
  prefix: string,
  fn: (dir: string) => Promise<void> throws IoError,
): Promise<void> {
  const dir = makeTempDir(prefix);
  try {
    await fn(dir);
  } catch (e) {
    assert(false, `unexpected IoError: ${e.message}`);
  } finally {
    cleanup(dir);
  }
}

function withTempDirSync(
  prefix: string,
  fn: (dir: string) => void throws IoError,
): void {
  const dir = makeTempDir(prefix);
  try {
    fn(dir);
  } catch (e) {
    assert(false, `unexpected IoError: ${e.message}`);
  } finally {
    cleanup(dir);
  }
}

test("KvStore and KvTx put with ttl hide expired keys from get, has, range, delete, and snapshots", async () => {
  await withTempDir("fish-kv-ttl-basic-", async (dir) => {
    const path = join(dir, "store");
    using store = KvStore.open(path);
    store.update((tx) => {
      tx.put("temp:store", "v1", { ttl: 250 });
      tx.put("perm", "forever");
      tx.put("temp:tx", "v2", { ttl: 250 });
      tx.put([1 as u8, 2 as u8], [9 as u8, 8 as u8], { ttl: 250 });
      // Read-your-own-writes inside the transaction before expiry.
      assert(tx.get("temp:tx") === "v2", "tx should read own ttl write");
      assert(tx.has("temp:tx"), "tx.has should be true before expiry");
    });

    assert(store.get("temp:store") === "v1", "store.get before expiry");
    assert(store.get("temp:tx") === "v2", "tx key readable before expiry");
    assert(store.has("temp:store"), "store.has before expiry");
    assert(store.has([1 as u8, 2 as u8]), "byte key readable before expiry");
    assert(store.range().length === 4, "all 4 keys listed before expiry");
    assert(
      store.range({ prefix: "temp:" }).length === 2,
      "prefix lists expiring keys before expiry",
    );

    using snap = store.snapshot();
    assert(snap.get("temp:store") === "v1", "snapshot sees live key");

    await waitMs(300);

    assert(store.get("temp:store") === null, "store.get null after expiry");
    assert(store.get("temp:tx") === null, "tx key null after expiry");
    assert(
      store.get([1 as u8, 2 as u8]) === null,
      "byte key null after expiry",
    );
    assert(!store.has("temp:store"), "store.has false after expiry");
    assert(!store.has("temp:tx"), "tx key has false after expiry");
    assert(store.get("perm") === "forever", "permanent key unaffected");
    assert(
      store.range({ prefix: "temp:" }).length === 0,
      "expired keys omitted from prefix range",
    );
    assert(
      entryKeys(store.range()).join(",") === "perm",
      "only permanent key remains in range",
    );
    assert(
      entryKeys(store.range({ reverse: true })).join(",") === "perm",
      "expired keys omitted from reverse range",
    );
    assert(snap.get("temp:store") === null, "snapshot hides expired key");
    assert(!snap.has("temp:store"), "snapshot.has false after expiry");
    assert(
      entryKeys(snap.range()).join(",") === "perm",
      "snapshot.range hides expired keys",
    );
    assert(!store.delete("temp:store"), "deleting expired key returns false");
  });
});

test("overwriting clears or updates ttl, and ttl validation rejects non-positive values", async () => {
  await withTempDir("fish-kv-ttl-overwrite-", async (dir) => {
    const path = join(dir, "store");
    using store = KvStore.open(path);

    // Non-positive ttl is rejected with EINVAL.
    let zeroCode = "";
    try {
      store.put("bad0", "v", { ttl: 0 });
    } catch (e) {
      zeroCode = e.code;
    }
    assert(zeroCode === "EINVAL", `expected EINVAL for ttl=0, got ${zeroCode}`);
    assert(!store.has("bad0"), "rejected ttl=0 must not store key");

    let negCode = "";
    try {
      store.put("badneg", "v", { ttl: -100 });
    } catch (e) {
      negCode = e.code;
    }
    assert(
      negCode === "EINVAL",
      `expected EINVAL for ttl=-100, got ${negCode}`,
    );

    // Overflow guard: max i64 ttl clamps instead of wrapping negative.
    store.put("huge", "alive", { ttl: 9223372036854775807 });
    assert(store.get("huge") === "alive", "max i64 ttl must stay alive");

    // Overwriting an expiring key without ttl clears its expiry.
    store.put("cleared", "v1", { ttl: 150 });
    store.put("cleared", "v2");

    // Overwriting an expiring key with a longer ttl extends its lifetime.
    store.put("extended", "v1", { ttl: 150 });
    store.put("extended", "v2", { ttl: 500 });

    // Overwriting a permanent key with a ttl makes it expire.
    store.put("nowtemp", "v1");
    store.put("nowtemp", "v2", { ttl: 150 });

    await waitMs(220);

    assert(
      store.get("cleared") === "v2",
      "overwriting without ttl clears expiry",
    );
    assert(
      store.get("extended") === "v2",
      "overwriting with longer ttl keeps key alive",
    );
    assert(
      store.get("nowtemp") === null,
      "overwriting permanent key with ttl expires it",
    );
    assert(store.get("huge") === "alive", "clamped huge ttl still alive");

    await waitMs(350);
    assert(
      store.get("extended") === null,
      "extended key expires after new ttl",
    );
    assert(
      store.get("cleared") === "v2",
      "cleared key remains permanent after later wait",
    );
  });
});

test("expiry persists across closing and reopening the store", async () => {
  await withTempDir("fish-kv-ttl-reopen-", async (dir) => {
    const path = join(dir, "store");
    {
      using store = KvStore.open(path);
      store.update((tx) => {
        tx.put("short", "s", { ttl: 250 });
        tx.put("long", "l", { ttl: 650 });
        tx.put("perm", "p");
      });
    }
    {
      using store = KvStore.open(path);
      assert(store.get("short") === "s", "short alive after immediate reopen");
      assert(store.get("long") === "l", "long alive after immediate reopen");
      assert(store.get("perm") === "p", "perm alive after immediate reopen");
    }
    await waitMs(320);
    {
      using store = KvStore.open(path);
      assert(store.get("short") === null, "short expired after reopen");
      assert(store.get("long") === "l", "long still alive after reopen");
      assert(store.get("perm") === "p", "perm still alive after reopen");
    }
    await waitMs(400);
    {
      using store = KvStore.open(path);
      assert(store.get("long") === null, "long expired after second wait");
      assert(store.get("perm") === "p", "perm still alive");
    }
  });
});

test("later commits reclaim space from expired keys and compact shrinks the file while preserving live ttls", async () => {
  await withTempDir("fish-kv-ttl-reclaim-", async (dir) => {
    const path = join(dir, "store");
    const bigVal = "x".repeat(2000);

    // 1. Space reclamation by later commits (freed overflow & leaf pages reused).
    using store = KvStore.open(path);
    store.update((tx) => {
      for (let i: i64 = 0; i < 60; i++) {
        tx.put("a:" + String(i).padStart(4, "0"), bigVal, { ttl: 120 });
      }
    });
    store.checkpoint();
    const afterFirst = statSync(path).size;

    await waitMs(180);
    // Write a completely different key prefix with the same total payload size;
    // pages freed from expired a:* keys should be reused without growing the file.
    store.update((tx) => {
      for (let i: i64 = 0; i < 60; i++) {
        tx.put("b:" + String(i).padStart(4, "0"), bigVal, { ttl: 120 });
      }
    });
    store.checkpoint();
    const afterSecond = statSync(path).size;
    assert(
      afterSecond <= afterFirst + 8192,
      `expected later commit to reuse expired space: first=${afterFirst}, second=${afterSecond}`,
    );

    // 2. Space reclamation by compact(), preserving live expiring keys' deadlines.
    store.put("keep:perm", "permanent");
    store.put("keep:ttl", "live-ttl", { ttl: 550 });

    await waitMs(180);
    assert(
      store.range({ prefix: "b:" }).length === 0,
      "b:* keys expired before compact",
    );
    store.checkpoint();
    const beforeCompact = statSync(path).size;
    store.compact();
    const afterCompact = statSync(path).size;
    assert(
      afterCompact * 4 < beforeCompact,
      `expected compact to shrink file: before=${beforeCompact}, after=${afterCompact}`,
    );
    assert(
      store.get("keep:perm") === "permanent",
      "permanent key survives compact",
    );
    assert(
      store.get("keep:ttl") === "live-ttl",
      "live expiring key survives compact",
    );

    // Verify compact preserved the remaining TTL on keep:ttl rather than making it permanent.
    await waitMs(450);
    assert(
      store.get("keep:ttl") === null,
      "live expiring key still expires after compact",
    );
    assert(
      store.get("keep:perm") === "permanent",
      "permanent key still alive",
    );
  });
});

test("legacy stores made by earlier versions still open and accept new expiring keys", async () => {
  await withTempDir("fish-kv-ttl-legacy-", async (dir) => {
    const path = join(dir, "legacy");
    writeFileSync(path, buildLegacyStoreBytes());

    {
      using store = KvStore.open(path);
      assert(store.get("alpha") === "one", "legacy key alpha readable");
      assert(store.get("beta") === "two", "legacy key beta readable");
      assert(
        entryKeys(store.range()).join(",") === "alpha,beta",
        "legacy range lists both keys",
      );
      store.put("gamma", "three", { ttl: 200 });
      assert(store.get("gamma") === "three", "new ttl key readable in legacy store");
    }

    await waitMs(260);

    {
      using store = KvStore.open(path);
      assert(store.get("alpha") === "one", "legacy alpha still alive");
      assert(store.get("beta") === "two", "legacy beta still alive");
      assert(store.get("gamma") === null, "new ttl key expired in legacy store");
    }
  });
});

test("multi-level B-tree pruning handles full expiry and partial expiry cleanly", async () => {
  await withTempDir("fish-kv-ttl-btree-", async (dir) => {
    const path = join(dir, "store");
    using store = KvStore.open(path);

    // Insert 400 keys (~100 bytes each -> multiple leaves and branch splits).
    const payload = "p".repeat(120);
    store.update((tx) => {
      for (let i: i64 = 0; i < 400; i++) {
        const k = "k:" + String(i).padStart(4, "0");
        if (i % 2 === 0) {
          tx.put(k, payload, { ttl: 120 });
        } else {
          tx.put(k, payload, { ttl: 500 });
        }
      }
    });
    assert(store.range().length === 400, "all 400 keys present initially");

    // Half expire: odd keys remain, even keys pruned on next write.
    await waitMs(180);
    store.put("sentinel", "ok");
    assert(store.range({ prefix: "k:" }).length === 200, "200 odd keys remain");
    assert(store.get("k:0000") === null, "even key expired");
    assert(store.get("k:0001") === payload, "odd key still live");

    // Remaining expiring keys all expire; next write prunes all k:* subtrees.
    await waitMs(400);
    store.put("after-all", "yes");
    assert(store.range({ prefix: "k:" }).length === 0, "all k:* keys expired");
    assert(
      entryKeys(store.range()).join(",") === "after-all,sentinel",
      "only permanent keys remain after full expiry prune",
    );

    // Delete permanent keys, write expiring keys, expire all, and confirm empty tree collapses cleanly.
    store.delete("after-all");
    store.delete("sentinel");
    store.update((tx) => {
      for (let i: i64 = 0; i < 200; i++) {
        tx.put("z:" + String(i).padStart(4, "0"), payload, { ttl: 100 });
      }
    });
    await waitMs(160);
    store.put("fresh", "root");
    assert(
      entryKeys(store.range()).join(",") === "fresh",
      "tree collapsed cleanly after 100% expiry",
    );
  });
});

test("exact simulated-clock boundary under --sim", () => {
  if (!enabled()) return;
  withTempDirSync("fish-kv-ttl-sim-boundary-", (dir) => {
    const path = join(dir, "store");
    using store = KvStore.open(path);
    store.put("exact", "v", { ttl: 100 });
    store.update((tx) => {
      tx.put("tx-exact", "tv", { ttl: 100 });
      advance(99);
      assert(tx.get("tx-exact") === "tv", "tx key alive at ttl - 1");
      advance(1);
      assert(tx.get("tx-exact") === null, "tx key expired at exact ttl");
      assert(!tx.has("tx-exact"), "tx.has false at exact ttl");
      assert(tx.range({ prefix: "tx-" }).length === 0, "tx.range hides at exact ttl");
    });
    assert(store.get("exact") === null, "store key expired at exact ttl");
    assert(!store.has("exact"), "store.has false at exact ttl");
    assert(store.range().length === 0, "store.range empty at exact ttl");

    // Re-test exact 1ms boundary on store.put directly.
    store.put("edge", "ok", { ttl: 500 });
    advance(499);
    assert(store.get("edge") === "ok", "alive at 499ms");
    assert(store.has("edge"), "has true at 499ms");
    assert(store.range().length === 1, "listed at 499ms");
    advance(1);
    assert(store.get("edge") === null, "expired at exact 500ms");
    assert(!store.has("edge"), "has false at exact 500ms");
    assert(store.range().length === 0, "unlisted at exact 500ms");
  });
});

test("simulated clock under FISH_SIM_SEED runs with zero leaks", () => {
  if (enabled()) return;
  let env: { [name: string]: string } = {};
  for (const [k, v] of Object.entries(process.env)) {
    if (k !== "FISH_SIM_SEED" && k !== "FISH_LEAKS") env[k] = v;
  }
  env["FISH_SIM_SEED"] = "42";
  env["FISH_LEAKS"] = "1";
  for (let idx: i64 = 0; idx < 7; idx++) {
    const ran = spawnSync(process.execPath, [String(idx)], { env: env.clone() });
    const out = new TextDecoder().decode(ran.stdout);
    const err = new TextDecoder().decode(ran.stderr);
    assert(
      ran.status === 0,
      `sim child test ${idx} failed (exit ${ran.status ?? -1}):\nstdout:\n${out}\nstderr:\n${err}`,
    );
    assert(
      err === "",
      `expected 0 leaks on sim test ${idx} under FISH_LEAKS=1, got stderr:\n${err}`,
    );
  }
});
