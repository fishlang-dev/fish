// std:session open SessionStore interface and DbSessionStore over std:db (SQLite and Postgres).
import {
  DatabaseError,
  query,
  type Database,
  type DbValue,
  type Dialect,
} from "std:db";
import { Pool } from "std:postgres";
import { createClient } from "std:redis";
import { Database as Sqlite } from "std:sqlite";
import {
  DbSessionStore,
  MemoryStore,
  RedisStore,
  commitSessionResponse,
  dbSessionStore,
  loadSessionRequest,
  resolveSessionConfig,
  sessionMigration,
  sessionSchemaSql,
  type SessionConfig,
  type SessionOptions,
  type SessionSnapshot,
  type SessionStore,
} from "../../src/std/modules/session-store.fsh";
import { same } from "./support.fsh";

// Exercises resolveSessionConfig + loadSessionRequest + commitSessionResponse with a mutable
// per-request session bag, mirroring std:session's session() middleware without touching the
// std-internal Session.__open hook.
class TestSessionBag {
  id: string;
  spareId: string;
  values: Map<string, string>;
  changed: boolean = false;
  destroyed: boolean = false;

  constructor(id: string, values: Map<string, string>, spareId: string) {
    this.id = id;
    this.values = values;
    this.spareId = spareId;
  }

  get(this: Ref<this>, key: string): string | null {
    return this.values.get(key) ?? null;
  }

  set(this: Mut<this>, key: string, value: string): void {
    this.values.set(key, value);
    this.changed = true;
  }

  regenerate(this: Mut<this>): void {
    this.id = this.spareId.clone();
    this.changed = true;
  }

  destroy(this: Mut<this>): void {
    this.destroyed = true;
  }

  snapshot(this: Ref<this>): SessionSnapshot {
    return {
      id: this.id.clone(),
      values: this.values.clone(),
      changed: this.changed,
      destroyed: this.destroyed,
    };
  }
}

async function runWithSession(
  options: Ref<shared<SessionConfig>>,
  path: string,
  cookie: string,
  handler: (bag: Mut<TestSessionBag>) => Response,
): Promise<{ status: i64; body: string; cookie: string; setCookieCount: i64 }> {
  let headers = new Headers();
  if (cookie !== "") headers.set("cookie", cookie);
  const req = new Request("http://h" + path, { headers: headers });
  const loaded = await loadSessionRequest(options, req);
  if (loaded instanceof Error) {
    return {
      status: 500,
      body: "Internal Server Error",
      cookie,
      setCookieCount: 0,
    };
  }
  let bag = new TestSessionBag(
    loaded.initialId,
    loaded.values,
    loaded.spareId,
  );
  const res = handler(bag);
  const committed = await commitSessionResponse(
    options,
    loaded.signed,
    loaded.id,
    bag.snapshot(),
    res,
  );
  if (committed instanceof Error) {
    return {
      status: 500,
      body: "Internal Server Error",
      cookie,
      setCookieCount: 0,
    };
  }
  const lines = committed.cookies.toSetCookieHeaders();
  const nextCookie = lines.length > 0 ? lines[0]!.split(";")[0]! : cookie;
  return {
    status: committed.status,
    body: await committed.text(),
    cookie: nextCookie,
    setCookieCount: lines.length as i64,
  };
}

// Custom user-implemented SessionStore to verify open interface support.
type CustomState = {
  rows: Map<string, Map<string, string>>;
  gets: i64;
  sets: i64;
  deletes: i64;
  touches: i64;
  failNext: boolean;
};

class CustomMapSessionStore {
  #state: shared<{ inner: Lock<CustomState> }>;

  constructor() {
    this.#state = shared({
      inner: new Lock<CustomState>({
        rows: new Map<string, Map<string, string>>(),
        gets: 0,
        sets: 0,
        deletes: 0,
        touches: 0,
        failNext: false,
      }),
    });
  }

  clone(this: Ref<this>): CustomMapSessionStore {
    let copy = new CustomMapSessionStore();
    copy.#state = this.#state.clone();
    return copy;
  }

  setFailNext(this: Ref<this>, fail: boolean): void {
    this.#state.inner.update((s) => {
      s.failNext = fail;
    });
  }

  stats(this: Ref<this>): {
    gets: i64;
    sets: i64;
    deletes: i64;
    touches: i64;
    size: i64;
  } {
    return this.#state.inner.update((s) => ({
      gets: s.gets,
      sets: s.sets,
      deletes: s.deletes,
      touches: s.touches,
      size: s.rows.size as i64,
    }));
  }

  async get(
    this: Ref<this>,
    id: string,
  ): Promise<Map<string, string> | null | Error> {
    return this.#state.inner.update(
      (s): Map<string, string> | null | Error => {
        s.gets += 1;
        if (s.failNext) {
          s.failNext = false;
          return new Error("custom store read failure");
        }
        const found = s.rows.get(id);
        return found === undefined ? null : found.clone();
      },
    );
  }

  async set(
    this: Ref<this>,
    id: string,
    values: Map<string, string>,
    _maxAgeSeconds: i64,
  ): Promise<null | Error> {
    return this.#state.inner.update((s): null | Error => {
      s.sets += 1;
      if (s.failNext) {
        s.failNext = false;
        return new Error("custom store write failure");
      }
      s.rows.set(id, values);
      return null;
    });
  }

  async delete(this: Ref<this>, id: string): Promise<null | Error> {
    return this.#state.inner.update((s): null | Error => {
      s.deletes += 1;
      if (s.failNext) {
        s.failNext = false;
        return new Error("custom store delete failure");
      }
      s.rows.delete(id);
      return null;
    });
  }

  async touch(
    this: Ref<this>,
    _id: string,
    _maxAgeSeconds: i64,
  ): Promise<null | Error> {
    return this.#state.inner.update((s): null | Error => {
      s.touches += 1;
      return null;
    });
  }
}

// Recording Database mock reporting the Postgres dialect so Postgres SQL and batching can be
// verified deterministically without an external Postgres daemon.
type RecordedCall = {
  kind: string;
  sql: string;
  paramCount: i64;
};

type FakePgState = {
  calls: RecordedCall[];
  rows: string[];
  changeQueue: i64[];
};

class RecordingPostgresDb {
  #state: shared<{ inner: Lock<FakePgState> }>;

  constructor() {
    this.#state = shared({
      inner: new Lock<FakePgState>({
        calls: [],
        rows: [],
        changeQueue: [],
      }),
    });
  }

  clone(this: Ref<this>): RecordingPostgresDb {
    let copy = new RecordingPostgresDb();
    copy.#state = this.#state.clone();
    return copy;
  }

  queueChanges(this: Ref<this>, counts: i64[]): void {
    this.#state.inner.update((s) => {
      for (const n of counts) s.changeQueue.push(n);
    });
  }

  setRows(this: Ref<this>, rows: string[]): void {
    this.#state.inner.update((s) => {
      s.rows = rows;
    });
  }

  calls(this: Ref<this>): RecordedCall[] {
    return this.#state.inner.update((s) => s.calls.clone());
  }

  dialect(): Dialect {
    return "postgres";
  }

  async rowsJson(
    this: Ref<this>,
    sql: string,
    params: DbValue[],
  ): Promise<string[] | DatabaseError | IoError> {
    return this.#state.inner.update((s) => {
      s.calls.push({
        kind: "rowsJson",
        sql: sql.clone(),
        paramCount: params.length as i64,
      });
      return s.rows.clone();
    });
  }

  async changes(
    this: Ref<this>,
    sql: string,
    params: DbValue[],
  ): Promise<i64 | DatabaseError | IoError> {
    return this.#state.inner.update((s) => {
      s.calls.push({
        kind: "changes",
        sql: sql.clone(),
        paramCount: params.length as i64,
      });
      if (s.changeQueue.length > 0) {
        const first = s.changeQueue.splice(0, 1);
        return first[0]!;
      }
      return 1;
    });
  }

  async script(
    this: Ref<this>,
    sql: string,
  ): Promise<DatabaseError | IoError | null> {
    this.#state.inner.update((s) => {
      s.calls.push({
        kind: "script",
        sql: sql.clone(),
        paramCount: 0,
      });
    });
    return null;
  }
}

// Minimal Postgres wire-protocol server to verify std:postgres Pool + DbSessionStore numbered
// parameters ($1, $2, ...) on the wire.
function pgMessage(kind: u8, body: u8[]): u8[] {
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

function pgCString(s: string): u8[] {
  let out = new TextEncoder().encode(s);
  out.push(0);
  return out;
}

function pgLen(b: Ref<u8[]>, at: usize): usize {
  return ((((b[at] as i64) << 24) |
    ((b[at + 1] as i64) << 16) |
    ((b[at + 2] as i64) << 8) |
    (b[at + 3] as i64)) as usize);
}

async function fakePgServer(
  listener: TcpListener,
  seen: shared<{ queries: Lock<string[]> }>,
): Promise<void> {
  try {
    const conn = await listener.accept(AbortSignal.timeout(10000));
    let got: u8[] = [];
    let started = false;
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
          for (const b of pgMessage(82, [0, 0, 0, 0])) reply.push(b);
          for (const b of pgMessage(90, [73])) reply.push(b);
          continue;
        }
        if (got.length < at + 5 || got.length < at + 1 + pgLen(got, at + 1)) {
          break;
        }
        const kind = got[at]!;
        const body = got.slice(
          (at + 5) as i64,
          (at + 1 + pgLen(got, at + 1)) as i64,
        );
        if (kind === 80) {
          const sql = new TextDecoder().decode(body).split("\0")[1]!.clone();
          seen.queries.update((q) => {
            q.push(sql);
          });
        } else if (kind === 83) {
          for (const b of pgMessage(67, pgCString("DELETE 1"))) reply.push(b);
          for (const b of pgMessage(90, [73])) reply.push(b);
        } else if (kind === 81) {
          const sql = new TextDecoder().decode(body).split("\0")[0]!.clone();
          seen.queries.update((q) => {
            q.push(sql);
          });
          for (const b of pgMessage(67, pgCString("CREATE TABLE"))) reply.push(b);
          for (const b of pgMessage(90, [73])) reply.push(b);
        }
        at = at + 1 + pgLen(got, at + 1);
      }
      got.splice(0, at as i64);
      if (reply.length > 0) await conn.write(reply);
    }
  } catch (_e) {}
}

test("DbSessionStore on SQLite: migration, CRUD, upsert, expiry, touch, and parameter safety", async () => {
  try {
    const db = await Sqlite.open(":memory:");
    const store = dbSessionStore(db.clone());
    same(store.dialect, "sqlite", "dialect");
    same(store.table, "fish_sessions", "default table");

    // Apply via std:migrations Migration helper.
    const mig = store.migration();
    same(mig.name, "001_fish_sessions.sql", "migration name");
    const migs = [mig];
    const applied = await db.migrate(migs);
    assert(applied.length === 1, "one migration applied");

    // Idempotent migrate() call succeeds when table already exists.
    await store.migrate();

    // Verify table and expires_at index exist in sqlite_master.
    const indexes = await query<{ name: string }>(
      db,
      "SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'fish_sessions'",
    );
    let hasExpiresIdx = false;
    for (const idx of indexes) {
      if (idx.name === "fish_sessions_expires_at_idx") hasExpiresIdx = true;
    }
    assert(hasExpiresIdx, "expires_at index created");

    // Set and get.
    let v1 = new Map<string, string>();
    v1.set("user", "alice");
    v1.set("role", "admin");
    const err1 = await store.setAt("sid-1", v1, 60, 1000);
    assert(err1 === null, "setAt succeeds");

    const got1 = await store.getAt("sid-1", 1000);
    assert(
      got1 !== null && !(got1 instanceof Error),
      "getAt returns stored map",
    );
    if (got1 !== null && !(got1 instanceof Error)) {
      same(got1.get("user") ?? "", "alice", "user");
      same(got1.get("role") ?? "", "admin", "role");
    }

    // Upsert updates existing row without duplicating it.
    let v2 = new Map<string, string>();
    v2.set("user", "alice");
    v2.set("role", "owner");
    const err2 = await store.setAt("sid-1", v2, 120, 2000);
    assert(err2 === null, "upsert succeeds");
    const got2 = await store.getAt("sid-1", 65000);
    assert(
      got2 !== null && !(got2 instanceof Error),
      "upserted session still live at 65000",
    );
    if (got2 !== null && !(got2 instanceof Error)) {
      same(got2.get("role") ?? "", "owner", "updated role");
    }

    // Touch extends TTL of live session; does not resurrect expired session.
    const tErr = await store.touchAt("sid-1", 300, 100000);
    assert(tErr === null, "touchAt succeeds");
    const afterTouch = await store.getAt("sid-1", 350000);
    assert(
      afterTouch !== null && !(afterTouch instanceof Error),
      "touched session live at 350000",
    );

    // At or past expiry (100000 + 300000 = 400000), getAt returns null.
    const expired = await store.getAt("sid-1", 400000);
    assert(expired === null, "expired session returns null at boundary");
    const tExpired = await store.touchAt("sid-1", 300, 400000);
    assert(tExpired === null, "touchAt on expired returns null error");
    const stillExpired = await store.getAt("sid-1", 400001);
    assert(stillExpired === null, "touchAt does not resurrect expired session");

    // Parameter binding: SQL injection strings are treated as literal data.
    const evilId = "x'; DROP TABLE fish_sessions; --";
    let evilVals = new Map<string, string>();
    evilVals.set("k", "'); DELETE FROM fish_sessions; --");
    assert(
      (await store.setAt(evilId.clone(), evilVals, 60, 5000)) === null,
      "evil set",
    );
    const gotEvil = await store.getAt(evilId.clone(), 5000);
    assert(
      gotEvil !== null && !(gotEvil instanceof Error),
      "evil id roundtrips safely",
    );
    if (gotEvil !== null && !(gotEvil instanceof Error)) {
      same(
        gotEvil.get("k") ?? "",
        "'); DELETE FROM fish_sessions; --",
        "evil value preserved",
      );
    }

    // Delete removes the row.
    assert((await store.delete(evilId.clone())) === null, "delete succeeds");
    assert((await store.getAt(evilId, 5000)) === null, "deleted session gone");

    await db.close();
  } catch (e) {
    assert(false, "unexpected error: " + e.message);
  }
});

test("DbSessionStore on SQLite: batched pruneExpired removes expired rows in small batches and keeps active rows", async () => {
  try {
    const db = await Sqlite.open(":memory:");
    const store = new DbSessionStore(db.clone(), {
      table: "app_sessions",
      pruneBatchSize: 3,
    });
    await store.migrate();

    // Insert 10 expired sessions (expires_at <= 10000) and 3 active sessions (expires_at > 10000).
    for (let i: i64 = 0; i < 10; i++) {
      let m = new Map<string, string>();
      m.set("i", String(i));
      const err = await store.setAt("exp-" + String(i), m, 5, 1000 + i * 100);
      assert(err === null, "seed expired");
    }
    for (let i: i64 = 0; i < 3; i++) {
      let m = new Map<string, string>();
      m.set("live", String(i));
      const err = await store.setAt("live-" + String(i), m, 60, 10000);
      assert(err === null, "seed live");
    }

    // First single batch deletes exactly 3 expired rows (bounded by batchSize).
    const b1 = await store.pruneExpiredBatch(3, 10000);
    assert(b1 === 3, "first batch deleted 3, got " + String(b1));

    // Remaining 7 expired rows are removed across subsequent small batches by pruneExpired.
    const rest = await store.pruneExpired(3, 10000);
    assert(rest === 7, "pruneExpired deleted remaining 7, got " + String(rest));

    // Second pruneExpired is a no-op returning 0.
    const none = await store.pruneExpired(3, 10000);
    assert(none === 0, "no expired rows left");

    // All 3 active sessions remain intact.
    const rows = await query<{ id: string }>(
      db,
      "SELECT id FROM app_sessions ORDER BY id",
    );
    assert(rows.length === 3, "3 live sessions remain");
    same(rows[0]!.id, "live-0", "live-0 kept");
    same(rows[1]!.id, "live-1", "live-1 kept");
    same(rows[2]!.id, "live-2", "live-2 kept");

    await db.close();
  } catch (e) {
    assert(false, "unexpected error: " + e.message);
  }
});

test("DbSessionStore on SQLite: end-to-end session lifecycle with signed cookies", async () => {
  try {
    const db = await Sqlite.open(":memory:");
    const store = dbSessionStore(db.clone());
    await store.migrate();

    const cfg = resolveSessionConfig({
      secret: "db-secret",
      maxAge: 3600,
      store: store,
    });

    const r1 = await runWithSession(cfg, "/count", "", (bag) => {
      const n = (parseInt(bag.get("n") ?? "0") ?? 0) + 1;
      bag.set("n", String(n));
      return new Response(String(n));
    });
    same(r1.body, "1", "first count");
    assert(r1.setCookieCount === 1, "cookie set on first write");

    const r2 = await runWithSession(cfg, "/count", r1.cookie, (bag) => {
      const n = (parseInt(bag.get("n") ?? "0") ?? 0) + 1;
      bag.set("n", String(n));
      return new Response(String(n));
    });
    same(r2.body, "2", "second count");

    const r3 = await runWithSession(cfg, "/peek", r2.cookie, (bag) => {
      return new Response(bag.get("n") ?? "none");
    });
    same(r3.body, "2", "peek reads persisted session");
    assert(r3.setCookieCount === 0, "peek does not re-set cookie");

    // Rotate moves session to new ID and deletes old row in SQLite.
    const oldCookie = r2.cookie.clone();
    const r4 = await runWithSession(cfg, "/rotate", r2.cookie, (bag) => {
      bag.regenerate();
      bag.set("n", "rotated");
      return new Response("ok");
    });
    same(r4.body, "ok", "rotate ok");

    const rOld = await runWithSession(cfg, "/peek", oldCookie, (bag) => {
      return new Response(bag.get("n") ?? "none");
    });
    same(rOld.body, "none", "old cookie invalidated in DB");

    const rNew = await runWithSession(cfg, "/peek", r4.cookie, (bag) => {
      return new Response(bag.get("n") ?? "none");
    });
    same(rNew.body, "rotated", "new cookie holds rotated session");

    // Destroy deletes row from SQLite.
    const r5 = await runWithSession(cfg, "/logout", r4.cookie, (bag) => {
      bag.destroy();
      return new Response("bye");
    });
    same(r5.body, "bye", "logout ok");
    const remaining = await query<{ id: string }>(
      db,
      "SELECT id FROM fish_sessions",
    );
    assert(remaining.length === 0, "session row removed on destroy");

    await db.close();
  } catch (e) {
    assert(false, "unexpected error: " + e.message);
  }
});

test("DbSessionStore Postgres dialect: schema DDL, SQL, FOR UPDATE SKIP LOCKED batching, and Pool wire protocol", async () => {
  // Check DDL directly.
  const ddl = sessionSchemaSql("postgres", "web_sessions");
  assert(
    ddl.includes("CREATE TABLE IF NOT EXISTS web_sessions"),
    "pg table DDL",
  );
  assert(ddl.includes("expires_at BIGINT NOT NULL"), "pg BIGINT column");
  assert(
    ddl.includes(
      "CREATE INDEX IF NOT EXISTS web_sessions_expires_at_idx ON web_sessions (expires_at)",
    ),
    "pg index DDL",
  );
  const pgMig = sessionMigration("postgres");
  same(pgMig.name, "001_fish_sessions.sql", "pg migration name");
  assert(pgMig.sql.includes("BIGINT NOT NULL"), "pg migration uses BIGINT");

  // Exercise DbSessionStore against recording Postgres Database.
  const pg = new RecordingPostgresDb();
  const store = dbSessionStore(pg.clone(), { table: "web_sessions" });
  same(store.dialect, "postgres", "pg dialect");

  try {
    await store.migrate();

    let vals = new Map<string, string>();
    vals.set("k", "v");
    assert((await store.setAt("p1", vals, 60, 1000)) === null, "pg setAt");

    pg.setRows(['{"data":"[\\"k\\",\\"v\\"]"}']);
    const got = await store.getAt("p1", 1500);
    assert(got !== null && !(got instanceof Error), "pg getAt");
    if (got !== null && !(got instanceof Error)) {
      same(got.get("k") ?? "", "v", "pg decoded value");
    }

    assert((await store.touchAt("p1", 120, 2000)) === null, "pg touchAt");
    assert((await store.delete("p1")) === null, "pg delete");

    // Simulate 3 batches: 2, 2, 1 (total 5) with batchSize=2.
    pg.queueChanges([2, 2, 1]);
    const pruned = await store.pruneExpired(2, 9999);
    assert(pruned === 5, "pg pruneExpired summed 3 batches to 5");

    const calls = pg.calls();
    assert(calls.length === 8, "expected 8 calls, got " + String(calls.length));
    same(calls[0]!.kind, "script", "migrate uses script");
    assert(
      calls[1]!.sql.includes("ON CONFLICT (id) DO UPDATE") &&
        calls[1]!.paramCount === 3,
      "pg upsert sql and params: " + calls[1]!.sql,
    );
    assert(
      calls[2]!.sql.includes("WHERE id = ? AND expires_at > ?") &&
        calls[2]!.paramCount === 2,
      "pg select sql and params: " + calls[2]!.sql,
    );
    assert(
      calls[3]!.sql.includes(
        "SET expires_at = ? WHERE id = ? AND expires_at > ?",
      ) && calls[3]!.paramCount === 3,
      "pg touch sql and params: " + calls[3]!.sql,
    );
    assert(
      calls[4]!.sql.includes("DELETE FROM web_sessions WHERE id = ?") &&
        calls[4]!.paramCount === 1,
      "pg delete sql and params: " + calls[4]!.sql,
    );
    assert(
      calls[5]!.sql.includes("LIMIT ? FOR UPDATE SKIP LOCKED") &&
        calls[5]!.paramCount === 2,
      "pg prune uses FOR UPDATE SKIP LOCKED: " + calls[5]!.sql,
    );
    assert(
      calls[6]!.sql.includes("LIMIT ? FOR UPDATE SKIP LOCKED") &&
        calls[7]!.sql.includes("LIMIT ? FOR UPDATE SKIP LOCKED"),
      "pg prune looped across all 3 batches",
    );

    // Real std:postgres Pool against a local stand-in wire server verifies $1, $2, $3 numbering.
    const listener = await TcpListener.bind("127.0.0.1", 0);
    const pgPort = listener.port;
    const seen = shared({ queries: new Lock<string[]>([]) });
    const serverTask = spawn(fakePgServer(listener, seen.clone()));
    const pool = await Pool.connect(
      "postgres://test@127.0.0.1:" + String(pgPort) + "/test",
    );
    const pgStore = dbSessionStore(pool.clone());
    await pgStore.migrate();
    let v = new Map<string, string>();
    v.set("a", "b");
    assert((await pgStore.setAt("s1", v, 60, 1000)) === null, "pool setAt");
    const removed = await pgStore.pruneExpiredBatch(50, 2000);
    assert(removed === 1, "pool pruneExpiredBatch returned 1");
    await pool.close();
    await serverTask;
    const wire = seen.queries.update((q) => q.clone());
    assert(wire.length >= 3, "wire received migrate, upsert, and prune");
    assert(
      wire[0]!.includes("BIGINT NOT NULL"),
      "wire migrate DDL: " + wire[0]!,
    );
    assert(
      wire[1]!.includes("VALUES ($1, $2, $3) ON CONFLICT (id) DO UPDATE"),
      "wire upsert numbered: " + wire[1]!,
    );
    assert(
      wire[2]!.includes(
        "WHERE expires_at <= $1 ORDER BY expires_at LIMIT $2 FOR UPDATE SKIP LOCKED",
      ),
      "wire prune numbered: " + wire[2]!,
    );
  } catch (e) {
    assert(false, "unexpected error: " + e.message);
  }
});

test("Custom user-defined SessionStore class works end-to-end with std:session", async () => {
  const custom = new CustomMapSessionStore();
  const cfg = resolveSessionConfig({
    secret: "custom-secret",
    maxAge: 600,
    store: custom.clone(),
  });

  const r1 = await runWithSession(cfg, "/set", "", (bag) => {
    bag.set("who", "bob");
    return new Response("saved");
  });
  same(r1.body, "saved", "set response");
  assert(r1.status === 200, "set 200");

  const r2 = await runWithSession(cfg, "/get", r1.cookie, (bag) => {
    return new Response(bag.get("who") ?? "none");
  });
  same(r2.body, "bob", "get reads from custom store");

  // Store error returns 500 without crashing.
  custom.setFailNext(true);
  const rErr = await runWithSession(cfg, "/get", r1.cookie, (bag) => {
    return new Response(bag.get("who") ?? "none");
  });
  assert(rErr.status === 500, "store error yields 500");

  const r3 = await runWithSession(cfg, "/del", r1.cookie, (bag) => {
    bag.destroy();
    return new Response("gone");
  });
  same(r3.body, "gone", "destroy response");
  const st = custom.stats();
  assert(st.sets === 1, "1 set");
  assert(st.gets === 3, "3 gets");
  assert(st.deletes === 1, "1 delete");
  assert(st.size === 0, "store empty after destroy");
});

test("MemoryStore and RedisStore satisfy the open SessionStore interface", async () => {
  // MemoryStore keeps sync load/save/destroy/size and also implements SessionStore.
  const mem = new MemoryStore();
  let v = new Map<string, string>();
  v.set("a", "1");
  mem.save("sync-id", v, 1000, 0);
  const loaded = mem.load("sync-id", 500);
  assert(
    loaded !== null && loaded.get("a") === "1",
    "MemoryStore sync load works",
  );
  assert(mem.load("sync-id", 1000) === null, "MemoryStore sync expiry works");

  const asDyn: Dyn<SessionStore> = mem;
  let v2 = new Map<string, string>();
  v2.set("k", "v");
  assert((await asDyn.set("async-id", v2, 60)) === null, "MemoryStore async set");
  const got = await asDyn.get("async-id");
  assert(got !== null && !(got instanceof Error), "MemoryStore async get");
  if (got !== null && !(got instanceof Error)) {
    same(got.get("k") ?? "", "v", "MemoryStore async value");
  }
  assert(
    (await asDyn.touch("async-id", 120)) === null,
    "MemoryStore async touch",
  );
  assert((await asDyn.delete("async-id")) === null, "MemoryStore async delete");
  assert((await asDyn.get("async-id")) === null, "MemoryStore deleted");

  // RedisStore also coerces to Dyn<SessionStore> without error.
  try {
    const client = createClient({ url: "redis://127.0.0.1:1" });
    const redisDyn: Dyn<SessionStore> = new RedisStore(client);
    const _cfg = resolveSessionConfig({ secret: "s", store: redisDyn });
    assert(true, "RedisStore coerces to Dyn<SessionStore>");
  } catch (e) {
    assert(false, "unexpected RedisStore setup error: " + e.message);
  }
});
