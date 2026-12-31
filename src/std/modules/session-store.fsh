import { hmac, randomBytes } from "crypto";
import {
  DatabaseError,
  exec,
  execute,
  queryOne,
  type Database,
  type DbValue,
  type Dialect,
} from "std:db";
import type { Migration } from "std:migrations";
import { RedisClient, type RedisError } from "std:redis";

// Where sessions live between requests. Any class implementing these methods can be passed as
// SessionOptions.store (as Dyn<SessionStore>), beside MemoryStore, RedisStore, and
// DbSessionStore. Methods return an Error value on failure because async interface methods
// cannot declare throws clauses; the session middleware turns any returned Error into 500.
export interface SessionStore {
  get(id: string): Promise<Map<string, string> | null | Error>;
  set(
    id: string,
    values: Map<string, string>,
    maxAgeSeconds: i64,
  ): Promise<null | Error>;
  delete(id: string): Promise<null | Error>;
  touch(id: string, maxAgeSeconds: i64): Promise<null | Error>;
}

// secret signs the session cookie and name names it; maxAge is the seconds a session lasts from
// its last change; secure sends the cookie over HTTPS only; store holds the sessions, in process
// memory by default.
export type SessionOptions = {
  secret: string;
  name?: string;
  maxAge?: i64;
  secure?: boolean;
  store?: Dyn<SessionStore>;
};

function encodeValues(values: Ref<Map<string, string>>): string {
  let pairs: string[] = [];
  for (const [k, v] of values) {
    pairs.push(k.clone());
    pairs.push(v.clone());
  }
  return JSON.stringify(pairs);
}

function decodeValues(text: Ref<string>): Map<string, string> | null {
  let pairs: string[] = [];
  try {
    pairs = JSON.parse<string[]>(text);
  } catch (e) {
    return null;
  }
  let values = new Map<string, string>();
  for (let i: usize = 0; i + 1 < pairs.length; i += 2) {
    values.set(pairs[i].clone(), pairs[i + 1].clone());
  }
  return values;
}

type StoredSession = { values: Map<string, string>; expires: i64 };
type StoredSessions = { sessions: Map<string, StoredSession>; sweepAt: usize };

// Sessions held in process memory, lost when it exits. Expired ones are dropped as they are
// read, and all of them whenever the table has doubled since the last sweep.
export class MemoryStore {
  private state: Lock<StoredSessions> = new Lock<StoredSessions>({
    sessions: new Map<string, StoredSession>(),
    sweepAt: 1024,
  });

  // The session's values, or null when there is none or it expired before now, in milliseconds.
  load(id: string, now: i64): Map<string, string> | null {
    return this.state.update((s): Map<string, string> | null => {
      const found = s.sessions.get(id);
      if (found === undefined) return null;
      if (found.expires <= now) {
        s.sessions.delete(id);
        return null;
      }
      return found.values;
    });
  }

  save(id: string, values: Map<string, string>, expires: i64, now: i64) {
    this.state.update((s) => {
      if (s.sessions.size >= s.sweepAt) {
        let expired: string[] = [];
        for (const [k, v] of s.sessions)
          if (v.expires <= now) expired.push(k.clone());
        for (const k of expired) s.sessions.delete(k);
        s.sweepAt = s.sessions.size * 2 < 1024 ? 1024 : s.sessions.size * 2;
      }
      s.sessions.set(id, { values, expires });
    });
  }

  destroy(id: string) {
    this.state.update((s) => {
      s.sessions.delete(id);
    });
  }

  get size(): i64 {
    return this.state.update((s) => s.sessions.size as i64);
  }

  async get(
    this: Ref<this>,
    id: string,
  ): Promise<Map<string, string> | null | Error> {
    return this.load(id, Date.now());
  }

  async set(
    this: Ref<this>,
    id: string,
    values: Map<string, string>,
    maxAgeSeconds: i64,
  ): Promise<null | Error> {
    const now = Date.now();
    this.save(id, values, now + maxAgeSeconds * 1000, now);
    return null;
  }

  async delete(this: Ref<this>, id: string): Promise<null | Error> {
    this.destroy(id);
    return null;
  }

  async touch(
    this: Ref<this>,
    id: string,
    maxAgeSeconds: i64,
  ): Promise<null | Error> {
    const now = Date.now();
    this.state.update((s) => {
      const found = s.sessions.get(id);
      if (found === undefined) return;
      if (found.expires <= now) {
        s.sessions.delete(id);
        return;
      }
      s.sessions.set(id, {
        values: found.values,
        expires: now + maxAgeSeconds * 1000,
      });
    });
    return null;
  }
}

// Sessions in Redis under prefix plus the session ID, "sess:" as connect-redis's, each a JSON
// array of names and values that Redis expires itself.
export class RedisStore {
  readonly client: RedisClient;
  readonly prefix: string;
  constructor(client: RedisClient, prefix: string = "sess:") {
    this.client = client;
    this.prefix = prefix;
  }

  // A value that isn't such an array is no session.
  async load(
    this: Ref<this>,
    id: string,
  ): Promise<Map<string, string> | null> throws
    RedisError | IoError | AbortError {
    const text = await this.client.get(this.prefix + id);
    if (text === null) return null;
    return decodeValues(text);
  }

  async save(
    this: Ref<this>,
    id: string,
    values: Ref<Map<string, string>>,
    seconds: i64,
  ): Promise<void> throws RedisError | IoError | AbortError {
    await this.client.set(this.prefix + id, encodeValues(values), {
      EX: seconds,
    });
  }

  async destroy(
    this: Ref<this>,
    id: string,
  ): Promise<void> throws RedisError | IoError | AbortError {
    await this.client.del(this.prefix + id);
  }

  async get(
    this: Ref<this>,
    id: string,
  ): Promise<Map<string, string> | null | Error> {
    try {
      return await this.load(id);
    } catch (e) {
      return new Error(e.message);
    }
  }

  async set(
    this: Ref<this>,
    id: string,
    values: Map<string, string>,
    maxAgeSeconds: i64,
  ): Promise<null | Error> {
    try {
      await this.save(id, values, maxAgeSeconds);
      return null;
    } catch (e) {
      return new Error(e.message);
    }
  }

  async delete(this: Ref<this>, id: string): Promise<null | Error> {
    try {
      await this.destroy(id);
      return null;
    } catch (e) {
      return new Error(e.message);
    }
  }

  async touch(
    this: Ref<this>,
    id: string,
    maxAgeSeconds: i64,
  ): Promise<null | Error> {
    try {
      await this.client.expire(this.prefix + id, maxAgeSeconds);
      return null;
    } catch (e) {
      return new Error(e.message);
    }
  }
}

const DEFAULT_SESSION_TABLE = "fish_sessions";
const DEFAULT_PRUNE_BATCH_SIZE: i64 = 500;

export type DbSessionStoreOptions = {
  // Table name holding sessions (default "fish_sessions"). Must be a plain ASCII SQL identifier.
  table?: string;
  // Maximum expired rows deleted per batch by pruneExpired / pruneExpiredBatch (default 500).
  pruneBatchSize?: i64;
};

function validTableName(name: Ref<string>): string {
  assert(
    name.length > 0 &&
      name.length <= 63 &&
      /^[A-Za-z_][A-Za-z0-9_]*$/.test(name),
    "session table name must be an ASCII SQL identifier (letters, digits, underscores, starting with a letter or underscore): " +
      name,
  );
  return name.clone();
}

// DDL creating the sessions table and its expires_at index for the given SQL dialect.
export function sessionSchemaSql(
  dialect: Dialect,
  table: string = DEFAULT_SESSION_TABLE,
): string {
  const tbl = validTableName(table);
  const idx = tbl + "_expires_at_idx";
  if (dialect === "postgres") {
    return (
      "CREATE TABLE IF NOT EXISTS " +
      tbl +
      " (id TEXT PRIMARY KEY, data TEXT NOT NULL, expires_at BIGINT NOT NULL);\n" +
      "CREATE INDEX IF NOT EXISTS " +
      idx +
      " ON " +
      tbl +
      " (expires_at)"
    );
  }
  if (dialect === "mysql") {
    return (
      "CREATE TABLE IF NOT EXISTS " +
      tbl +
      " (id VARCHAR(255) PRIMARY KEY, data TEXT NOT NULL, expires_at BIGINT NOT NULL, INDEX " +
      idx +
      " (expires_at))"
    );
  }
  return (
    "CREATE TABLE IF NOT EXISTS " +
    tbl +
    " (id TEXT PRIMARY KEY, data TEXT NOT NULL, expires_at INTEGER NOT NULL);\n" +
    "CREATE INDEX IF NOT EXISTS " +
    idx +
    " ON " +
    tbl +
    " (expires_at)"
  );
}

// A std:migrations Migration creating the sessions table and its expires_at index.
export function sessionMigration(
  dialect: Dialect,
  table: string = DEFAULT_SESSION_TABLE,
  name: string = "001_fish_sessions.sql",
): Migration {
  return {
    name,
    sql: sessionSchemaSql(dialect, table),
  };
}

function upsertSql(dialect: Dialect, table: Ref<string>): string {
  if (dialect === "mysql") {
    return (
      "INSERT INTO " +
      table +
      " (id, data, expires_at) VALUES (?, ?, ?) " +
      "ON DUPLICATE KEY UPDATE data = VALUES(data), expires_at = VALUES(expires_at)"
    );
  }
  return (
    "INSERT INTO " +
    table +
    " (id, data, expires_at) VALUES (?, ?, ?) " +
    "ON CONFLICT (id) DO UPDATE SET data = excluded.data, expires_at = excluded.expires_at"
  );
}

function pruneBatchSql(dialect: Dialect, table: Ref<string>): string {
  if (dialect === "postgres") {
    return (
      "DELETE FROM " +
      table +
      " WHERE id IN (SELECT id FROM " +
      table +
      " WHERE expires_at <= ? ORDER BY expires_at LIMIT ? FOR UPDATE SKIP LOCKED)"
    );
  }
  if (dialect === "mysql") {
    return (
      "DELETE FROM " + table + " WHERE expires_at <= ? ORDER BY expires_at LIMIT ?"
    );
  }
  return (
    "DELETE FROM " +
    table +
    " WHERE id IN (SELECT id FROM " +
    table +
    " WHERE expires_at <= ? ORDER BY expires_at LIMIT ?)"
  );
}

type DbSessionRow = { data: string };

type DbSessionState<D extends Database> = {
  db: D;
  dialect: Dialect;
  table: string;
  pruneBatchSize: i64;
};

// Sessions stored in any std:db Database (SQLite, Postgres, or MySQL).
// Holds its database inside shared state so instances have no disposer of their own and can be
// passed as Dyn<SessionStore> to session().
export class DbSessionStore<D extends Database> {
  #state: shared<DbSessionState<D>>;

  constructor(db: D, options: DbSessionStoreOptions = {}) {
    const table = validTableName(options.table ?? DEFAULT_SESSION_TABLE);
    const rawBatch = options.pruneBatchSize ?? DEFAULT_PRUNE_BATCH_SIZE;
    const pruneBatchSize: i64 =
      rawBatch > 0 ? rawBatch : DEFAULT_PRUNE_BATCH_SIZE;
    const dialect = db.dialect();
    this.#state = shared<DbSessionState<D>>({
      db,
      dialect,
      table,
      pruneBatchSize,
    });
  }

  get dialect(): Dialect {
    return this.#state.dialect;
  }

  get table(): string {
    return this.#state.table.clone();
  }

  #db(this: Ref<this>): D {
    return this.#state.update((s) => s.db.clone());
  }

  // Runs the sessions table and expires_at index DDL against the database (idempotent).
  async migrate(this: Ref<this>): Promise<void> throws DatabaseError | IoError {
    const db = this.#db();
    const sql = sessionSchemaSql(
      this.#state.dialect,
      this.#state.table.clone(),
    );
    await exec(db, sql);
  }

  // Returns the std:migrations Migration for this store's dialect and table.
  migration(
    this: Ref<this>,
    name: string = "001_fish_sessions.sql",
  ): Migration {
    return sessionMigration(
      this.#state.dialect,
      this.#state.table.clone(),
      name,
    );
  }

  async get(
    this: Ref<this>,
    id: string,
  ): Promise<Map<string, string> | null | Error> {
    return await this.getAt(id, Date.now());
  }

  async getAt(
    this: Ref<this>,
    id: string,
    now: i64,
  ): Promise<Map<string, string> | null | Error> {
    const db = this.#db();
    const sql =
      "SELECT data FROM " +
      this.#state.table +
      " WHERE id = ? AND expires_at > ?";
    const params: DbValue[] = [id, now];
    try {
      const row = await queryOne<DbSessionRow>(db, sql, params);
      if (row === null) return null;
      return decodeValues(row.data);
    } catch (e) {
      return new Error(e.message);
    }
  }

  async set(
    this: Ref<this>,
    id: string,
    values: Map<string, string>,
    maxAgeSeconds: i64,
  ): Promise<null | Error> {
    return await this.setAt(id, values, maxAgeSeconds, Date.now());
  }

  async setAt(
    this: Ref<this>,
    id: string,
    values: Map<string, string>,
    maxAgeSeconds: i64,
    now: i64,
  ): Promise<null | Error> {
    const db = this.#db();
    const expiresAt = now + maxAgeSeconds * 1000;
    const sql = upsertSql(this.#state.dialect, this.#state.table);
    const params: DbValue[] = [id, encodeValues(values), expiresAt];
    try {
      await execute(db, sql, params);
      return null;
    } catch (e) {
      return new Error(e.message);
    }
  }

  async delete(this: Ref<this>, id: string): Promise<null | Error> {
    const db = this.#db();
    const sql = "DELETE FROM " + this.#state.table + " WHERE id = ?";
    const params: DbValue[] = [id];
    try {
      await execute(db, sql, params);
      return null;
    } catch (e) {
      return new Error(e.message);
    }
  }

  async touch(
    this: Ref<this>,
    id: string,
    maxAgeSeconds: i64,
  ): Promise<null | Error> {
    return await this.touchAt(id, maxAgeSeconds, Date.now());
  }

  async touchAt(
    this: Ref<this>,
    id: string,
    maxAgeSeconds: i64,
    now: i64,
  ): Promise<null | Error> {
    const db = this.#db();
    const expiresAt = now + maxAgeSeconds * 1000;
    const sql =
      "UPDATE " +
      this.#state.table +
      " SET expires_at = ? WHERE id = ? AND expires_at > ?";
    const params: DbValue[] = [expiresAt, id, now];
    try {
      await execute(db, sql, params);
      return null;
    } catch (e) {
      return new Error(e.message);
    }
  }

  // Deletes at most one bounded batch of expired sessions (expires_at <= now), returning how
  // many rows were removed.
  async pruneExpiredBatch(
    this: Ref<this>,
    batchSize?: i64,
    now?: i64,
  ): Promise<i64> throws DatabaseError | IoError {
    const db = this.#db();
    const raw = batchSize ?? this.#state.pruneBatchSize;
    const limit: i64 = raw > 0 ? raw : this.#state.pruneBatchSize;
    const cutoff = now ?? Date.now();
    const sql = pruneBatchSql(this.#state.dialect, this.#state.table);
    const params: DbValue[] = [cutoff, limit];
    return await execute(db, sql, params);
  }

  // Deletes expired sessions in small bounded batches until fewer than batchSize rows are
  // deleted, returning the total number of rows removed.
  async pruneExpired(
    this: Ref<this>,
    batchSize?: i64,
    now?: i64,
  ): Promise<i64> throws DatabaseError | IoError {
    const raw = batchSize ?? this.#state.pruneBatchSize;
    const limit: i64 = raw > 0 ? raw : this.#state.pruneBatchSize;
    const cutoff = now ?? Date.now();
    let total: i64 = 0;
    while (true) {
      const removed = await this.pruneExpiredBatch(limit, cutoff);
      total += removed;
      if (removed < limit) break;
    }
    return total;
  }
}

export function dbSessionStore<D extends Database>(
  db: D,
  options: DbSessionStoreOptions = {},
): DbSessionStore<D> {
  return new DbSessionStore<D>(db, options);
}

// The cookie value for a session ID, as express-session signs one with cookie-signature: "s:", the
// ID, ".", and its HMAC-SHA256 under secret in base64 without padding.
export function sign(id: string, secret: string): string {
  return "s:" + id + "." + mac(id, secret);
}

// The session ID a signed cookie value holds, or null when the signature doesn't match.
export function unsign(value: string, secret: string): string | null {
  if (!value.startsWith("s:")) return null;
  const dot = value.lastIndexOf(".");
  if (dot < 2) return null;
  const id = value.slice(2, dot);
  return same(value.slice(dot + 1), mac(id, secret)) ? id : null;
}

function mac(id: string, secret: string): string {
  const text = hmac("sha256", secret, id).toBase64();
  let end = text.length as i64;
  while (end > 0 && text.charCodeAt((end - 1) as usize) === 61) end--;
  return text.slice(0, end);
}

// Whether two strings are equal, taking the same time wherever they differ.
function same(a: string, b: string): boolean {
  const x = new TextEncoder().encode(a);
  const y = new TextEncoder().encode(b);
  if (x.length !== y.length) return false;
  let diff: u8 = 0;
  for (let i: usize = 0; i < x.length; i++) diff = diff | (x[i] ^ y[i]);
  return diff === 0;
}

// 24 random bytes, as express-session's uid-safe IDs.
function newId(): string {
  return randomBytes(24).toBase64({ alphabet: "base64url", omitPadding: true });
}

export type SessionSnapshot = {
  id: string;
  values: Map<string, string>;
  changed: boolean;
  destroyed: boolean;
};

export type SessionConfig = {
  store: Dyn<SessionStore>;
  secret: string;
  name: string;
  maxAge: i64;
  secure: boolean;
};

export type LoadedSession = {
  signed: string | null;
  id: string;
  values: Map<string, string>;
  initialId: string;
  spareId: string;
};

export function resolveSessionConfig(
  options: SessionOptions,
): shared<SessionConfig> {
  assert(
    options.secret.length > 0,
    "session() needs a secret to sign its cookie with",
  );
  let store: Dyn<SessionStore> = new MemoryStore();
  if (options.store !== undefined) store = options.store;
  return shared<SessionConfig>({
    store,
    secret: options.secret.clone(),
    name: options.name ?? "sid",
    maxAge: options.maxAge ?? 86400,
    secure: options.secure ?? false,
  });
}

export async function loadSessionRequest(
  state: Ref<shared<SessionConfig>>,
  req: Ref<Request>,
): Promise<LoadedSession | Error> {
  const signed = req.cookies.get(state.name);
  let id = "";
  let values = new Map<string, string>();
  const sid = signed === null ? null : unsign(signed, state.secret);
  if (sid !== null) {
    const found = await state.store.get(sid.clone());
    if (found instanceof Error) return found;
    if (found !== null) {
      id = sid;
      values = found;
    }
  }
  return {
    signed,
    id: id.clone(),
    values,
    initialId: id === "" ? newId() : id,
    spareId: newId(),
  };
}

export async function commitSessionResponse(
  state: Ref<shared<SessionConfig>>,
  signed: string | null,
  id: string,
  end: SessionSnapshot,
  res: Response,
): Promise<Response | Error> {
  if (id !== "" && (end.destroyed || end.id !== id)) {
    const delErr = await state.store.delete(id.clone());
    if (delErr instanceof Error) return delErr;
  }
  if (end.destroyed) {
    if (signed !== null) res.cookies.delete(state.name.clone());
    return res;
  }
  if (!end.changed || (id === "" && end.values.size === 0)) return res;
  const saveErr = await state.store.set(
    end.id.clone(),
    end.values,
    state.maxAge,
  );
  if (saveErr instanceof Error) return saveErr;
  res.cookies.set(state.name.clone(), sign(end.id, state.secret), {
    path: "/",
    maxAge: state.maxAge,
    httpOnly: true,
    sameSite: "lax",
    secure: state.secure,
  });
  return res;
}
