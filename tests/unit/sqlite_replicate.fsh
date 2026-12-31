// End-to-end unit tests for SQLite WAL replication to object storage (file:// and S3),
// checkpoint coordination, restore, point-in-time recovery, and tamper detection.
import { hash } from "crypto";
import {
  existsSync,
  readdirSync,
  readFileSync,
  writeFileSync,
} from "std:fs";
import { join } from "std:path";
import { signRequest } from "std:s3";
import { Database, SqliteError } from "std:sqlite";
import {
  checkpointReplicator,
  closeReplicator,
  prepareReplicator,
  restoreFromReplica,
  startReplicatorInterval,
  syncReplicator,
  type CheckpointResult,
  type ReplicateOptions,
  type Replicator,
  type RestoreOptions,
  type RestoreResult,
  type SyncResult,
} from "../../src/std/modules/sqlite-replicate.fsh";
import { moduleNeeds } from "../../src/capabilities.fsh";
import { STD_MODULES } from "../../src/std.fsh";
import { removed, same, scratch } from "./support.fsh";

type Item = { id: i64; name: string };

type S3Store = { objects: Lock<Map<string, u8[]>> };

const S3_KEY_ID = "test-access-key";
const S3_SECRET = "test-secret-key";

// Mirrors Database.open({ replicate }), sync(), checkpoint(), close(), and Database.restore()
// directly over the sqlite-replicate implementation so tests execute without rebuilding stage0.
class ReplicatedDb {
  db: Database;
  private replicator: Replicator;

  private constructor(db: Database, replicator: Replicator) {
    this.db = db;
    this.replicator = replicator;
  }

  static async open(
    path: string,
    replicate: string | ReplicateOptions,
    readonly: boolean = false,
  ): Promise<ReplicatedDb> throws SqliteError {
    const prepared = await prepareReplicator(path, readonly, replicate);
    const db = await Database.open(path, { readonly, wal: true });
    await db.exec("PRAGMA journal_mode = WAL; PRAGMA wal_autocheckpoint = 0;");
    if (prepared.intervalMs > 0)
      await startReplicatorInterval(
        prepared.replicator.clone(),
        prepared.intervalMs,
      );
    return new ReplicatedDb(db, prepared.replicator);
  }

  async sync(this: Ref<this>): Promise<SyncResult> throws SqliteError {
    return await syncReplicator(this.replicator);
  }

  async checkpoint(
    this: Ref<this>,
  ): Promise<CheckpointResult> throws SqliteError {
    return await checkpointReplicator(this.db, this.replicator);
  }

  async close(this: Ref<this>): Promise<void> {
    await closeReplicator(this.replicator);
    await this.db.close();
  }

  static async restore(
    targetPath: string,
    source: string | ReplicateOptions,
    options: RestoreOptions = {},
  ): Promise<RestoreResult> throws SqliteError {
    return await restoreFromReplica(targetPath, source, options);
  }
}

function msOfAmz(amz: string): i64 {
  let y = Number.parseInt(amz.slice(0, 4)) ?? 0;
  const m = Number.parseInt(amz.slice(4, 6)) ?? 0;
  const d = Number.parseInt(amz.slice(6, 8)) ?? 0;
  const hh = Number.parseInt(amz.slice(9, 11)) ?? 0;
  const mm = Number.parseInt(amz.slice(11, 13)) ?? 0;
  const ss = Number.parseInt(amz.slice(13, 15)) ?? 0;
  if (m <= 2) y -= 1;
  const era = y / 400;
  const yoe = y - era * 400;
  const doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1;
  const doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
  const days = era * 146097 + doe - 719468;
  return ((days * 24 + hh) * 60 + mm) * 60000 + ss * 1000;
}

function s3Error(status: i64, code: string): Response {
  return new Response(
    `<?xml version="1.0"?><Error><Code>${code}</Code><Message>${code}</Message></Error>`,
    { status, headers: { connection: "close" } },
  );
}

function signedOk(req: Ref<Request>, body: Ref<u8[]>): boolean throws TypeError {
  const auth = req.headers.get("authorization") ?? "";
  const list = auth.indexOf("SignedHeaders=");
  if (list < 0) return false;
  const names = auth.slice(list + 14, auth.indexOf(",", list)).split(";");
  let headers: Record<string, string> = {};
  for (const n of names) if (n !== "host") headers[n] = req.headers.get(n) ?? "";
  const payload = req.headers.get("x-amz-content-sha256") ?? "";
  if (body.length > 0 && payload !== hash("sha256", body.clone(), "hex"))
    return false;
  const s = signRequest({
    method: req.method,
    url: req.url,
    headers,
    payloadHash: payload,
    accessKeyId: S3_KEY_ID,
    secretAccessKey: S3_SECRET,
    region: "us-east-1",
    date: new Date(msOfAmz(req.headers.get("x-amz-date") ?? "")),
  });
  return s.authorization === auth;
}

async function handleS3(
  store: shared<S3Store>,
  req: Request,
): Promise<Response> throws TypeError {
  const body = await req.bytes();
  if (!signedOk(req, body)) return s3Error(403, "SignatureDoesNotMatch");
  const url = new URL(req.url);
  const path = url.pathname;
  if (!path.startsWith("/backups/")) return s3Error(404, "NoSuchBucket");
  const key = path.slice("/backups/".length as i64);
  let found: u8[] | null = null;
  store.objects.update((m) => {
    const v = m.get(key);
    if (req.method === "PUT") m.set(key, body.clone());
    else if (req.method === "DELETE") m.delete(key);
    else if (v !== undefined) found = v.clone();
  });
  if (req.method === "PUT")
    return new Response("", { headers: { connection: "close" } });
  if (req.method === "DELETE")
    return new Response(null, { status: 204, headers: { connection: "close" } });
  if (found === null)
    return req.method === "HEAD"
      ? new Response(null, { status: 404, headers: { connection: "close" } })
      : s3Error(404, "NoSuchKey");
  return new Response(found, { headers: { connection: "close" } });
}

test(
  "file:// replication ships WAL segments, checkpoints in step, restores latest and point-in-time",
  async () => {
    const dir = scratch("fish-sqlite-rep-file-");
    let failMsg = "";
    try {
      const dbPath = join(dir, "app.db");
      const replicaDir = join(dir, "replica");
      const source = "file://" + replicaDir;

      const rep = await ReplicatedDb.open(dbPath, source);
      const modeRow = await rep.db.queryOne<{ journal_mode: string }>(
        "PRAGMA journal_mode",
      );
      same(modeRow?.journal_mode ?? "", "wal", "WAL mode enabled");
      const autoRow = await rep.db.queryOne<{ wal_autocheckpoint: i64 }>(
        "PRAGMA wal_autocheckpoint",
      );
      assert(
        autoRow !== null && autoRow.wal_autocheckpoint === 0,
        "wal_autocheckpoint disabled",
      );

      await rep.db.exec(
        "CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT NOT NULL)",
      );
      await rep.db.run("INSERT INTO items (name) VALUES (?)", ["batch-1a"]);
      await rep.db.run("INSERT INTO items (name) VALUES (?)", ["batch-1b"]);
      const sync1 = await rep.sync();
      assert(sync1.generation === 1, "first generation is 1");
      assert(sync1.txid === 1, "first txid is 1");
      assert(sync1.snapshotUploaded, "base snapshot uploaded on first sync");
      assert(sync1.shippedBytes > 0, "first WAL segment shipped");
      const t1 = sync1.timestampMs;

      await sleep(30);
      await rep.db.run("INSERT INTO items (name) VALUES (?)", ["batch-2"]);
      const sync2 = await rep.sync();
      assert(sync2.generation === 1, "stays on generation 1 before checkpoint");
      assert(sync2.txid === 2, "txid advances to 2");
      assert(!sync2.snapshotUploaded, "incremental sync skips base snapshot");
      assert(sync2.shippedBytes > 0, "incremental WAL segment shipped");
      const t2 = sync2.timestampMs;

      // Checkpoint ships any pending WAL first, truncates WAL, and compacts into generation 2.
      const ck = await rep.checkpoint();
      assert(ck.busy === 0, "checkpoint completed without busy");
      assert(ck.generation === 2, "checkpoint advances to generation 2");

      await sleep(30);
      await rep.db.run("INSERT INTO items (name) VALUES (?)", [
        "batch-3-on-close",
      ]);
      // close() automatically flushes unshipped WAL frames.
      await rep.close();

      assert(existsSync(join(replicaDir, "manifest.json")), "manifest exists");
      assert(
        existsSync(join(replicaDir, "snapshots", "00000001.db")),
        "gen 1 snapshot exists",
      );
      assert(
        existsSync(join(replicaDir, "snapshots", "00000002.db")),
        "gen 2 snapshot exists",
      );
      assert(
        existsSync(join(replicaDir, "frames", "00000001", "00000001.wal")),
        "gen 1 segment 1 exists",
      );
      assert(
        existsSync(join(replicaDir, "frames", "00000001", "00000002.wal")),
        "gen 1 segment 2 exists",
      );
      assert(
        existsSync(join(replicaDir, "frames", "00000002", "00000001.wal")),
        "gen 2 segment 1 flushed on close",
      );

      // Restore latest.
      const restoreDir = join(dir, "restored");
      const latestPath = join(restoreDir, "latest.db");
      const resLatest = await ReplicatedDb.restore(latestPath, source);
      assert(resLatest.generation === 2, "latest restore uses generation 2");
      assert(resLatest.segmentsReplayed === 1, "replays gen 2 segment");
      const latestDb = await Database.open(latestPath);
      const latestRows = await latestDb.query<Item>(
        "SELECT id, name FROM items ORDER BY id",
      );
      await latestDb.close();
      same(
        latestRows.map((r) => r.name).join(","),
        "batch-1a,batch-1b,batch-2,batch-3-on-close",
        "latest restore has all committed batches",
      );

      // PITR at t1 (Unix ms): should contain batch-1 only, even after checkpoint to gen 2.
      const pitr1Path = join(restoreDir, "pitr1.db");
      const resPitr1 = await ReplicatedDb.restore(pitr1Path, source, {
        at: t1,
      });
      assert(resPitr1.generation === 1, "PITR at t1 selects generation 1");
      assert(resPitr1.segmentsReplayed === 1, "PITR at t1 replays 1 segment");
      const pitr1Db = await Database.open(pitr1Path);
      const pitr1Rows = await pitr1Db.query<Item>(
        "SELECT id, name FROM items ORDER BY id",
      );
      await pitr1Db.close();
      same(
        pitr1Rows.map((r) => r.name).join(","),
        "batch-1a,batch-1b",
        "PITR at t1 has batch 1 and not batch 2 or 3",
      );

      // PITR at t2 (ISO-8601 string): should contain batch-1 and batch-2, not batch-3.
      const pitr2Path = join(restoreDir, "pitr2.db");
      const resPitr2 = await ReplicatedDb.restore(pitr2Path, source, {
        at: new Date(t2).toISOString(),
      });
      assert(resPitr2.generation === 1, "PITR at t2 selects generation 1");
      assert(resPitr2.segmentsReplayed === 2, "PITR at t2 replays 2 segments");
      const pitr2Db = await Database.open(pitr2Path);
      const pitr2Rows = await pitr2Db.query<Item>(
        "SELECT id, name FROM items ORDER BY id",
      );
      await pitr2Db.close();
      same(
        pitr2Rows.map((r) => r.name).join(","),
        "batch-1a,batch-1b,batch-2",
        "PITR at t2 has batch 1 and batch 2, not batch 3",
      );

      // Verify zero leftover temporary files in restoreDir.
      const leftovers = readdirSync(restoreDir).filter(
        (f) => f.includes(".tmp") || f.endsWith("-wal") || f.endsWith("-shm"),
      );
      same(
        leftovers.join(","),
        "",
        "no leftover temp or WAL files after restore",
      );
    } catch (e) {
      failMsg = e.message;
    } finally {
      removed(dir);
    }
    assert(failMsg === "", "unexpected error: " + failMsg);
  },
  { timeout: 60_000 },
);

test(
  "s3:// replication works end-to-end against a mock SigV4 S3 server with PITR",
  async () => {
    const dir = scratch("fish-sqlite-rep-s3-");
    const port = shared({ n: new Atomic(0) });
    const seen = port.clone();
    const store = shared({ objects: new Lock(new Map<string, u8[]>()) });
    const storeForServer = store.clone();
    let server: HttpServer | null = null;
    let errMsg = "";
    try {
      server = await serve(
        {
          port: 0,
          hostname: "127.0.0.1",
          onListen: (info: ServeInfo) => {
            seen.n.store(info.port);
          },
        },
        async (req: Request) => {
          try {
            return await handleS3(storeForServer.clone(), req);
          } catch (_e) {
            return s3Error(400, "BadRequest");
          }
        },
      );
      while (port.n.load() === 0) await sleep(1);
      const endpoint = "http://127.0.0.1:" + String(port.n.load());
      const repOpts: ReplicateOptions = {
        url: "s3://backups/prod/sqlite",
        endpoint,
        region: "us-east-1",
        accessKeyId: S3_KEY_ID,
        secretAccessKey: S3_SECRET,
      };

      const dbPath = join(dir, "prod.db");
      const rep = await ReplicatedDb.open(dbPath, repOpts.clone());
      await rep.db.exec(
        "CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT NOT NULL)",
      );
      await rep.db.run("INSERT INTO items (name) VALUES (?)", ["s3-first"]);
      const s1 = await rep.sync();
      const t1 = s1.timestampMs;

      await sleep(30);
      await rep.db.run("INSERT INTO items (name) VALUES (?)", ["s3-second"]);
      await rep.checkpoint();
      await rep.db.run("INSERT INTO items (name) VALUES (?)", ["s3-third"]);
      await rep.sync();
      await rep.close();

      const hasManifest = store.objects.update((m) =>
        m.has("prod/sqlite/manifest.json"),
      );
      assert(hasManifest, "manifest uploaded to S3 under prefix");

      const latestPath = join(dir, "s3-latest.db");
      await ReplicatedDb.restore(latestPath, repOpts.clone());
      const latestDb = await Database.open(latestPath);
      const latestRows = await latestDb.query<Item>(
        "SELECT id, name FROM items ORDER BY id",
      );
      await latestDb.close();
      same(
        latestRows.map((r) => r.name).join(","),
        "s3-first,s3-second,s3-third",
        "S3 latest restore matches all writes",
      );

      const pitrPath = join(dir, "s3-pitr.db");
      await ReplicatedDb.restore(pitrPath, "s3://backups/prod/sqlite", {
        at: t1,
        endpoint,
        region: "us-east-1",
        accessKeyId: S3_KEY_ID,
        secretAccessKey: S3_SECRET,
      });
      const pitrDb = await Database.open(pitrPath);
      const pitrRows = await pitrDb.query<Item>(
        "SELECT id, name FROM items ORDER BY id",
      );
      await pitrDb.close();
      same(
        pitrRows.map((r) => r.name).join(","),
        "s3-first",
        "S3 PITR at t1 restores first batch only",
      );
    } catch (e) {
      errMsg = e.message;
    }
    if (server !== null) {
      server.stop();
      await server.finished;
    }
    removed(dir);
    assert(errMsg === "", "unexpected S3 test error: " + errMsg);
  },
  { timeout: 60_000, leaks: false },
);

test(
  "restore fails closed on tampered WAL segment or snapshot checksum",
  async () => {
    const dir = scratch("fish-sqlite-rep-tamper-");
    let failMsg = "";
    try {
      const dbPath = join(dir, "source.db");
      const replicaDir = join(dir, "replica");
      const source = "file://" + replicaDir;

      const rep = await ReplicatedDb.open(dbPath, source);
      await rep.db.exec("CREATE TABLE t (x TEXT)");
      await rep.db.run("INSERT INTO t VALUES (?)", ["trusted"]);
      await rep.sync();
      await rep.close();

      // Tamper with WAL segment 1.
      const segPath = join(replicaDir, "frames", "00000001", "00000001.wal");
      let segBytes = readFileSync(segPath);
      const origByte = segBytes[0]!;
      segBytes[0] = (origByte ^ 0xff) as u8;
      writeFileSync(segPath, segBytes.clone());

      const out1 = join(dir, "out1.db");
      let walErr = "";
      try {
        await ReplicatedDb.restore(out1, source);
      } catch (e) {
        if (e instanceof SqliteError) walErr = e.message;
      }
      assert(
        walErr.includes("checksum mismatch"),
        "expected WAL checksum mismatch error, got: " + walErr,
      );
      assert(!existsSync(out1), "failed restore does not create target file");

      // Restore WAL byte, then tamper with snapshot 1.
      segBytes[0] = origByte;
      writeFileSync(segPath, segBytes.clone());
      const snapPath = join(replicaDir, "snapshots", "00000001.db");
      let snapBytes = readFileSync(snapPath);
      snapBytes[0] = (snapBytes[0]! ^ 0xff) as u8;
      writeFileSync(snapPath, snapBytes);

      const out2 = join(dir, "out2.db");
      let snapErr = "";
      try {
        await ReplicatedDb.restore(out2, source);
      } catch (e) {
        if (e instanceof SqliteError) snapErr = e.message;
      }
      assert(
        snapErr.includes("checksum mismatch"),
        "expected snapshot checksum mismatch error, got: " + snapErr,
      );
      assert(!existsSync(out2), "failed snapshot restore does not create target");

      const leftovers = readdirSync(dir).filter((f) => f.includes(".tmp"));
      same(
        leftovers.join(","),
        "",
        "no leftover temp files after tamper failure",
      );
    } catch (e) {
      failMsg = e.message;
    } finally {
      removed(dir);
    }
    assert(failMsg === "", "unexpected tamper test error: " + failMsg);
  },
  { timeout: 60_000 },
);

test(
  "validation errors, overwrite protection, periodic interval sync, and std:sqlite wiring",
  async () => {
    const dir = scratch("fish-sqlite-rep-errors-");
    let failMsg = "";
    try {
      // :memory: with replicate is refused.
      let memErr = "";
      try {
        const _db = await ReplicatedDb.open(
          ":memory:",
          "file://" + join(dir, "r1"),
        );
      } catch (e) {
        if (e instanceof SqliteError) memErr = e.message;
      }
      assert(
        memErr.includes("in-memory"),
        "expected in-memory refusal, got: " + memErr,
      );

      // Invalid URL scheme is refused.
      let schemeErr = "";
      try {
        const _db = await ReplicatedDb.open(
          join(dir, "bad.db"),
          "http://bucket/prefix",
        );
      } catch (e) {
        if (e instanceof SqliteError) schemeErr = e.message;
      }
      assert(
        schemeErr.includes("s3:// or file://"),
        "expected invalid scheme refusal, got: " + schemeErr,
      );

      // Readonly database with replicate is refused.
      let roErr = "";
      try {
        const _db = await ReplicatedDb.open(
          join(dir, "ro.db"),
          "file://" + join(dir, "r2"),
          true,
        );
      } catch (e) {
        if (e instanceof SqliteError) roErr = e.message;
      }
      assert(
        roErr.includes("readonly"),
        "expected readonly refusal, got: " + roErr,
      );

      // Periodic interval sync ships writes and shuts down cleanly on close.
      const periodicReplica = "file://" + join(dir, "periodic");
      const periodicDb = await ReplicatedDb.open(join(dir, "periodic.db"), {
        url: periodicReplica,
        intervalMs: 20,
      });
      await periodicDb.db.exec("CREATE TABLE p (v TEXT)");
      await periodicDb.db.run("INSERT INTO p VALUES (?)", ["auto-shipped"]);
      await sleep(70);
      await periodicDb.close();

      // Refuse overwrite when target already exists unless overwrite: true.
      const existing = join(dir, "existing.db");
      writeFileSync(existing, "sentinel");
      let overwriteErr = "";
      try {
        await ReplicatedDb.restore(existing, periodicReplica);
      } catch (e) {
        if (e instanceof SqliteError) overwriteErr = e.message;
      }
      assert(
        overwriteErr.includes("already exists"),
        "expected overwrite refusal, got: " + overwriteErr,
      );
      same(
        new TextDecoder().decode(readFileSync(existing)),
        "sentinel",
        "existing file untouched when overwrite is false",
      );

      // With overwrite: true, replaces target cleanly.
      await ReplicatedDb.restore(existing, periodicReplica, { overwrite: true });
      const opened = await Database.open(existing);
      const rows = await opened.query<{ v: string }>("SELECT v FROM p");
      await opened.close();
      same(
        rows.map((r) => r.v).join(","),
        "auto-shipped",
        "overwrite restore works",
      );

      // Point-in-time before any snapshot fails cleanly.
      let earlyErr = "";
      try {
        await ReplicatedDb.restore(join(dir, "early.db"), periodicReplica, {
          at: 1,
        });
      } catch (e) {
        if (e instanceof SqliteError) earlyErr = e.message;
      }
      assert(
        earlyErr.includes("no backup snapshot"),
        "expected early PITR error, got: " + earlyErr,
      );

      // Capabilities check: std:sqlite declares both fs and net.
      const needs = moduleNeeds("sqlite", "*") ?? [];
      assert(
        needs.includes("fs") && needs.includes("net"),
        "sqlite module capabilities include fs and net",
      );

      // Verify STD_MODULES["sqlite"] wires Database.open, sync, checkpoint, and Database.restore.
      const sqliteSrc = STD_MODULES["sqlite"] ?? "";
      assert(
        sqliteSrc.includes("replicate?: string | ReplicateOptions") &&
          sqliteSrc.includes("static async restore(") &&
          sqliteSrc.includes("async sync(") &&
          sqliteSrc.includes("async checkpoint("),
        "std:sqlite includes replication and restore API",
      );
    } catch (e) {
      failMsg = e.message;
    } finally {
      removed(dir);
    }
    assert(failMsg === "", "unexpected validation test error: " + failMsg);
  },
  { timeout: 60_000 },
);
