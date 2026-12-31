// Transactional job enqueueing on SqliteQueue (std:sqlite) and PostgresQueue (std:postgres):
// passing an open Transaction via { tx } runs the INSERT on that transaction so jobs commit
// atomically with surrounding data, remain invisible to workers until commit, disappear on rollback
// or scope exit, and respect savepoint rollbacks. Calls without a transaction remain unchanged.
import {
  Database,
  RowError as SqliteRowError,
  SqliteError,
  SqliteQueue,
  Transaction as SqliteTransaction,
  type SqlValue as SqliteValue,
} from "std:sqlite";
import {
  Pool,
  PostgresError,
  PostgresQueue,
  RowError,
  Transaction as PostgresTransaction,
  type SqlValue as PgValue,
} from "std:postgres";
import { join } from "std:path";
import {
  __jobSettings,
  type EnqueueOptions,
} from "../../src/std/modules/jobs.fsh";
import { STD_MODULES } from "../../src/std.fsh";
import { removed, same, scratch } from "./support.fsh";

const SQLITE_ENQUEUE =
  "INSERT INTO fish_jobs (queue, payload, max_attempts, run_at) VALUES (?, ?, ?, ?)";

const PG_ENQUEUE =
  "INSERT INTO fish_jobs (queue, payload, max_attempts, run_at) VALUES ($1, $2, $3, now() + make_interval(secs => $4::bigint / 1000.0)) RETURNING id";

type SqliteEnqueueOptions =
  | EnqueueOptions
  | { delay?: i64; maxAttempts?: i64; tx: Ref<SqliteTransaction> };

type PostgresEnqueueOptions =
  | EnqueueOptions
  | { delay?: i64; maxAttempts?: i64; tx: Mut<PostgresTransaction> };

function sqliteJobRow(
  queue: string,
  payload: string,
  options: EnqueueOptions,
): SqliteValue[] throws TypeError {
  const o = __jobSettings(options);
  return [queue, payload, o.maxAttempts, Date.now() + o.delay];
}

// Mirrors SqliteQueue.enqueue with SqliteEnqueueOptions over stage-0 std:sqlite so unit tests
// exercise real SQLite transactions before stage-1 embeds the updated std:sqlite.
class TxSqliteQueue {
  private db: Database;
  inner: SqliteQueue;

  private constructor(db: Database, inner: SqliteQueue) {
    this.db = db;
    this.inner = inner;
  }

  static async open(
    db: Database,
  ): Promise<TxSqliteQueue> throws SqliteError | TypeError {
    const inner = await SqliteQueue.open(db.clone());
    return new TxSqliteQueue(db, inner);
  }

  async enqueue(
    this: Ref<this>,
    queue: string,
    payload: string,
    options: SqliteEnqueueOptions = {},
  ): Promise<i64> throws SqliteError | TypeError {
    if ("tx" in options) {
      const base: EnqueueOptions = {
        delay: options.delay,
        maxAttempts: options.maxAttempts,
      };
      const out = await options.tx.run(
        SQLITE_ENQUEUE,
        sqliteJobRow(queue, payload, base),
      );
      return out.lastInsertRowid;
    }
    const out = await this.db.run(
      SQLITE_ENQUEUE,
      sqliteJobRow(queue, payload, options),
    );
    return out.lastInsertRowid;
  }

  async enqueueIn(
    this: Ref<this>,
    tx: Ref<SqliteTransaction>,
    queue: string,
    payload: string,
    options: EnqueueOptions = {},
  ): Promise<i64> throws SqliteError | TypeError {
    const out = await tx.run(
      SQLITE_ENQUEUE,
      sqliteJobRow(queue, payload, options),
    );
    return out.lastInsertRowid;
  }
}

// Mirrors PostgresQueue.enqueue and enqueueIn with PostgresEnqueueOptions over stage-0 std:postgres.
class TxPostgresQueue {
  private pool: Pool;
  inner: PostgresQueue;

  private constructor(pool: Pool, inner: PostgresQueue) {
    this.pool = pool;
    this.inner = inner;
  }

  static async open(pool: Pool): Promise<TxPostgresQueue> throws
    PostgresError | IoError | AbortError | TypeError {
    const inner = await PostgresQueue.open(pool.clone());
    return new TxPostgresQueue(pool, inner);
  }

  async enqueue(
    this: Ref<this>,
    queue: string,
    payload: string,
    options: PostgresEnqueueOptions = {},
  ): Promise<i64> throws
    PostgresError | RowError | IoError | AbortError | TypeError {
    if ("tx" in options) {
      const base: EnqueueOptions = {
        delay: options.delay,
        maxAttempts: options.maxAttempts,
      };
      const o = __jobSettings(base);
      const params: PgValue[] = [queue, payload, o.maxAttempts, o.delay];
      const row = await options.tx.queryOne<{ id: i64 }>(PG_ENQUEUE, params);
      return row!.id;
    }
    const o = __jobSettings(options);
    const params: PgValue[] = [queue, payload, o.maxAttempts, o.delay];
    const row = await this.pool.queryOne<{ id: i64 }>(PG_ENQUEUE, params);
    return row!.id;
  }

  async enqueueIn(
    this: Ref<this>,
    tx: Mut<PostgresTransaction>,
    queue: string,
    payload: string,
    options: EnqueueOptions = {},
  ): Promise<i64> throws
    PostgresError | RowError | IoError | AbortError | TypeError {
    const o = __jobSettings(options);
    const params: PgValue[] = [queue, payload, o.maxAttempts, o.delay];
    const row = await tx.queryOne<{ id: i64 }>(PG_ENQUEUE, params);
    return row!.id;
  }
}

// --- Std module source verification ---

test("STD_MODULES sqlite and postgres expose transactional enqueue options and methods", () => {
  const sqliteSrc = STD_MODULES["sqlite"] ?? "";
  assert(
    sqliteSrc.includes("export type SqliteEnqueueOptions"),
    "sqlite exports SqliteEnqueueOptions",
  );
  assert(
    sqliteSrc.includes("options: SqliteEnqueueOptions = {}"),
    "SqliteQueue.enqueue takes SqliteEnqueueOptions",
  );
  assert(
    sqliteSrc.includes('if ("tx" in options)'),
    "SqliteQueue.enqueue dispatches on tx",
  );
  assert(
    sqliteSrc.includes("async enqueueIn("),
    "SqliteQueue keeps enqueueIn",
  );

  const pgSrc = STD_MODULES["postgres"] ?? "";
  assert(
    pgSrc.includes("export type PostgresEnqueueOptions"),
    "postgres exports PostgresEnqueueOptions",
  );
  assert(
    pgSrc.includes("options: PostgresEnqueueOptions = {}"),
    "PostgresQueue.enqueue takes PostgresEnqueueOptions",
  );
  assert(
    pgSrc.includes('if ("tx" in options)'),
    "PostgresQueue.enqueue dispatches on tx",
  );
  assert(
    pgSrc.includes("async enqueueIn("),
    "PostgresQueue provides enqueueIn",
  );
});

// --- SQLite tests (real SQLite, in-memory and multi-connection file-backed) ---

async function runSqliteCommitVisibility(): Promise<void> throws
  SqliteError | SqliteRowError | TypeError {
  const tmp = scratch("fish-jobs-tx-");
  const dbPath = join(tmp, "jobs.sqlite");
  try {
    const db1 = await Database.open(dbPath.clone());
    await db1.exec(
      "CREATE TABLE orders (id INTEGER PRIMARY KEY, label TEXT NOT NULL)",
    );
    const q1 = await TxSqliteQueue.open(db1.clone());

    const db2 = await Database.open(dbPath.clone());
    const q2 = await SqliteQueue.open(db2.clone());

    let tx = await db1.begin();
    await tx.run("INSERT INTO orders (id, label) VALUES (?, ?)", [
      1,
      "order-1",
    ]);
    const jobId = await q1.enqueue("mail", "send-order-1", { tx });
    assert(jobId > 0, "jobId should be positive");

    // Before commit: a second connection sees neither the order row nor the job.
    const ordersBefore = await db2.query<{ id: i64 }>("SELECT id FROM orders");
    same(String(ordersBefore.length), "0", "orders invisible before commit");
    const jobsBefore = await db2.query<{ id: i64 }>(
      "SELECT id FROM fish_jobs WHERE queue = ?",
      ["mail"],
    );
    same(String(jobsBefore.length), "0", "jobs invisible before commit");

    await tx.commit();

    // After commit: the second connection sees both the order row and the job, and can claim it.
    const ordersAfter = await db2.query<{ id: i64; label: string }>(
      "SELECT id, label FROM orders",
    );
    same(String(ordersAfter.length), "1", "order visible after commit");
    same(ordersAfter[0].label, "order-1", "order label matches");

    const claimed = await q2.claim("mail");
    assert(claimed !== null, "worker claims committed job");
    if (claimed !== null) {
      same(String(claimed.id), String(jobId), "claimed job id");
      same(claimed.queue, "mail", "claimed queue");
      same(claimed.payload, "send-order-1", "claimed payload");
      same(String(claimed.attempts), "1", "claimed attempts");
      same(String(claimed.maxAttempts), "5", "claimed maxAttempts");
    }
    assert((await q2.claim("mail")) === null, "no extra jobs left");
  } finally {
    removed(tmp);
  }
}

test("sqlite: enqueue with tx commits atomically and is invisible to other connections before commit", async () => {
  try {
    await runSqliteCommitVisibility();
  } catch (e) {
    assert(false, e.message);
  }
});

async function runSqliteRollback(): Promise<void> throws
  SqliteError | SqliteRowError | TypeError {
  const db = await Database.open(":memory:");
  await db.exec("CREATE TABLE orders (id INTEGER PRIMARY KEY)");
  const queue = await TxSqliteQueue.open(db.clone());

  // Explicit rollback
  let tx = await db.begin();
  await tx.run("INSERT INTO orders (id) VALUES (10)");
  await queue.enqueue("mail", "never-sent-explicit", { tx });
  await tx.rollback();

  const rows1 = await db.query<{ id: i64 }>("SELECT id FROM orders");
  same(String(rows1.length), "0", "order rolled back");
  assert((await queue.inner.claim("mail")) === null, "job rolled back");

  // Automatic rollback via await using without commit
  {
    await using scoped = await db.begin();
    await scoped.run("INSERT INTO orders (id) VALUES (11)");
    await queue.enqueue("mail", "never-sent-scoped", { tx: scoped });
  }

  const rows2 = await db.query<{ id: i64 }>("SELECT id FROM orders");
  same(String(rows2.length), "0", "scoped order rolled back");
  assert((await queue.inner.claim("mail")) === null, "scoped job rolled back");
}

test("sqlite: enqueue with tx rolls back on explicit rollback and on await using scope exit", async () => {
  try {
    await runSqliteRollback();
  } catch (e) {
    assert(false, e.message);
  }
});

async function runSqliteSavepoint(): Promise<void> throws
  SqliteError | SqliteRowError | TypeError {
  const db = await Database.open(":memory:");
  await db.exec("CREATE TABLE orders (id INTEGER PRIMARY KEY)");
  const queue = await TxSqliteQueue.open(db.clone());

  let tx = await db.begin();
  await tx.run("INSERT INTO orders (id) VALUES (1)");
  const keptId = await queue.enqueue("mail", "before-savepoint", {
    maxAttempts: 3,
    tx,
  });

  await tx.savepoint("sp_inner");
  await tx.run("INSERT INTO orders (id) VALUES (2)");
  await queue.enqueue("mail", "after-savepoint", { tx });
  await tx.rollbackTo("sp_inner");
  await tx.release("sp_inner");

  await tx.run("INSERT INTO orders (id) VALUES (3)");
  const afterId = await queue.enqueue("mail", "after-release", { tx });
  await tx.commit();

  const orders = await db.query<{ id: i64 }>(
    "SELECT id FROM orders ORDER BY id",
  );
  same(String(orders.length), "2", "only orders 1 and 3 committed");
  same(String(orders[0].id), "1", "first order id");
  same(String(orders[1].id), "3", "second order id");

  const first = await queue.inner.claim("mail");
  assert(first !== null, "pre-savepoint job claimed");
  if (first !== null) {
    same(String(first.id), String(keptId), "pre-savepoint job id");
    same(first.payload, "before-savepoint", "pre-savepoint payload");
    same(String(first.maxAttempts), "3", "pre-savepoint maxAttempts");
  }

  const second = await queue.inner.claim("mail");
  assert(second !== null, "post-release job claimed");
  if (second !== null) {
    same(String(second.id), String(afterId), "post-release job id");
    same(second.payload, "after-release", "post-release payload");
  }

  assert(
    (await queue.inner.claim("mail")) === null,
    "rolled-back savepoint job is absent",
  );
}

test("sqlite: enqueue with tx respects savepoint rollbackTo while keeping earlier jobs", async () => {
  try {
    await runSqliteSavepoint();
  } catch (e) {
    assert(false, e.message);
  }
});

async function runSqliteOptionsAndCompatibility(): Promise<void> throws
  SqliteError | SqliteRowError | TypeError {
  const db = await Database.open(":memory:");
  const queue = await TxSqliteQueue.open(db.clone());

  // Non-tx calls unchanged: no options, inline options, saved EnqueueOptions
  const id1 = await queue.enqueue("q", "plain");
  const id2 = await queue.enqueue("q", "inline", { delay: 0, maxAttempts: 2 });
  const saved: EnqueueOptions = { maxAttempts: 4 };
  const id3 = await queue.enqueue("q", "saved", saved);
  assert(id1 > 0 && id2 > id1 && id3 > id2, "ids increase monotonically");

  const j1 = await queue.inner.claim("q");
  const j2 = await queue.inner.claim("q");
  const j3 = await queue.inner.claim("q");
  same(j1?.payload ?? "", "plain", "plain payload");
  same(String(j1?.maxAttempts ?? 0), "5", "default maxAttempts");
  same(j2?.payload ?? "", "inline", "inline payload");
  same(String(j2?.maxAttempts ?? 0), "2", "inline maxAttempts");
  same(j3?.payload ?? "", "saved", "saved payload");
  same(String(j3?.maxAttempts ?? 0), "4", "saved maxAttempts");

  // Delayed job inside tx is not due immediately after commit; invalid options reject before SQL
  let tx = await db.begin();
  let badDelay = false;
  try {
    await queue.enqueue("q", "bad", { delay: -1, tx });
  } catch (e) {
    if (e instanceof TypeError) badDelay = true;
  }
  assert(badDelay, "negative delay throws TypeError");

  let badAttempts = false;
  try {
    await queue.enqueue("q", "bad", { maxAttempts: 0, tx });
  } catch (e) {
    if (e instanceof TypeError) badAttempts = true;
  }
  assert(badAttempts, "zero maxAttempts throws TypeError");

  await queue.enqueue("delayed", "later", { delay: 60_000, tx });
  await queue.enqueueIn(tx, "legacy", "via-enqueue-in", { maxAttempts: 2 });
  await tx.commit();

  assert((await queue.inner.claim("delayed")) === null, "delayed job waits");
  const legacy = await queue.inner.claim("legacy");
  same(legacy?.payload ?? "", "via-enqueue-in", "enqueueIn payload");
  same(String(legacy?.maxAttempts ?? 0), "2", "enqueueIn maxAttempts");

  // Ended tx fails with SqliteError
  let endedFailed = false;
  try {
    await queue.enqueue("q", "after-commit", { tx });
  } catch (e) {
    if (e instanceof SqliteError) endedFailed = true;
  }
  assert(endedFailed, "ended tx throws SqliteError");
}

test("sqlite: options forwarding, validation, ended tx error, and unchanged non-tx calls", async () => {
  try {
    await runSqliteOptionsAndCompatibility();
  } catch (e) {
    assert(false, e.message);
  }
});

// --- Postgres wire-protocol stand-in server for PostgresQueue transactional tests ---

function pgMsg(kind: u8, body: u8[]): u8[] {
  const n = (body.length as i64) + 4;
  let out: u8[] = [
    kind,
    ((n >> 24) & 255) as u8,
    ((n >> 16) & 255) as u8,
    ((n >> 8) & 255) as u8,
    (n & 255) as u8,
  ];
  for (const b of body) out.push(b);
  return out;
}

function pgCstr(s: string): u8[] {
  let out = new TextEncoder().encode(s);
  out.push(0);
  return out;
}

function pgLen(b: Ref<u8[]>, at: usize): usize {
  return (
    ((b[at] as i64) << 24) |
    ((b[at + 1] as i64) << 16) |
    ((b[at + 2] as i64) << 8) |
    (b[at + 3] as i64)
  ) as usize;
}

function pgU16(b: Ref<u8[]>, at: usize): i64 {
  return ((b[at] as i64) << 8) | (b[at + 1] as i64);
}

function pgI32(b: Ref<u8[]>, at: usize): i64 {
  const u =
    ((b[at] as i64) << 24) |
    ((b[at + 1] as i64) << 16) |
    ((b[at + 2] as i64) << 8) |
    (b[at + 3] as i64);
  return u >= 2147483648 ? u - 4294967296 : u;
}

function pushU16(out: Mut<u8[]>, v: i64): void {
  out.push(((v >> 8) & 255) as u8);
  out.push((v & 255) as u8);
}

function pushI32(out: Mut<u8[]>, v: i64): void {
  out.push(((v >> 24) & 255) as u8);
  out.push(((v >> 16) & 255) as u8);
  out.push(((v >> 8) & 255) as u8);
  out.push((v & 255) as u8);
}

function pgRowDesc(cols: Ref<{ name: string; oid: i64 }[]>): u8[] {
  let body: u8[] = [];
  pushU16(body, cols.length as i64);
  for (const c of cols) {
    for (const b of pgCstr(c.name.clone())) body.push(b);
    pushI32(body, 0);
    pushU16(body, 0);
    pushI32(body, c.oid);
    pushU16(body, c.oid === 20 ? 8 : 65535);
    pushI32(body, -1);
    pushU16(body, 0);
  }
  return pgMsg(84, body);
}

function pgDataRow(values: Ref<string[]>): u8[] {
  let body: u8[] = [];
  pushU16(body, values.length as i64);
  for (const v of values) {
    const bytes = new TextEncoder().encode(v.clone());
    pushI32(body, bytes.length as i64);
    for (const b of bytes) body.push(b);
  }
  return pgMsg(68, body);
}

function pgParseSql(body: Ref<u8[]>): string {
  return new TextDecoder().decode(body).split("\0")[1].clone();
}

function pgBindParams(body: Ref<u8[]>): string[] {
  let i: usize = 0;
  while (i < body.length && body[i] !== 0) i++;
  i++;
  while (i < body.length && body[i] !== 0) i++;
  i++;
  const fmtCount = pgU16(body, i);
  i += 2 + (fmtCount as usize) * 2;
  const paramCount = pgU16(body, i);
  i += 2;
  let out: string[] = [];
  for (let p: i64 = 0; p < paramCount; p++) {
    const len = pgI32(body, i);
    i += 4;
    if (len < 0) {
      out.push("");
    } else {
      const slice = body.slice(i as i64, (i + (len as usize)) as i64);
      out.push(new TextDecoder().decode(slice));
      i += len as usize;
    }
  }
  return out;
}

type FakeJob = {
  id: i64;
  queue: string;
  payload: string;
  maxAttempts: i64;
  delay: i64;
  attempts: i64;
  claimed: boolean;
};

type FakePgState = {
  nextId: i64;
  committed: FakeJob[];
  events: string[];
};

async function servePgConn(
  conn: TcpStream,
  connId: i64,
  state: shared<FakePgState>,
): Promise<void> {
  try {
    let got: u8[] = [];
    let started = false;
    let status: u8 = 73;
    let pending: FakeJob[] = [];
    let savepoints: { name: string; count: usize }[] = [];
    let curSql = "";
    let curParams: string[] = [];

    while (true) {
      const more = await conn.read(65536);
      if (more.length === 0) return;
      for (const b of more) got.push(b);
      let at: usize = 0;
      let reply: u8[] = [];
      while (true) {
        if (!started) {
          if (got.length < 4 || got.length < pgLen(got, 0)) break;
          at = pgLen(got, 0);
          started = true;
          for (const b of pgMsg(82, [0, 0, 0, 0])) reply.push(b);
          for (const b of pgMsg(90, [status])) reply.push(b);
          continue;
        }
        if (got.length < at + 5 || got.length < at + 1 + pgLen(got, at + 1))
          break;
        const kind = got[at];
        const body = got.slice(
          (at + 5) as i64,
          (at + 1 + pgLen(got, at + 1)) as i64,
        );
        if (kind === 88) {
          return;
        } else if (kind === 81) {
          const sql = new TextDecoder().decode(
            body.slice(0, (body.length as i64) - 1),
          );
          let tag = "OK";
          if (sql === "BEGIN") {
            status = 84;
            pending = [];
            savepoints = [];
            tag = "BEGIN";
            state.update((s) => {
              s.events.push(`c${connId}:BEGIN`);
            });
          } else if (sql === "COMMIT") {
            status = 73;
            let toCommit: FakeJob[] = [];
            for (const j of pending) toCommit.push(j.clone());
            pending = [];
            savepoints = [];
            tag = "COMMIT";
            state.update((s) => {
              for (const j of toCommit) s.committed.push(j.clone());
              s.events.push(`c${connId}:COMMIT`);
            });
          } else if (sql === "ROLLBACK") {
            status = 73;
            pending = [];
            savepoints = [];
            tag = "ROLLBACK";
            state.update((s) => {
              s.events.push(`c${connId}:ROLLBACK`);
            });
          } else if (sql.startsWith("SAVEPOINT ")) {
            const name = sql.slice(10);
            savepoints.push({ name: name.clone(), count: pending.length });
            tag = "SAVEPOINT";
            state.update((s) => {
              s.events.push(`c${connId}:SAVEPOINT:${name}`);
            });
          } else if (sql.startsWith("ROLLBACK TO SAVEPOINT ")) {
            const name = sql.slice(22);
            let cut: usize = pending.length;
            for (let k = (savepoints.length as i64) - 1; k >= 0; k--) {
              if (savepoints[k as usize].name === name) {
                cut = savepoints[k as usize].count;
                break;
              }
            }
            pending.splice(cut as i64, (pending.length - cut) as i64);
            tag = "ROLLBACK";
            state.update((s) => {
              s.events.push(`c${connId}:ROLLBACK_TO:${name}`);
            });
          } else if (sql.startsWith("RELEASE SAVEPOINT ")) {
            const name = sql.slice(18);
            tag = "RELEASE";
            state.update((s) => {
              s.events.push(`c${connId}:RELEASE:${name}`);
            });
          } else if (sql.includes("CREATE TABLE IF NOT EXISTS fish_jobs")) {
            tag = "CREATE INDEX";
          }
          for (const b of pgMsg(67, pgCstr(tag))) reply.push(b);
          for (const b of pgMsg(90, [status])) reply.push(b);
        } else if (kind === 80) {
          curSql = pgParseSql(body);
          curParams = [];
        } else if (kind === 66) {
          curParams = pgBindParams(body);
        } else if (kind === 83) {
          if (curSql.startsWith("INSERT INTO fish_jobs")) {
            const qName = curParams[0].clone();
            const payload = curParams[1].clone();
            const maxAttempts = parseInt(curParams[2]) ?? 5;
            const delay = parseInt(curParams[3]) ?? 0;
            const inTx = status === 84;
            const id = state.update((s) => {
              s.nextId += 1;
              const next = s.nextId;
              s.events.push(
                `c${connId}:INSERT(${inTx ? "tx" : "pool"}):${qName}:${payload}:${maxAttempts}:${delay}`,
              );
              if (!inTx) {
                s.committed.push({
                  id: next,
                  queue: qName.clone(),
                  payload: payload.clone(),
                  maxAttempts,
                  delay,
                  attempts: 0,
                  claimed: false,
                });
              }
              return next;
            });
            if (inTx) {
              pending.push({
                id,
                queue: qName,
                payload,
                maxAttempts,
                delay,
                attempts: 0,
                claimed: false,
              });
            }
            for (const b of pgRowDesc([{ name: "id", oid: 20 }])) reply.push(b);
            for (const b of pgDataRow([String(id)])) reply.push(b);
            for (const b of pgMsg(67, pgCstr("INSERT 0 1"))) reply.push(b);
          } else if (curSql.includes("FOR UPDATE SKIP LOCKED")) {
            const qName = curParams[0].clone();
            const claimed: FakeJob | null = state.update((s): FakeJob | null => {
              s.events.push(`c${connId}:CLAIM:${qName}`);
              for (let j = 0; j < s.committed.length; j++) {
                if (
                  s.committed[j].queue === qName &&
                  !s.committed[j].claimed &&
                  s.committed[j].delay === 0
                ) {
                  s.committed[j].claimed = true;
                  s.committed[j].attempts += 1;
                  return s.committed[j].clone();
                }
              }
              return null;
            });
            for (const b of pgRowDesc([
              { name: "id", oid: 20 },
              { name: "queue", oid: 25 },
              { name: "payload", oid: 25 },
              { name: "attempts", oid: 20 },
              { name: "maxAttempts", oid: 20 },
            ])) {
              reply.push(b);
            }
            if (claimed !== null) {
              for (const b of pgDataRow([
                String(claimed.id),
                claimed.queue,
                claimed.payload,
                String(claimed.attempts),
                String(claimed.maxAttempts),
              ])) {
                reply.push(b);
              }
              for (const b of pgMsg(67, pgCstr("UPDATE 1"))) reply.push(b);
            } else {
              for (const b of pgMsg(67, pgCstr("UPDATE 0"))) reply.push(b);
            }
          } else {
            for (const b of pgMsg(67, pgCstr("UPDATE 0"))) reply.push(b);
          }
          for (const b of pgMsg(90, [status])) reply.push(b);
        }
        at = at + 1 + pgLen(got, at + 1);
      }
      got.splice(0, at as i64);
      if (reply.length > 0) await conn.write(reply);
    }
  } catch (_e) {}
}

async function acceptPgLoop(
  listener: TcpListener,
  state: shared<FakePgState>,
  signal: AbortSignal,
): Promise<void> {
  let id: i64 = 0;
  let conns: JoinHandle<void>[] = [];
  while (true) {
    try {
      const conn = await listener.accept(signal.clone());
      id += 1;
      conns.push(spawn(servePgConn(conn, id, state.clone())));
    } catch (_e) {
      break;
    }
  }
  while (conns.length > 0) {
    const h = conns.pop();
    if (h !== null) await h;
  }
}

async function runPostgresTxSuite(): Promise<void> throws
  PostgresError | RowError | IoError | AbortError | TypeError {
  const listener = await TcpListener.bind("127.0.0.1", 0);
  const port = listener.port;
  const state = shared<FakePgState>({ nextId: 0, committed: [], events: [] });
  const stop = new AbortController();
  const server = spawn(acceptPgLoop(listener, state.clone(), stop.signal));

  const url =
    "postgres://fish@127.0.0.1:" + String(port) + "/fish?max=2";
  {
    await using pool = await Pool.connect(url);
    const queue = await TxPostgresQueue.open(pool.clone());

    // 1. Non-tx calls unchanged: run on pool outside any transaction.
    const plainId = await queue.enqueue("mail", "outside");
    const optsId = await queue.enqueue("mail", "outside-opts", {
      delay: 0,
      maxAttempts: 2,
    });
    same(String(plainId), "1", "plainId");
    same(String(optsId), "2", "optsId");
    same(
      (await queue.inner.claim("mail"))?.payload ?? "",
      "outside",
      "outside job",
    );
    const j2 = await queue.inner.claim("mail");
    same(j2?.payload ?? "", "outside-opts", "outside-opts payload");
    same(String(j2?.maxAttempts ?? 0), "2", "outside-opts maxAttempts");

    // 2. Commit visibility: job enqueued on tx is invisible to another connection's claim before commit.
    {
      let tx = await pool.begin();
      const txJobId = await queue.enqueue("mail", "in-tx-commit", {
        maxAttempts: 4,
        tx: tx,
      });
      same(String(txJobId), "3", "txJobId");

      // Worker claiming via the pool uses a second connection and sees nothing before commit.
      assert(
        (await queue.inner.claim("mail")) === null,
        "uncommitted pg job invisible to worker",
      );

      await tx.commit();

      // After commit, worker claims the job.
      const got = await queue.inner.claim("mail");
      assert(got !== null, "committed pg job claimed");
      if (got !== null) {
        same(String(got.id), String(txJobId), "claimed pg job id");
        same(got.payload, "in-tx-commit", "claimed pg job payload");
        same(String(got.maxAttempts), "4", "claimed pg job maxAttempts");
      }

      // Ended tx throws IoError.
      let endedThrew = false;
      try {
        await queue.enqueue("mail", "after-commit", { tx: tx });
      } catch (e) {
        if (e instanceof IoError) endedThrew = true;
      }
      assert(endedThrew, "ended pg tx throws IoError");
    }

    // 3. Explicit rollback and await using rollback both discard the job.
    {
      let tx = await pool.begin();
      await queue.enqueue("mail", "rolled-back", { tx: tx });
      await tx.rollback();
      assert(
        (await queue.inner.claim("mail")) === null,
        "rolled back pg job absent",
      );
    }
    {
      await using tx = await pool.begin();
      await queue.enqueue("mail", "dropped-uncommitted", { tx: tx });
    }
    assert(
      (await queue.inner.claim("mail")) === null,
      "dropped uncommitted pg job absent",
    );

    // 4. Savepoint partial rollback keeps pre-savepoint job and undoes post-savepoint job.
    {
      let tx = await pool.begin();
      const keptId = await queue.enqueue("mail", "pg-before-sp", { tx: tx });
      await tx.savepoint("sp1");
      await queue.enqueue("mail", "pg-after-sp", { tx: tx });
      await tx.rollbackTo("sp1");
      await tx.release("sp1");
      const viaIn = await queue.enqueueIn(tx, "mail", "pg-enqueue-in", {
        maxAttempts: 3,
      });

      // Invalid options reject with TypeError without sending SQL on tx.
      let badOpt = false;
      try {
        await queue.enqueue("mail", "bad", { delay: -5, tx: tx });
      } catch (e) {
        if (e instanceof TypeError) badOpt = true;
      }
      assert(badOpt, "invalid pg options throw TypeError");

      await tx.commit();

      const first = await queue.inner.claim("mail");
      same(String(first?.id ?? 0), String(keptId), "pg pre-savepoint id");
      same(first?.payload ?? "", "pg-before-sp", "pg pre-savepoint payload");

      const second = await queue.inner.claim("mail");
      same(String(second?.id ?? 0), String(viaIn), "pg enqueueIn id");
      same(second?.payload ?? "", "pg-enqueue-in", "pg enqueueIn payload");
      same(String(second?.maxAttempts ?? 0), "3", "pg enqueueIn maxAttempts");

      assert(
        (await queue.inner.claim("mail")) === null,
        "pg rolled-back savepoint job absent",
      );
    }
  }
  stop.abort();
  await server;

  // Verify protocol trace: tx inserts ran inside tx, pool inserts ran outside tx.
  const events = state.update((s) => {
    let copy: string[] = [];
    for (const e of s.events) copy.push(e.clone());
    return copy;
  });
  assert(
    events.some((e) => e.includes("INSERT(pool):mail:outside:")),
    "outside insert ran on pool",
  );
  assert(
    events.some((e) => e.includes("INSERT(tx):mail:in-tx-commit:4:0")),
    "tx commit insert ran in tx",
  );
  assert(
    events.some((e) => e.includes("INSERT(tx):mail:pg-before-sp:")),
    "pre-savepoint insert ran in tx",
  );
  assert(
    events.some((e) => e.includes("INSERT(tx):mail:pg-after-sp:")),
    "post-savepoint insert ran in tx",
  );
  assert(
    events.some((e) => e.includes("INSERT(tx):mail:pg-enqueue-in:3:0")),
    "enqueueIn insert ran in tx",
  );
}

test("postgres: enqueue with tx runs on tx connection, invisible before commit, supports rollback and savepoints", async () => {
  try {
    await runPostgresTxSuite();
  } catch (e) {
    assert(false, e.message);
  }
});
