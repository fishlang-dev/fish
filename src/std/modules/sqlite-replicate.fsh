import { hash, randomBytes } from "crypto";
import {
  existsSync,
  mkdirSync,
  readFileSync,
  renameSync,
  unlinkSync,
  writeFileAtomicSync,
  writeFileSync,
} from "std:fs";
import { dirname, join as __replicateJoin } from "std:path";
import { S3Client, S3Error, type S3Options } from "std:s3";
import { Database, SqliteError } from "std:sqlite";

// Where WAL frames and base snapshots are shipped: an s3://bucket/prefix or file:///dir/prefix
// URL, with optional S3 endpoint, credentials, region and periodic sync interval.
export type ReplicateOptions = {
  url: string;
  endpoint?: string;
  accessKeyId?: string;
  secretAccessKey?: string;
  sessionToken?: string;
  region?: string;
  virtualHostedStyle?: boolean;
  intervalMs?: i64;
};

// What one replication sync shipped to object storage.
export type SyncResult = {
  generation: i64;
  txid: i64;
  shippedBytes: i64;
  snapshotUploaded: boolean;
  timestampMs: i64;
};

// What a WAL checkpoint moved into the main database file and the active generation after it.
export type CheckpointResult = {
  busy: i64;
  log: i64;
  checkpointed: i64;
  generation: i64;
};

// How Database.restore reconstructs a database from object storage: at is an optional Unix
// millisecond timestamp or ISO-8601 string for point-in-time recovery, and overwrite allows
// replacing an existing target file.
export type RestoreOptions = {
  at?: i64 | string;
  overwrite?: boolean;
  endpoint?: string;
  accessKeyId?: string;
  secretAccessKey?: string;
  sessionToken?: string;
  region?: string;
  virtualHostedStyle?: boolean;
};

// What Database.restore reconstructed on disk.
export type RestoreResult = {
  path: string;
  generation: i64;
  txid: i64;
  segmentsReplayed: i64;
  timestampMs: i64;
};

// Replication manifest persisted at manifest.json in the object store.
type ManifestSnapshot = {
  key: string;
  size: i64;
  sha256: string;
  timestampMs: i64;
  createdAt: string;
};

type ManifestSegment = {
  txid: i64;
  key: string;
  offset: i64;
  size: i64;
  sha256: string;
  timestampMs: i64;
  createdAt: string;
};

type ManifestGeneration = {
  generation: i64;
  walSalt: string;
  snapshot: ManifestSnapshot;
  segments: ManifestSegment[];
};

type ReplicationManifest = {
  version: i64;
  currentGeneration: i64;
  updatedAt: string;
  generations: ManifestGeneration[];
};

type ReplicaTarget = {
  scheme: string;
  baseDir: string;
  prefix: string;
  s3Options: S3Options | null;
};

type ReplicaState = {
  path: string;
  target: ReplicaTarget;
  manifest: ReplicationManifest;
  generation: i64;
  hasSnapshot: boolean;
  walSalt: string;
  walOffset: i64;
  txid: i64;
  closed: boolean;
};

export type Replicator = shared<{
  state: Lock<ReplicaState>;
  ops: Semaphore;
  stop: Atomic<i64>;
  hasBg: boolean;
  bgDone: Channel<boolean>;
}>;

const REPLICA_HEX = "0123456789abcdef";

function hexRange(bytes: Ref<u8[]>, start: usize, end: usize): string {
  let out = "";
  for (let i: usize = start; i < end && i < bytes.length; i++) {
    const b = bytes[i]!;
    out += REPLICA_HEX[(b >> 4) as usize]! + REPLICA_HEX[(b & 15) as usize]!;
  }
  return out;
}

function pad8(n: i64): string {
  let s = String(n);
  while (s.length < 8) s = "0" + s;
  return s;
}

function readU32BE(bytes: Ref<u8[]>, at: usize): i64 {
  return (
    ((bytes[at]! as i64) << 24) |
    ((bytes[at + 1]! as i64) << 16) |
    ((bytes[at + 2]! as i64) << 8) |
    (bytes[at + 3]! as i64)
  );
}

// Inspects a SQLite WAL buffer, returning the 8-byte header salt as hex and the byte length of all
// complete frames currently present.
function parseWalInfo(walBytes: Ref<u8[]>): { salt: string; completeLen: i64 } {
  if (walBytes.length < 32) return { salt: "", completeLen: 0 };
  const magic = readU32BE(walBytes, 0);
  if (magic !== 0x377f0682 && magic !== 0x377f0683)
    return { salt: "", completeLen: 0 };
  const pageSize = readU32BE(walBytes, 8);
  if (pageSize < 512 || pageSize > 65536) return { salt: "", completeLen: 0 };
  const frameSize = 24 + pageSize;
  const total = walBytes.length as i64;
  const numFrames = (total - 32) / frameSize;
  const completeLen = 32 + numFrames * frameSize;
  return { salt: hexRange(walBytes, 16, 24), completeLen };
}

function validateRelKey(key: string): void throws SqliteError {
  if (
    key.length === 0 ||
    key.startsWith("/") ||
    key.includes("\0") ||
    key.includes("\\")
  )
    throw new SqliteError(
      "invalid object key in replication manifest: " + key,
      11,
    );
  for (const seg of key.split("/")) {
    if (seg === "" || seg === "." || seg === "..")
      throw new SqliteError(
        "invalid object key segment in replication manifest: " + key,
        11,
      );
  }
}

function parseReplicaTarget(
  spec: Ref<string | ReplicateOptions>,
  extra: Ref<RestoreOptions> | null = null,
): { target: ReplicaTarget; intervalMs: i64 } throws SqliteError {
  const url = typeof spec === "string" ? spec : spec.url;
  const intervalMs = typeof spec === "string" ? 0 : (spec.intervalMs ?? 0);
  if (intervalMs < 0)
    throw new SqliteError(
      "replication intervalMs can't be negative: " + String(intervalMs),
      21,
    );
  if (url.length === 0 || url.includes("\0"))
    throw new SqliteError(
      "invalid replication URL: expected an s3:// or file:// URL",
      21,
    );
  if (url.startsWith("file://")) {
    let dir = url.slice(7);
    if (dir.startsWith("localhost/")) dir = dir.slice(9);
    while (dir.length > 1 && dir.endsWith("/"))
      dir = dir.slice(0, (dir.length as i64) - 1);
    if (dir.length === 0 || !dir.startsWith("/"))
      throw new SqliteError(
        "invalid file:// replication URL '" +
          url +
          "': expected an absolute path like file:///path/to/dir",
        21,
      );
    return {
      target: { scheme: "file", baseDir: dir, prefix: "", s3Options: null },
      intervalMs,
    };
  }
  if (url.startsWith("s3://")) {
    const rest = url.slice(5);
    const slash = rest.indexOf("/");
    const bucket = slash < 0 ? rest : rest.slice(0, slash);
    let prefix = slash < 0 ? "" : rest.slice(slash + 1);
    while (prefix.startsWith("/")) prefix = prefix.slice(1);
    while (prefix.endsWith("/"))
      prefix = prefix.slice(0, (prefix.length as i64) - 1);
    if (
      bucket.length === 0 ||
      bucket.includes(" ") ||
      bucket === "." ||
      bucket === ".."
    )
      throw new SqliteError(
        "invalid s3:// replication URL '" +
          url +
          "': bucket name is missing or invalid",
        21,
      );
    let s3Opts: S3Options = { bucket };
    const endpoint =
      (typeof spec === "string" ? undefined : spec.endpoint) ??
      (extra !== null ? extra.endpoint : undefined);
    const region =
      (typeof spec === "string" ? undefined : spec.region) ??
      (extra !== null ? extra.region : undefined);
    const accessKeyId =
      (typeof spec === "string" ? undefined : spec.accessKeyId) ??
      (extra !== null ? extra.accessKeyId : undefined);
    const secretAccessKey =
      (typeof spec === "string" ? undefined : spec.secretAccessKey) ??
      (extra !== null ? extra.secretAccessKey : undefined);
    const sessionToken =
      (typeof spec === "string" ? undefined : spec.sessionToken) ??
      (extra !== null ? extra.sessionToken : undefined);
    const virtualHostedStyle =
      (typeof spec === "string" ? undefined : spec.virtualHostedStyle) ??
      (extra !== null ? extra.virtualHostedStyle : undefined);
    if (endpoint !== undefined) s3Opts.endpoint = endpoint;
    if (region !== undefined) s3Opts.region = region;
    if (accessKeyId !== undefined) s3Opts.accessKeyId = accessKeyId;
    if (secretAccessKey !== undefined) s3Opts.secretAccessKey = secretAccessKey;
    if (sessionToken !== undefined) s3Opts.sessionToken = sessionToken;
    if (virtualHostedStyle !== undefined)
      s3Opts.virtualHostedStyle = virtualHostedStyle;
    return {
      target: { scheme: "s3", baseDir: "", prefix, s3Options: s3Opts },
      intervalMs,
    };
  }
  throw new SqliteError(
    "invalid replication URL '" + url + "': expected an s3:// or file:// URL",
    21,
  );
}

function fullS3Key(target: Ref<ReplicaTarget>, relKey: string): string {
  return target.prefix.length > 0 ? target.prefix + "/" + relKey : relKey;
}

async function storePut(
  target: Ref<ReplicaTarget>,
  relKey: string,
  data: u8[],
  contentType: string,
): Promise<void> throws SqliteError {
  validateRelKey(relKey);
  if (target.scheme === "file") {
    const dest = __replicateJoin(target.baseDir, relKey);
    try {
      await spawnBlocking(() => {
        mkdirSync(dirname(dest), { recursive: true });
        writeFileAtomicSync(dest, data);
      });
    } catch (e) {
      throw new SqliteError(
        "failed to write replicated object '" + relKey + "': " + e.message,
        10,
      );
    }
    return;
  }
  const client = new S3Client(target.s3Options!.clone());
  const key = fullS3Key(target, relKey);
  try {
    await client.write(key, data, { type: contentType });
  } catch (e) {
    throw new SqliteError(
      "failed to upload replicated object '" + relKey + "' to S3: " + e.message,
      10,
    );
  }
}

async function storeGet(
  target: Ref<ReplicaTarget>,
  relKey: string,
): Promise<u8[] | null> throws SqliteError {
  validateRelKey(relKey);
  if (target.scheme === "file") {
    const src = __replicateJoin(target.baseDir, relKey);
    try {
      return await spawnBlocking((): u8[] | null => {
        if (!existsSync(src)) return null;
        return readFileSync(src);
      });
    } catch (e) {
      throw new SqliteError(
        "failed to read replicated object '" + relKey + "': " + e.message,
        10,
      );
    }
  }
  const client = new S3Client(target.s3Options!.clone());
  const key = fullS3Key(target, relKey);
  try {
    const file = client.file(key);
    return await file.bytes();
  } catch (e) {
    if (e instanceof S3Error && (e.status === 404 || e.code === "NoSuchKey"))
      return null;
    throw new SqliteError(
      "failed to fetch replicated object '" + relKey + "' from S3: " + e.message,
      10,
    );
  }
}

function readLocalBytes(path: string): u8[] throws IoError {
  if (!existsSync(path)) return [];
  return readFileSync(path);
}

function removeIfExists(path: string): void {
  try {
    if (existsSync(path)) unlinkSync(path);
  } catch (_e) {}
}

async function loadManifest(
  target: Ref<ReplicaTarget>,
): Promise<ReplicationManifest | null> throws SqliteError {
  const raw = await storeGet(target, "manifest.json");
  if (raw === null) return null;
  const text = new TextDecoder().decode(raw);
  try {
    const m = JSON.parse<ReplicationManifest>(text);
    if (m.version !== 1)
      throw new SqliteError(
        "unsupported replication manifest version: " + String(m.version),
        11,
      );
    return m;
  } catch (e) {
    if (e instanceof SqliteError) throw e;
    throw new SqliteError("corrupted replication manifest: " + e.message, 11);
  }
}

function emptyManifest(): ReplicationManifest {
  return {
    version: 1,
    currentGeneration: 0,
    updatedAt: "",
    generations: [],
  };
}

// Validates path + options and prepares the Replicator state for a database.
export async function prepareReplicator(
  path: string,
  readonly: boolean,
  spec: Ref<string | ReplicateOptions>,
): Promise<{ replicator: Replicator; intervalMs: i64 }> throws SqliteError {
  if (path === ":memory:" || path === "" || path.startsWith("file::memory:"))
    throw new SqliteError(
      "cannot enable replication on an in-memory database",
      21,
    );
  if (readonly)
    throw new SqliteError(
      "cannot enable replication on a readonly database",
      21,
    );
  const parsed = parseReplicaTarget(spec);
  const target = parsed.target;
  const existing = await loadManifest(target);
  const manifest = existing ?? emptyManifest();
  let generation: i64 = manifest.currentGeneration;
  let hasSnapshot = false;
  let walSalt = "";
  let walOffset: i64 = 0;
  let txid: i64 = 0;
  if (manifest.generations.length > 0) {
    const last = manifest.generations[manifest.generations.length - 1]!.clone();
    let localWal: u8[] = [];
    try {
      localWal = await spawnBlocking(() => readLocalBytes(path + "-wal"));
    } catch (_e) {}
    const info = parseWalInfo(localWal);
    if (
      last.walSalt.length > 0 &&
      info.salt === last.walSalt &&
      last.segments.length > 0
    ) {
      const lastSeg = last.segments[last.segments.length - 1]!.clone();
      const shippedEnd = lastSeg.offset + lastSeg.size;
      if (info.completeLen >= shippedEnd) {
        generation = last.generation;
        hasSnapshot = true;
        walSalt = last.walSalt.clone();
        walOffset = shippedEnd;
        txid = lastSeg.txid;
      }
    }
  }
  const replicator: Replicator = shared({
    state: new Lock<ReplicaState>({
      path: path.clone(),
      target,
      manifest,
      generation,
      hasSnapshot,
      walSalt,
      walOffset,
      txid,
      closed: false,
    }),
    ops: new Semaphore(1),
    stop: new Atomic(0),
    hasBg: parsed.intervalMs > 0,
    bgDone: new Channel<boolean>(1),
  });
  return { replicator, intervalMs: parsed.intervalMs };
}

export async function startReplicatorInterval(
  rep: Replicator,
  intervalMs: i64,
): Promise<void> {
  if (intervalMs <= 0) return;
  spawn(async () => {
    while (rep.stop.load() === 0) {
      let waited: i64 = 0;
      while (waited < intervalMs && rep.stop.load() === 0) {
        const stepMs = Math.min(intervalMs - waited, 25);
        await sleep(stepMs);
        waited += stepMs;
      }
      if (rep.stop.load() !== 0) break;
      try {
        const _permit = await rep.ops.acquire();
        if (rep.stop.load() === 0) await syncReplicaLocked(rep);
      } catch (_e) {}
    }
    rep.bgDone.trySend(true);
  });
}

// Ships any unshipped base snapshot and complete WAL frames to object storage.
// Caller must hold replica.ops semaphore.
async function syncReplicaLocked(
  replica: Ref<Replicator>,
): Promise<SyncResult> throws SqliteError {
  const snap = replica.state.update((s) => {
    return {
      closed: s.closed,
      path: s.path.clone(),
      target: s.target.clone(),
      manifest: s.manifest.clone(),
      generation: s.generation,
      hasSnapshot: s.hasSnapshot,
      walSalt: s.walSalt.clone(),
      walOffset: s.walOffset,
      txid: s.txid,
    };
  });
  if (snap.closed) throw new SqliteError("the database is closed", 21);

  const dbPath = snap.path.clone();
  const walPath = snap.path + "-wal";
  let walBytes: u8[] = [];
  try {
    walBytes = await spawnBlocking(() => readLocalBytes(walPath));
  } catch (e) {
    throw new SqliteError("failed to read WAL file: " + e.message, 10);
  }

  const walInfo = parseWalInfo(walBytes);
  let generation = snap.generation;
  let hasSnapshot = snap.hasSnapshot;
  let walSalt = snap.walSalt;
  let walOffset = snap.walOffset;
  let txid = snap.txid;
  let manifest = snap.manifest;

  let needSnapshot = !hasSnapshot;
  if (
    hasSnapshot &&
    walSalt.length > 0 &&
    walInfo.salt.length > 0 &&
    (walInfo.salt !== walSalt || walInfo.completeLen < walOffset)
  ) {
    needSnapshot = true;
    walOffset = 0;
    txid = 0;
    walSalt = "";
  }

  if (!needSnapshot && walInfo.completeLen <= walOffset) {
    return {
      generation,
      txid,
      shippedBytes: 0,
      snapshotUploaded: false,
      timestampMs: Date.now(),
    };
  }

  let snapshotUploaded = false;
  let shippedBytes: i64 = 0;
  let now = Date.now();

  if (needSnapshot) {
    let dbBytes: u8[] = [];
    try {
      dbBytes = await spawnBlocking(() => readLocalBytes(dbPath));
    } catch (e) {
      throw new SqliteError("failed to read database file: " + e.message, 10);
    }
    now = Date.now();
    const createdAt = new Date(now).toISOString();
    const nextGen = manifest.currentGeneration + 1;
    const snapKey = "snapshots/" + pad8(nextGen) + ".db";
    const snapSha = hash("sha256", dbBytes.clone(), "hex");
    const snapSize = dbBytes.length as i64;
    await storePut(snap.target, snapKey, dbBytes, "application/octet-stream");
    manifest.generations.push({
      generation: nextGen,
      walSalt: walInfo.salt.clone(),
      snapshot: {
        key: snapKey,
        size: snapSize,
        sha256: snapSha,
        timestampMs: now,
        createdAt,
      },
      segments: [],
    });
    manifest.currentGeneration = nextGen;
    generation = nextGen;
    hasSnapshot = true;
    walOffset = 0;
    txid = 0;
    walSalt = walInfo.salt.clone();
    snapshotUploaded = true;
  }

  if (walInfo.completeLen > walOffset) {
    const delta = walBytes.slice(walOffset, walInfo.completeLen);
    now = Date.now();
    const createdAt = new Date(now).toISOString();
    const nextTxid = txid + 1;
    const segKey =
      "frames/" + pad8(generation) + "/" + pad8(nextTxid) + ".wal";
    const segSha = hash("sha256", delta.clone(), "hex");
    const segSize = delta.length as i64;
    await storePut(snap.target, segKey, delta, "application/octet-stream");
    const lastIdx = manifest.generations.length - 1;
    if (manifest.generations[lastIdx]!.walSalt.length === 0)
      manifest.generations[lastIdx]!.walSalt = walInfo.salt.clone();
    manifest.generations[lastIdx]!.segments.push({
      txid: nextTxid,
      key: segKey,
      offset: walOffset,
      size: segSize,
      sha256: segSha,
      timestampMs: now,
      createdAt,
    });
    txid = nextTxid;
    walOffset = walInfo.completeLen;
    walSalt = walInfo.salt.clone();
    shippedBytes = segSize;
  }

  if (snapshotUploaded || shippedBytes > 0) {
    manifest.updatedAt = new Date(now).toISOString();
    const encoded = new TextEncoder().encode(JSON.stringify(manifest));
    await storePut(snap.target, "manifest.json", encoded, "application/json");
    replica.state.update((s) => {
      s.manifest = manifest.clone();
      s.generation = generation;
      s.hasSnapshot = hasSnapshot;
      s.walSalt = walSalt.clone();
      s.walOffset = walOffset;
      s.txid = txid;
    });
  }

  return {
    generation,
    txid,
    shippedBytes,
    snapshotUploaded,
    timestampMs: now,
  };
}

// Uploads a new compacted base snapshot after a successful TRUNCATE checkpoint, keeping prior
// generations in manifest.json for point-in-time recovery.
async function uploadCompactedSnapshotLocked(
  replica: Ref<Replicator>,
): Promise<i64> throws SqliteError {
  const snap = replica.state.update((s) => {
    return {
      path: s.path.clone(),
      target: s.target.clone(),
      manifest: s.manifest.clone(),
    };
  });
  const dbPath = snap.path.clone();
  let dbBytes: u8[] = [];
  try {
    dbBytes = await spawnBlocking(() => readLocalBytes(dbPath));
  } catch (e) {
    throw new SqliteError(
      "failed to read compacted database after checkpoint: " + e.message,
      10,
    );
  }
  const now = Date.now();
  const createdAt = new Date(now).toISOString();
  let manifest = snap.manifest;
  const nextGen = manifest.currentGeneration + 1;
  const snapKey = "snapshots/" + pad8(nextGen) + ".db";
  const snapSha = hash("sha256", dbBytes.clone(), "hex");
  const snapSize = dbBytes.length as i64;
  await storePut(snap.target, snapKey, dbBytes, "application/octet-stream");
  manifest.generations.push({
    generation: nextGen,
    walSalt: "",
    snapshot: {
      key: snapKey,
      size: snapSize,
      sha256: snapSha,
      timestampMs: now,
      createdAt,
    },
    segments: [],
  });
  manifest.currentGeneration = nextGen;
  manifest.updatedAt = createdAt;
  const encoded = new TextEncoder().encode(JSON.stringify(manifest));
  await storePut(snap.target, "manifest.json", encoded, "application/json");
  replica.state.update((s) => {
    s.manifest = manifest.clone();
    s.generation = nextGen;
    s.hasSnapshot = true;
    s.walSalt = "";
    s.walOffset = 0;
    s.txid = 0;
  });
  return nextGen;
}

export async function syncReplicator(
  rep: Ref<Replicator>,
): Promise<SyncResult> throws SqliteError {
  const _permit = await rep.ops.acquire();
  return await syncReplicaLocked(rep);
}

export async function checkpointReplicator(
  db: Ref<Database>,
  rep: Ref<Replicator>,
): Promise<CheckpointResult> throws SqliteError {
  const _permit = await rep.ops.acquire();
  await syncReplicaLocked(rep);
  let busy: i64 = 0;
  let log: i64 = 0;
  let checkpointed: i64 = 0;
  try {
    const row = await db.queryOne<{
      busy: i64;
      log: i64;
      checkpointed: i64;
    }>("PRAGMA wal_checkpoint(TRUNCATE)");
    if (row !== null) {
      busy = row.busy;
      log = row.log;
      checkpointed = row.checkpointed;
    }
  } catch (e) {
    if (e instanceof SqliteError) throw e;
    throw new SqliteError(e.message, 1);
  }
  let gen = rep.state.update((s) => s.generation);
  if (busy === 0) {
    gen = await uploadCompactedSnapshotLocked(rep);
  }
  return { busy, log, checkpointed, generation: gen };
}

export async function closeReplicator(rep: Ref<Replicator>): Promise<void> {
  const firstStop = rep.stop.exchange(1) === 0;
  if (firstStop && rep.hasBg) {
    await rep.bgDone.receive();
  }
  const _permit = await rep.ops.acquire();
  const alreadyClosed = rep.state.update((s) => s.closed);
  if (!alreadyClosed) {
    try {
      await syncReplicaLocked(rep);
    } catch (_e) {}
    rep.state.update((s) => {
      s.closed = true;
    });
  }
}

function parseRestoreTime(at: i64 | string): i64 throws SqliteError {
  if (typeof at === "string") {
    const parsed = Date.parse(at);
    if (parsed === undefined)
      throw new SqliteError(
        "invalid point-in-time timestamp '" +
          at +
          "': expected Unix milliseconds or an ISO-8601 timestamp",
        21,
      );
    return parsed;
  }
  return at;
}

// Reconstructs a SQLite database from object storage at targetPath, verifying SHA-256 checksums,
// replaying WAL segments up to options.at (or latest), verifying SQLite integrity, and atomically
// renaming into place with zero leftover temporary files.
export async function restoreFromReplica(
  targetPath: string,
  source: string | ReplicateOptions,
  options: RestoreOptions = {},
): Promise<RestoreResult> throws SqliteError {
  if (
    targetPath.length === 0 ||
    targetPath === ":memory:" ||
    targetPath.startsWith("file::memory:") ||
    targetPath.includes("\0")
  )
    throw new SqliteError(
      "invalid restore target path: '" + targetPath + "'",
      14,
    );
  if (options.overwrite !== true && existsSync(targetPath))
    throw new SqliteError(
      "restore target already exists: '" +
        targetPath +
        "'; pass { overwrite: true } to replace it",
      14,
    );
  const { target } = parseReplicaTarget(source, options);
  const targetMs: i64 | null =
    options.at !== undefined ? parseRestoreTime(options.at!) : null;

  const manifest = await loadManifest(target);
  if (manifest === null || manifest.generations.length === 0)
    throw new SqliteError(
      "no replication manifest or backup generations found at source",
      14,
    );

  let chosen: ManifestGeneration | null = null;
  if (targetMs === null) {
    chosen = manifest.generations[manifest.generations.length - 1]!.clone();
  } else {
    for (const g of manifest.generations) {
      if (g.snapshot.timestampMs <= targetMs) chosen = g.clone();
    }
  }
  if (chosen === null)
    throw new SqliteError(
      "no backup snapshot exists at or before the requested point in time",
      14,
    );

  const snapBytes = await storeGet(target, chosen.snapshot.key);
  if (snapBytes === null)
    throw new SqliteError(
      "missing snapshot object: " + chosen.snapshot.key,
      14,
    );
  const actualSnapSha = hash("sha256", snapBytes.clone(), "hex");
  if (actualSnapSha !== chosen.snapshot.sha256)
    throw new SqliteError(
      "checksum mismatch for snapshot '" +
        chosen.snapshot.key +
        "': expected " +
        chosen.snapshot.sha256 +
        ", got " +
        actualSnapSha,
      11,
    );

  let selected: ManifestSegment[] = [];
  for (const seg of chosen.segments) {
    if (targetMs === null || seg.timestampMs <= targetMs)
      selected.push(seg.clone());
  }
  selected.sort((a, b) => (a.txid < b.txid ? -1 : a.txid > b.txid ? 1 : 0));

  let walCombined: u8[] = [];
  let lastTxid: i64 = 0;
  let lastTimestamp = chosen.snapshot.timestampMs;
  for (const seg of selected) {
    const segBytes = await storeGet(target, seg.key);
    if (segBytes === null)
      throw new SqliteError("missing WAL segment object: " + seg.key, 14);
    const actualSha = hash("sha256", segBytes.clone(), "hex");
    if (actualSha !== seg.sha256)
      throw new SqliteError(
        "checksum mismatch for WAL segment '" +
          seg.key +
          "': expected " +
          seg.sha256 +
          ", got " +
          actualSha,
        11,
      );
    for (const b of segBytes) walCombined.push(b);
    lastTxid = seg.txid;
    lastTimestamp = seg.timestampMs;
  }

  const nonce = hexRange(randomBytes(8), 0, 8);
  const tmpPath = targetPath + ".restore-" + nonce + ".tmp";
  const tmpWal = tmpPath + "-wal";
  const tmpShm = tmpPath + "-shm";

  const hasWal = walCombined.length > 0;
  try {
    await spawnBlocking(() => {
      mkdirSync(dirname(targetPath), { recursive: true });
      writeFileSync(tmpPath, snapBytes);
      if (hasWal) writeFileSync(tmpWal, walCombined);
    });

    const verifyDb = await Database.open(tmpPath);
    let verifyErr: SqliteError | null = null;
    try {
      if (hasWal) {
        await verifyDb.exec("PRAGMA wal_checkpoint(TRUNCATE)");
      }
      await verifyDb.exec("PRAGMA journal_mode = DELETE");
      const checkRows = await verifyDb.query<{ integrity_check: string }>(
        "PRAGMA integrity_check",
      );
      if (checkRows.length !== 1 || checkRows[0]!.integrity_check !== "ok")
        verifyErr = new SqliteError(
          "restored database failed integrity check",
          11,
        );
    } catch (e) {
      verifyErr =
        e instanceof SqliteError ? e : new SqliteError(e.message, 11);
    }
    await verifyDb.close();
    if (verifyErr !== null) throw verifyErr;

    await spawnBlocking(() => {
      removeIfExists(tmpWal);
      removeIfExists(tmpShm);
      if (options.overwrite === true) {
        removeIfExists(targetPath + "-wal");
        removeIfExists(targetPath + "-shm");
      }
      renameSync(tmpPath, targetPath);
    });
  } catch (e) {
    removeIfExists(tmpPath);
    removeIfExists(tmpWal);
    removeIfExists(tmpShm);
    if (e instanceof SqliteError) throw e;
    throw new SqliteError(
      "failed to restore database to '" + targetPath + "': " + e.message,
      10,
    );
  }

  return {
    path: targetPath,
    generation: chosen.generation,
    txid: lastTxid,
    segmentsReplayed: selected.length as i64,
    timestampMs: lastTimestamp,
  };
}
