// End-to-end unit tests for Database.backup(path, { pagesPerStep, pauseMs, progress }) in
// std:sqlite and SQLite's online backup C API in src/runtime/sqlite.c: live multi-table backup,
// in-memory backup, stepped progress reporting, concurrent writers during backup, atomic staging
// and cleanup on failure, and zero memory leaks under FISH_LEAKS=1.
import { spawnSync } from "std:child_process";
import { join } from "std:path";
import {
  fishc,
  read,
  removed,
  root,
  same,
  scratch,
  text,
  write,
} from "./support.fsh";

const RUNTIME_FILES: string[] = [
  "prelude.c",
  "strings.c",
  "profile.c",
  "collections.c",
  "sim_fs.c",
  "values.c",
  "numbers.c",
  "json.c",
  "process.c",
  "format.c",
  "CASEMAP",
  "casing.c",
  "timeline.c",
  "tasks.c",
  "sync.c",
  "signals.c",
  "reactor.c",
  "fs.c",
  "child.c",
  "net.c",
  "inspector.c",
  "start.c",
  "regex.c",
];

function extractCasemap(): string {
  const src = read(join(root(), "src", "casemap.fsh"));
  const marker = "String.raw`";
  const start = src.indexOf(marker);
  assert(start >= 0, "casemap.fsh should contain String.raw`");
  const end = src.lastIndexOf("`");
  assert(end > start, "casemap.fsh should close template literal");
  return src.slice(start + (marker.length as i64), end);
}

function assembleRuntime(): string {
  const r = root();
  let parts: string[] = [];
  for (const name of RUNTIME_FILES) {
    if (name === "CASEMAP") {
      parts.push(extractCasemap());
    } else {
      parts.push(read(join(r, "src", "runtime", name)));
    }
  }
  parts.push(
    `\nconst char *fsh_build_version(void) { return "0.0.0"; }\n` +
      `const char *fsh_build_commit(void) { return ""; }\n` +
      `const char *fsh_build_time(void) { return ""; }\n` +
      `const char *fsh_build_hash(void) { return ""; }\n`,
  );
  return parts.join("");
}

function assembleSqliteModule(): string {
  const r = root();
  let base = read(join(r, "src", "std", "modules", "sqlite.fsh"));
  // Strip std:s3 / std:migrations / std:jobs / SqliteQueue so the native link test only needs
  // runtime.c + sqlite.c + -lsqlite3, while keeping Database, Transaction, Statement, and all
  // backup code verbatim from src/std/modules/sqlite.fsh.
  base = base.replace(
    'import { S3Client, S3Error, type S3Options } from "std:s3";\n',
    "",
  );
  const migStart = base.indexOf("import {\n  __migrationOrder,");
  const migEnd = base.indexOf('} from "std:migrations";');
  if (migStart >= 0 && migEnd > migStart) {
    base =
      base.slice(0, migStart) +
      base.slice(migEnd + ('} from "std:migrations";'.length as i64));
  }
  const jobStart = base.indexOf("import {\n  __clampListLimit,");
  const jobEnd = base.indexOf('} from "std:jobs";');
  if (jobStart >= 0 && jobEnd > jobStart) {
    base =
      base.slice(0, jobStart) +
      base.slice(jobEnd + ('} from "std:jobs";'.length as i64));
  }
  const queueStart = base.indexOf("const SQLITE_SCHEMA =");
  if (queueStart >= 0) {
    base = base.slice(0, queueStart);
  }
  const migrateStart = base.indexOf("  // Applies each migration");
  const dialectStart = base.indexOf("  // std:db's Database");
  if (migrateStart >= 0 && dialectStart > migrateStart) {
    base = base.slice(0, migrateStart) + base.slice(dialectStart);
  }
  base = base
    .replaceAll("__holdsFloat(", "_testHoldsFloat(")
    .replaceAll("__traceQuery(", "_testTraceQuery(")
    .replaceAll("__traceDone(", "_testTraceDone(");
  const shims = `
function _testHoldsFloat(v: i64 | f64): boolean {
  return (v as f64) !== ((v as i64) as f64);
}
function _testTraceQuery(_kind: string, _sql: string): i64 { return 0; }
function _testTraceDone(_id: i64, _err: string | null): void {}
type ReplicateOptions = { url?: string };
type RestoreOptions = { at?: i64 };
type RestoreResult = { generation: i64 };
type SyncResult = { generation: i64 };
type CheckpointResult = { busy: i64; log: i64; checkpointed: i64; generation: i64 };
class Replicator { clone(): Replicator { return new Replicator(); } }
async function prepareReplicator(_p: string, _ro: boolean, _r: string | ReplicateOptions): Promise<{ replicator: Replicator; intervalMs: i64 }> throws SqliteError {
  return { replicator: new Replicator(), intervalMs: 0 };
}
async function startReplicatorInterval(_r: Replicator, _ms: i64): Promise<void> {}
async function restoreFromReplica(_t: string, _s: string | ReplicateOptions, _o: RestoreOptions): Promise<RestoreResult> throws SqliteError {
  return { generation: 0 };
}
async function syncReplicator(_r: Ref<Replicator>): Promise<SyncResult> throws SqliteError {
  return { generation: 0 };
}
async function checkpointReplicator(_db: Ref<Database>, _r: Ref<Replicator>): Promise<CheckpointResult> throws SqliteError {
  return { busy: 0, log: 0, checkpointed: 0, generation: 0 };
}
async function closeReplicator(_r: Ref<Replicator>): Promise<void> {}
`;
  return base + "\n" + shims;
}

test(
  "src/runtime/sqlite.c compiles cleanly with clang -Wall -Wextra -Werror",
  () => {
    const sqliteC = join(root(), "src", "runtime", "sqlite.c");
    const run = spawnSync("clang", [
      "-x",
      "c",
      "-fsyntax-only",
      "-Wall",
      "-Wextra",
      "-Werror",
      sqliteC,
    ]);
    assert(
      (run.status ?? -1) === 0,
      `sqlite.c syntax check failed:\n${text(run.stderr)}`,
    );
  },
  { timeout: 30_000 },
);

test(
  "Database.backup copies live databases, reports progress, allows concurrent writers, stages atomically, and has zero leaks under FISH_LEAKS=1",
  () => {
    const dir = scratch("fish-sqlite-backup-");
    const liveSqlite = join(dir, "live_sqlite.fsh");
    const mainFsh = join(dir, "main.fsh");
    const workDir = join(dir, "work");
    write(liveSqlite, assembleSqliteModule());
    write(
      mainFsh,
      `import {
  mkdirSync,
  readdirSync,
  readFileSync,
  writeFileSync,
} from "std:fs";
import { join } from "std:path";
import {
  Database,
  RowError,
  SqliteError,
  type BackupProgress,
} from "./live_sqlite.fsh";

function fail(msg: string): void {
  console.error("FAIL: " + msg);
  process.exit(1);
}

function check(cond: boolean, msg: string): void {
  if (!cond) fail(msg);
}

function assertNoTempFiles(dir: string, label: string): void throws IoError {
  const entries = readdirSync(dir);
  for (const name of entries) {
    if (name.includes(".tmp-")) {
      fail(label + ": leftover temp file " + name);
    }
  }
}

async function verifyIntegrity(path: string, label: string): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(path, { readonly: true });
  const row = await db.queryOne<{ integrity_check: string }>(
    "PRAGMA integrity_check",
  );
  await db.close();
  check(
    row !== null && row.integrity_check === "ok",
    label + ": PRAGMA integrity_check failed",
  );
}

async function testBasicAndMemory(work: string): Promise<void> throws SqliteError | RowError | IoError | Error {
  const srcPath = join(work, "basic_src.db");
  const dstPath = join(work, "basic_dst.db");
  const db = await Database.open(srcPath, { wal: true });
  await db.exec(
    "CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT NOT NULL, score REAL, tag TEXT);" +
    "CREATE TABLE notes (id INTEGER PRIMARY KEY, user_id INTEGER NOT NULL, body TEXT NOT NULL, raw BLOB);" +
    "CREATE INDEX notes_user ON notes (user_id);",
  );
  for (let i: i64 = 1; i <= 50; i++) {
    await db.run(
      "INSERT INTO users (id, name, score, tag) VALUES (?, ?, ?, ?)",
      [i, "user-" + String(i), (i as f64) * 1.5, i % 2 === 0 ? null : "odd"],
    );
    const blob: u8[] = [(i & 255) as u8, ((i * 7) & 255) as u8];
    await db.run(
      "INSERT INTO notes (user_id, body, raw) VALUES (?, ?, ?)",
      [i, "note body for user " + String(i), blob],
    );
  }
  await db.backup(dstPath);
  assertNoTempFiles(work, "basic");
  await db.close();

  await verifyIntegrity(dstPath, "basic");
  const copy = await Database.open(dstPath, { readonly: true });
  const uCount = await copy.queryOne<{ c: i64 }>("SELECT COUNT(*) AS c FROM users");
  const nCount = await copy.queryOne<{ c: i64 }>("SELECT COUNT(*) AS c FROM notes");
  check(uCount !== null && uCount.c === 50, "basic: expected 50 users");
  check(nCount !== null && nCount.c === 50, "basic: expected 50 notes");
  const u1 = await copy.queryOne<{ name: string; tag: string | null }>(
    "SELECT name, tag FROM users WHERE id = 1",
  );
  const u2 = await copy.queryOne<{ name: string; tag: string | null }>(
    "SELECT name, tag FROM users WHERE id = 2",
  );
  await copy.close();
  check(u1 !== null && u1.name === "user-1" && u1.tag === "odd", "basic: user 1 mismatch");
  check(u2 !== null && u2.name === "user-2" && u2.tag === null, "basic: user 2 mismatch");

  // Backup an in-memory database to disk.
  const memDst = join(work, "mem_dst.db");
  const mem = await Database.open(":memory:");
  await mem.exec("CREATE TABLE kv (k TEXT PRIMARY KEY, v TEXT NOT NULL)");
  await mem.run("INSERT INTO kv (k, v) VALUES (?, ?)", ["alpha", "one"]);
  await mem.run("INSERT INTO kv (k, v) VALUES (?, ?)", ["beta", "two"]);
  await mem.backup(memDst);
  await mem.close();

  await verifyIntegrity(memDst, "memory");
  const memCopy = await Database.open(memDst, { readonly: true });
  const rows = await memCopy.query<{ k: string; v: string }>(
    "SELECT k, v FROM kv ORDER BY k",
  );
  await memCopy.close();
  check(rows.length === 2 && rows[0]!.k === "alpha" && rows[1]!.v === "two", "memory: rows mismatch");
}

async function testProgress(work: string): Promise<void> throws SqliteError | RowError | IoError | Error {
  const srcPath = join(work, "progress_src.db");
  const dstPath = join(work, "progress_dst.db");
  const db = await Database.open(srcPath, { wal: true });
  const pad = "x".repeat(1024);
  await db.exec("CREATE TABLE chunks (id INTEGER PRIMARY KEY, payload TEXT NOT NULL)");
  let tx = await db.begin();
  for (let i: i64 = 1; i <= 140; i++) {
    await tx.run("INSERT INTO chunks (id, payload) VALUES (?, ?)", [
      i,
      String(i) + "-" + pad,
    ]);
  }
  await tx.commit();

  const events = shared({ list: new Lock<BackupProgress[]>([]) });
  const eventsForCb = events.clone();
  await db.backup(dstPath, {
    pagesPerStep: 5,
    pauseMs: 1,
    progress: (p: BackupProgress) => {
      eventsForCb.list.update((arr) => {
        arr.push({ remaining: p.remaining, total: p.total });
      });
    },
  });
  await db.close();

  const recorded = events.list.update((arr) => arr.clone());
  check(recorded.length >= 3, "progress: expected >= 3 progress callbacks, got " + String(recorded.length));
  let prev = recorded[0]!.total;
  for (const ev of recorded) {
    check(ev.total > 0, "progress: total must be > 0");
    check(ev.remaining >= 0 && ev.remaining <= ev.total, "progress: remaining out of range");
    check(ev.remaining <= prev, "progress: remaining must decrease");
    prev = ev.remaining;
  }
  check(recorded[recorded.length - 1]!.remaining === 0, "progress: final remaining must be 0");
  assertNoTempFiles(work, "progress");

  await verifyIntegrity(dstPath, "progress");
  const copy = await Database.open(dstPath, { readonly: true });
  const cnt = await copy.queryOne<{ c: i64 }>("SELECT COUNT(*) AS c FROM chunks");
  await copy.close();
  check(cnt !== null && cnt.c === 140, "progress: expected 140 rows");
}

async function testConcurrentWriter(work: string): Promise<void> throws SqliteError | RowError | IoError | Error {
  const srcPath = join(work, "concurrent_src.db");
  const dstPath = join(work, "concurrent_dst.db");
  const db = await Database.open(srcPath, { wal: true });
  const writer = await Database.open(srcPath, { wal: true });
  const pad = "w".repeat(1024);
  await db.exec("CREATE TABLE log (id INTEGER PRIMARY KEY, body TEXT NOT NULL)");
  let tx = await db.begin();
  for (let i: i64 = 1; i <= 100; i++) {
    await tx.run("INSERT INTO log (id, body) VALUES (?, ?)", [i, "init-" + pad]);
  }
  await tx.commit();

  const steps = shared({ n: new Atomic<i64>(0) });
  const written = shared({ n: new Atomic<i64>(0) });
  const dbForBackup = db.clone();
  const writerForTask = writer.clone();
  const stepsForTask = steps.clone();
  const writtenForTask = written.clone();
  const backupTask = (async () => {
    await dbForBackup.backup(dstPath, {
      pagesPerStep: 2,
      pauseMs: 2,
      progress: (_p: BackupProgress) => {
        stepsForTask.n.add(1);
      },
    });
  })();
  const writerTask = (async () => {
    for (let i: i64 = 1; i <= 30; i++) {
      await writerForTask.run("INSERT INTO log (body) VALUES (?)", [
        "concurrent-" + String(i) + "-" + pad,
      ]);
      writtenForTask.n.add(1);
      await sleep(1);
    }
  })();

  await Promise.all([backupTask, writerTask]);
  await writer.close();
  await db.close();

  check(written.n.load() === 30, "concurrent: all 30 writes should complete");
  check(steps.n.load() >= 3, "concurrent: backup should run in multiple steps");
  assertNoTempFiles(work, "concurrent");

  await verifyIntegrity(dstPath, "concurrent");
  const copy = await Database.open(dstPath, { readonly: true });
  const cnt = await copy.queryOne<{ c: i64 }>("SELECT COUNT(*) AS c FROM log");
  await copy.close();
  check(cnt !== null && cnt.c >= 100 && cnt.c <= 130, "concurrent: invalid row count");
}

async function testAtomicAndErrors(work: string): Promise<void> throws SqliteError | RowError | IoError | Error {
  const srcPath = join(work, "atomic_src.db");
  const db = await Database.open(srcPath, { wal: true });
  const pad = "a".repeat(1024);
  await db.exec("CREATE TABLE items (id INTEGER PRIMARY KEY, body TEXT NOT NULL)");
  let tx = await db.begin();
  for (let i: i64 = 1; i <= 40; i++) {
    await tx.run("INSERT INTO items (id, body) VALUES (?, ?)", [i, pad]);
  }
  await tx.commit();

  // 1. Existing file at destPath is untouched when progress callback throws.
  const protectedPath = join(work, "protected.db");
  writeFileSync(protectedPath, "ORIGINAL-SENTINEL");
  let threwAbort = false;
  try {
    await db.backup(protectedPath, {
      pagesPerStep: 2,
      pauseMs: 0,
      progress: (_p: BackupProgress) => {
        throw new Error("abort-from-progress");
      },
    });
  } catch (e) {
    threwAbort = e.message.includes("abort-from-progress");
  }
  check(threwAbort, "atomic: expected abort-from-progress error");
  const afterAbort = new TextDecoder().decode(readFileSync(protectedPath));
  check(afterAbort === "ORIGINAL-SENTINEL", "atomic: existing file was modified on abort");
  assertNoTempFiles(work, "atomic-abort");

  // 2. Nonexistent destination directory fails cleanly with SqliteError.
  let threwMissingDir = false;
  try {
    await db.backup(join(work, "no_such_dir", "out.db"));
  } catch (e) {
    threwMissingDir = e instanceof SqliteError;
  }
  check(threwMissingDir, "atomic: expected SqliteError for nonexistent directory");

  // 3. Invalid options throw SqliteError.
  let threwBadPages = false;
  try {
    await db.backup(join(work, "bad_pages.db"), { pagesPerStep: 0 });
  } catch (e) {
    threwBadPages = e instanceof SqliteError && e.code === 21;
  }
  check(threwBadPages, "atomic: pagesPerStep <= 0 should throw SqliteError(21)");

  let threwBadPause = false;
  try {
    await db.backup(join(work, "bad_pause.db"), { pauseMs: -1 });
  } catch (e) {
    threwBadPause = e instanceof SqliteError && e.code === 21;
  }
  check(threwBadPause, "atomic: pauseMs < 0 should throw SqliteError(21)");

  let threwEmptyPath = false;
  try {
    await db.backup("");
  } catch (e) {
    threwEmptyPath = e instanceof SqliteError && e.code === 14;
  }
  check(threwEmptyPath, "atomic: empty path should throw SqliteError(14)");

  // 4. Successful backup atomically replaces an existing file.
  await db.backup(protectedPath);
  assertNoTempFiles(work, "atomic-overwrite");
  await db.close();

  await verifyIntegrity(join(work, "protected.db"), "atomic-overwrite");

  // 5. Backup on a closed database throws SqliteError and leaves destination untouched.
  const closedDst = join(work, "closed_dst.db");
  writeFileSync(closedDst, "CLOSED-SENTINEL");
  let threwClosed = false;
  try {
    await db.backup(closedDst);
  } catch (e) {
    threwClosed = e instanceof SqliteError && e.code === 21;
  }
  check(threwClosed, "closed: expected SqliteError(21) on closed database");
  const afterClosed = new TextDecoder().decode(readFileSync(closedDst));
  check(afterClosed === "CLOSED-SENTINEL", "closed: existing file was modified");
  assertNoTempFiles(work, "closed");
}

async function main(): Promise<void> throws SqliteError | RowError | IoError | Error {
  const work = process.argv.length > 2 ? process.argv[2] : "";
  check(work.length > 0, "expected work dir arg");
  mkdirSync(work, { recursive: true });
  await testBasicAndMemory(work);
  await testProgress(work);
  await testConcurrentWriter(work);
  await testAtomicAndErrors(work);
  console.log("ALL_BACKUP_TESTS_OK");
}
`,
    );

    const irRun = fishc(dir, ["build", "main.fsh", "--emit-llvm"]);
    assert(
      irRun.code === 0,
      `emitting LLVM IR failed (${irRun.code}):\n${irRun.err}`,
    );
    const llFile = join(dir, "main.ll");
    const rtFile = join(dir, "runtime.c");
    const sqliteC = join(root(), "src", "runtime", "sqlite.c");
    const bin = join(dir, "prog");
    write(llFile, irRun.out);
    write(rtFile, assembleRuntime());

    let clangArgs: string[] = [
      "-DFSH_LOCK_ORDER",
      llFile,
      rtFile,
      sqliteC,
      "-lsqlite3",
      "-lm",
      "-lpthread",
      "-o",
      bin,
    ];
    if (process.platform === "linux") clangArgs.push("-ldl");
    const link = spawnSync("clang", clangArgs);
    assert(
      (link.status ?? -1) === 0,
      `linking native test binary failed:\n${text(link.stderr)}`,
    );

    const run = spawnSync("env", ["FISH_LEAKS=1", bin, workDir]);
    assert(
      (run.status ?? -1) === 0,
      `native backup test failed (${run.status ?? -1}):\nstdout:\n${text(run.stdout)}\nstderr:\n${text(run.stderr)}`,
    );
    same(
      text(run.stdout).trim(),
      "ALL_BACKUP_TESTS_OK",
      "native backup test output",
    );
    assert(
      !text(run.stderr).includes("leaked"),
      `memory leak detected under FISH_LEAKS=1:\n${text(run.stderr)}`,
    );

    removed(dir);
  },
  { timeout: 120_000 },
);
