import type { CompiledQuery } from "std:query";
import { DatabaseError, type DbValue, type Dialect } from "std:db";
import {
  __migrationOrder,
  __migrationScript,
  type Migration,
  type MigrationError,
} from "std:migrations";
import {
  __jobSettings,
  __queueSettings,
  __retryDelay,
  __LEASE_LAPSED,
  __claimToken,
  type DeadJob,
  type EnqueueOptions,
  type Job,
  type QueueOptions,
  type QueueSettings,
} from "std:jobs";
declare function fsh_rt_sqlite_database(): i64;
declare function fsh_rt_sqlite_open(
  db: i64,
  path: Ptr<u8>,
  readonly: i64,
  timeout: i64,
  wal: i64,
): i64;
declare function fsh_rt_sqlite_exec(statement: i64, sql: Ptr<u8>): i64;
declare function fsh_rt_sqlite_idle(statement: i64): i64;
declare function fsh_rt_sqlite_restore(statement: i64, idle: i64): void;
declare function fsh_rt_sqlite_transaction(): i64;
declare function fsh_rt_sqlite_transaction_release(transaction: i64): void;
declare function fsh_rt_sqlite_abandon(db: i64, transaction: i64): void;
declare function fsh_rt_sqlite_forsake(transaction: i64): void;
declare function fsh_rt_sqlite_hand_over(transaction: i64): void;
declare function fsh_rt_sqlite_begin(statement: i64): i64;
declare function fsh_rt_sqlite_commit(statement: i64): i64;
declare function fsh_rt_sqlite_rollback(statement: i64): i64;
declare function fsh_rt_sqlite_error(db: i64): Ptr<u8>;
declare function fsh_rt_sqlite_retain(db: i64): void;
declare function fsh_rt_sqlite_release(db: i64): void;
declare function fsh_rt_sqlite_close(db: i64): void;
declare function fsh_rt_sqlite_statement(db: i64): i64;
declare function fsh_rt_sqlite_statement_in(db: i64, transaction: i64): i64;
declare function fsh_rt_sqlite_statement_retain(statement: i64): void;
declare function fsh_rt_sqlite_statement_release(statement: i64): void;
declare function fsh_rt_sqlite_finalize(statement: i64): void;
declare function fsh_rt_sqlite_lock(statement: i64): i64;
declare function fsh_rt_sqlite_unlock(statement: i64, finalize: i64): void;
declare function fsh_rt_sqlite_prepare(
  statement: i64,
  sql: Ptr<u8>,
  length: i64,
): i64;
declare function fsh_rt_sqlite_reset(statement: i64): i64;
declare function fsh_rt_sqlite_parameters(statement: i64): i64;
declare function fsh_rt_sqlite_parameter_name(statement: i64, at: i64): Ptr<u8>;
declare function fsh_rt_sqlite_bind_null(statement: i64, at: i64): i64;
declare function fsh_rt_sqlite_bind_integer(
  statement: i64,
  at: i64,
  value: i64,
): i64;
declare function fsh_rt_sqlite_bind_double(
  statement: i64,
  at: i64,
  value: f64,
): i64;
declare function fsh_rt_sqlite_bind_text(
  statement: i64,
  at: i64,
  text: Ptr<u8>,
  length: i64,
): i64;
declare function fsh_rt_sqlite_bind_blob(
  statement: i64,
  at: i64,
  data: Ptr<u8>,
  length: i64,
): i64;
declare function fsh_rt_sqlite_step(statement: i64): i64;
declare function fsh_rt_sqlite_row(statement: i64): Ptr<u8>;
declare function fsh_rt_sqlite_changes(statement: i64): i64;
declare function fsh_rt_sqlite_last_insert_rowid(statement: i64): i64;

// A value a statement's ?, ?1 or :name can take: a boolean is bound as 0 or 1, bytes as a BLOB.
export type SqlValue = null | boolean | i64 | f64 | string | u8[];

// A statement's parameters: in order, or by name from a Map whose keys are the names written as
// :name, $name or @name in the SQL, without that first character.
export type SqlParams = SqlValue[] | Map<string, SqlValue>;

// What SQLite said went wrong, with its primary result code: 1 for bad SQL, 19 for a constraint.
export class SqliteError extends Error {
  code: i64;
  constructor(message: string, code: i64) {
    super(message);
    this.name = "SqliteError";
    this.code = code;
  }
}

// A row that can't be read as the type asked for: a column it needs is missing, null where the
// field can't be, or of another type.
export class RowError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "RowError";
  }
}

// How Database.open connects: readonly opens without writing or making the file, busyTimeout is how
// many milliseconds a call waits for a lock another connection holds (5000 when not given), and
// wal puts the database in write-ahead-log mode.
export type OpenOptions = {
  readonly?: boolean;
  busyTimeout?: i64;
  wal?: boolean;
};

// What a statement that reads no rows did: how many rows it inserted, updated or deleted, and the
// rowid of the connection's last insert.
export type RunResult = { changes: i64; lastInsertRowid: i64 };

// A run's rows, each as the JSON the runtime wrote it as, and its counts.
type Outcome = { rows: string[]; changes: i64; lastInsertRowid: i64 };

// The handles a Statement is made from. A class of this module's own, so that only prepare can
// make a Statement: a number passed for a handle would be read as an address.
class Prepared {
  db: i64;
  statement: i64;
  constructor(db: i64, statement: i64) {
    this.db = db;
    this.statement = statement;
  }
}

function failure(db: i64, code: i64): SqliteError {
  return new SqliteError(unsafe { fromCString(fsh_rt_sqlite_error(db)) }, code);
}

// Text as bytes with a NUL after them, so a pointer can be taken to empty text too.
function terminated(text: string): u8[] {
  let bytes = new TextEncoder().encode(text);
  bytes.push(0);
  return bytes;
}

function bind(statement: i64, at: i64, p: Ref<SqlValue>): i64 {
  if (p === null) return unsafe { fsh_rt_sqlite_bind_null(statement, at) };
  if (typeof p === "boolean")
    return unsafe { fsh_rt_sqlite_bind_integer(statement, at, p ? 1 : 0) };
  if (typeof p === "string") {
    const bytes = terminated(p);
    return unsafe {
      fsh_rt_sqlite_bind_text(
        statement,
        at,
        ptrOf(bytes[0]),
        (bytes.length as i64) - 1,
      )
    };
  }
  if (typeof p === "number") {
    // A union says whether it holds an i64 or an f64 only by comparing equal to one, so the
    // number's text is read back as an i64: a float is never equal to it.
    const text = JSON.stringify(p);
    const whole = parseInt(text);
    if (whole !== null && p === whole)
      return unsafe { fsh_rt_sqlite_bind_integer(statement, at, whole) };
    const real = parseFloat(text);
    if (real !== null)
      return unsafe { fsh_rt_sqlite_bind_double(statement, at, real) };
    // JSON has no text for an infinity or NaN; SQLite stores NaN as NULL.
    const infinity: f64 = 1e300 * 1e300;
    if (p === infinity)
      return unsafe { fsh_rt_sqlite_bind_double(statement, at, infinity) };
    if (p === -infinity)
      return unsafe { fsh_rt_sqlite_bind_double(statement, at, -infinity) };
    return unsafe { fsh_rt_sqlite_bind_null(statement, at) };
  }
  const none: u8[] = [0 as u8];
  return p.length === 0
    ? unsafe { fsh_rt_sqlite_bind_blob(statement, at, ptrOf(none[0]), 0) }
    : unsafe {
        fsh_rt_sqlite_bind_blob(statement, at, ptrOf(p[0]), p.length as i64)
      };
}

// Binds params to a statement just compiled or reset, giving the failure back as stepped does.
function bound(
  db: i64,
  statement: i64,
  params: Ref<SqlParams>,
): SqliteError | null {
  const takes = unsafe { fsh_rt_sqlite_parameters(statement) };
  if (params instanceof Map) return boundByName(db, statement, takes, params);
  const given = params.length as i64;
  if (takes !== given)
    return new SqliteError(
      "the statement takes " +
        String(takes) +
        (takes === 1 ? " parameter" : " parameters") +
        ", but " +
        String(given) +
        (given === 1 ? " was" : " were") +
        " given",
      25,
    );
  let at: i64 = 1;
  for (const p of params) {
    const code = bind(statement, at, p);
    if (code !== 0) return failure(db, code);
    at += 1;
  }
  return null;
}

// Binds each named parameter from the Map's value for its name. A parameter with no name, a name
// the Map lacks, or a key no parameter has is refused, as SQLite would bind NULL or ignore it.
function boundByName(
  db: i64,
  statement: i64,
  takes: i64,
  params: Ref<Map<string, SqlValue>>,
): SqliteError | null {
  let used = new Set<string>();
  for (let at: i64 = 1; at <= takes; at++) {
    const name = unsafe {
      fromCString(fsh_rt_sqlite_parameter_name(statement, at))
    };
    if (name.length === 0 || name.startsWith("?"))
      return new SqliteError(
        "parameter " +
          String(at) +
          " has no name for a Map to give it a value by; write it as :name or $name, or pass the values in an array",
        25,
      );
    const key = name.slice(1);
    if (!params.has(key))
      return new SqliteError(
        "no value is given for the statement's parameter " +
          name +
          "; the Map needs the key '" +
          key +
          "'",
        25,
      );
    const p = params.get(key);
    const code = bind(statement, at, p);
    if (code !== 0) return failure(db, code);
    used.add(key);
  }
  for (const [key, _p] of params) {
    if (!used.has(key))
      return new SqliteError(
        "the statement has no parameter named '" +
          key +
          "'; a Map's keys are the names written after ':', '$' or '@'",
        25,
      );
  }
  return null;
}

// Binds params and steps the statement to its end, or to its first row when one is wanted,
// keeping the rows wanted: -1 for all, 0 for none. It holds the connection's lock, so it gives
// its failure back rather than throwing past the unlock.
function stepped(
  db: i64,
  statement: i64,
  params: Ref<SqlParams>,
  wanted: i64,
  out: Mut<Outcome>,
): SqliteError | null {
  const failed = bound(db, statement, params);
  if (failed !== null) return failed;
  while (true) {
    const code = unsafe { fsh_rt_sqlite_step(statement) };
    if (code === 101) break;
    if (code !== 100) return failure(db, code);
    if (wanted === 0) continue;
    out.rows.push(unsafe { fromCString(fsh_rt_sqlite_row(statement)) });
    if (wanted === 1) break;
  }
  out.changes = unsafe { fsh_rt_sqlite_changes(statement) };
  out.lastInsertRowid = unsafe { fsh_rt_sqlite_last_insert_rowid(statement) };
  return null;
}

// One run, on the blocking pool: the statement is compiled from sql first, and finalized after,
// when it is given, and otherwise is one prepared before. The job holds a count of the statement,
// released here, so a caller that stops waiting can't close the connection under it, and the turn
// of a call in a transaction, so the transaction's next call waits for it all the same.
function work(
  db: i64,
  statement: i64,
  sql: string | null,
  params: Ref<SqlParams>,
  wanted: i64,
  _turn: Permit | null = null,
): Outcome throws SqliteError {
  let out: Outcome = { rows: [], changes: 0, lastInsertRowid: 0 };
  let code = unsafe { fsh_rt_sqlite_lock(statement) };
  if (code === 0) {
    if (sql === null) code = unsafe { fsh_rt_sqlite_reset(statement) };
    else {
      const text = terminated(sql);
      code = unsafe {
        fsh_rt_sqlite_prepare(
          statement,
          ptrOf(text[0]),
          (text.length as i64) - 1,
        )
      };
    }
  }
  const failed =
    code !== 0
      ? failure(db, code)
      : stepped(db, statement, params, wanted, out);
  unsafe {
    fsh_rt_sqlite_unlock(statement, sql === null ? 0 : 1);
  }
  unsafe {
    fsh_rt_sqlite_statement_release(statement);
  }
  if (failed !== null) throw failed;
  return out;
}

function compile(
  db: i64,
  statement: i64,
  sql: string,
): void throws SqliteError {
  let code = unsafe { fsh_rt_sqlite_lock(statement) };
  if (code === 0) {
    const text = terminated(sql);
    code = unsafe {
      fsh_rt_sqlite_prepare(statement, ptrOf(text[0]), (text.length as i64) - 1)
    };
  }
  const failed = code !== 0 ? failure(db, code) : null;
  unsafe {
    fsh_rt_sqlite_unlock(statement, 0);
  }
  unsafe {
    fsh_rt_sqlite_statement_release(statement);
  }
  if (failed !== null) throw failed;
}

function connect(
  db: i64,
  path: string,
  readonly: boolean,
  timeout: i64,
  wal: boolean,
): void throws SqliteError {
  const name = terminated(path);
  const code = unsafe {
    fsh_rt_sqlite_open(
      db,
      ptrOf(name[0]),
      readonly ? 1 : 0,
      timeout,
      wal ? 1 : 0,
    )
  };
  const failed = code !== 0 ? failure(db, code) : null;
  unsafe {
    fsh_rt_sqlite_release(db);
  }
  if (failed !== null) throw failed;
}

// Runs a script of statements on a statement handle of its own, which holds the connection's lock
// and is freed after. A script that is a whole transaction is rolled back here if it fails, so no
// other statement runs inside what it left open and no caller has to be there to end it.
function script(
  db: i64,
  statement: i64,
  sql: string,
  whole: boolean = false,
  _turn: Permit | null = null,
): void throws SqliteError {
  let code = unsafe { fsh_rt_sqlite_lock(statement) };
  const idle = unsafe { fsh_rt_sqlite_idle(statement) };
  if (code === 0) {
    const text = terminated(sql);
    code = unsafe { fsh_rt_sqlite_exec(statement, ptrOf(text[0])) };
  }
  const failed = code !== 0 ? failure(db, code) : null;
  if (failed !== null && whole)
    unsafe {
      fsh_rt_sqlite_restore(statement, idle);
    }
  unsafe {
    fsh_rt_sqlite_unlock(statement, 1);
  }
  unsafe {
    fsh_rt_sqlite_statement_release(statement);
  }
  if (failed !== null) throw failed;
}

type Step = "begin" | "commit" | "rollback";

// Begins or ends the transaction the statement was made in, as one job.
function step(
  db: i64,
  statement: i64,
  what: Step,
  _turn: Permit | null,
): void throws SqliteError {
  let code = unsafe { fsh_rt_sqlite_lock(statement) };
  if (code === 0) {
    if (what === "begin") code = unsafe { fsh_rt_sqlite_begin(statement) };
    else if (what === "commit")
      code = unsafe { fsh_rt_sqlite_commit(statement) };
    else code = unsafe { fsh_rt_sqlite_rollback(statement) };
  }
  const failed = code !== 0 ? failure(db, code) : null;
  unsafe {
    fsh_rt_sqlite_unlock(statement, 1);
  }
  unsafe {
    fsh_rt_sqlite_statement_release(statement);
  }
  if (failed !== null) throw failed;
}

function disconnect(db: i64): void {
  unsafe {
    fsh_rt_sqlite_close(db);
  }
  unsafe {
    fsh_rt_sqlite_release(db);
  }
}

function finalize(statement: i64): void {
  unsafe {
    fsh_rt_sqlite_finalize(statement);
  }
  unsafe {
    fsh_rt_sqlite_statement_release(statement);
  }
}

// Runs sql once, on a statement made for it that the job finalizes and frees.
async function once(
  db: i64,
  statement: i64,
  sql: string,
  params: SqlParams,
  wanted: i64,
  turn: Permit | null = null,
): Promise<Outcome> throws SqliteError {
  let traced = __traceQuery("sqlite", sql.clone());
  try {
    const out = await spawnBlocking(() =>
      work(db, statement, sql, params, wanted, turn),
    );
    __traceDone(traced, null);
    return out;
  } catch (e) {
    __traceDone(traced, e.message);
    throw e;
  }
}

// Runs every statement in sql, on a statement made for it that the job frees.
async function scripted(
  db: i64,
  statement: i64,
  sql: string,
  whole: boolean,
  turn: Permit | null,
): Promise<void> throws SqliteError {
  await spawnBlocking(() => script(db, statement, sql, whole, turn));
}

// SQLite reads a script up to a NUL, which would drop what follows unsaid.
function checked(sql: string): string throws SqliteError {
  if (sql.includes("\0"))
    throw new SqliteError("the SQL can't hold a NUL character", 1);
  return sql;
}

function made(db: i64): i64 {
  return unsafe { fsh_rt_sqlite_statement(db) };
}

// Runs a prepared statement again, the job holding a count of it while it runs. sql is its text,
// for its span.
async function again(
  db: i64,
  statement: i64,
  sql: string,
  params: SqlParams,
  wanted: i64,
): Promise<Outcome> throws SqliteError {
  unsafe {
    fsh_rt_sqlite_statement_retain(statement);
  }
  let traced = __traceQuery("sqlite", sql);
  try {
    const out = await spawnBlocking(() =>
      work(db, statement, null, params, wanted),
    );
    __traceDone(traced, null);
    return out;
  } catch (e) {
    __traceDone(traced, e.message);
    throw e;
  }
}

function rowsAs<T>(rows: Ref<string[]>): T[] throws RowError {
  let out: T[] = [];
  for (const json of rows) out.push(rowAs<T>(json));
  return out;
}

function rowAs<T>(json: Ref<string>): T throws RowError {
  try {
    return JSON.parse<T>(json);
  } catch (e) {
    throw new RowError(rowMessage(e.message, json));
  }
}

// What one step of an iteration read: up to 64 rows, and whether the statement is done.
type Chunk = { rows: string[]; done: boolean };

// One chunk of an iteration, on the blocking pool: the first, given sql, compiles the statement
// and binds params. The connection's lock is held only while stepping; between chunks the statement
// keeps its place, and once done, or failed, it is finalized. The job's count of the statement is
// released here, as work's is.
function chunk(
  db: i64,
  statement: i64,
  sql: string | null,
  params: Ref<SqlParams>,
): Chunk throws SqliteError {
  let out: Chunk = { rows: [], done: false };
  let code = unsafe { fsh_rt_sqlite_lock(statement) };
  if (code === 0 && sql !== null) {
    const text = terminated(sql);
    code = unsafe {
      fsh_rt_sqlite_prepare(statement, ptrOf(text[0]), (text.length as i64) - 1)
    };
  }
  let failed =
    code !== 0
      ? failure(db, code)
      : sql !== null
        ? bound(db, statement, params)
        : null;
  while (failed === null && !out.done && out.rows.length < 64) {
    const step = unsafe { fsh_rt_sqlite_step(statement) };
    if (step === 101) out.done = true;
    else if (step === 100)
      out.rows.push(unsafe { fromCString(fsh_rt_sqlite_row(statement)) });
    else failed = failure(db, step);
  }
  unsafe {
    fsh_rt_sqlite_unlock(statement, failed === null && !out.done ? 2 : 1);
  }
  unsafe {
    fsh_rt_sqlite_statement_release(statement);
  }
  if (failed !== null) throw failed;
  return out;
}

// An iteration's statement, released when the iteration ends or is dropped early: the last count
// finalizes it, ending its read of the database.
class Cursor {
  statement: i64;
  constructor(statement: i64) {
    this.statement = statement;
  }
  [Symbol.dispose](this: Mut<this>): void {
    unsafe {
      fsh_rt_sqlite_statement_release(this.statement);
    }
  }
}

// A JSON reading error put in terms of columns: "missing field 'x' at $" is column x missing,
// and "... at $.x" is about column x, which may be a null its field can't hold.
function rowMessage(message: string, json: string): string {
  if (message.startsWith("missing field ")) {
    const end = message.lastIndexOf(" at ");
    return (
      "the row has no column " +
      message.slice("missing field ".length as i64, end) +
      ", which the type reads"
    );
  }
  const at = message.indexOf(" at $.");
  if (at < 0) return "the row can't be read: " + message;
  const column = message.slice(at + 6);
  if (json.includes(JSON.stringify(column) + ":null"))
    return (
      "column '" +
      column +
      "' is null, which its field can't hold; type it 'T | null'"
    );
  return "column '" + column + "': " + message.slice(0, at);
}

// A connection to one database, running one statement at a time. Each call runs on the blocking
// pool, so a slow statement holds no worker. Clones share the connection, which closes when the
// last of them is dropped, or at close().
export class Database {
  private handle: i64;

  private constructor(handle: i64) {
    this.handle = handle;
  }

  // The database in the file at path, made when it isn't there unless readonly, or one in memory
  // for ":memory:".
  static async open(
    path: string,
    options: OpenOptions = {},
  ): Promise<Database> throws SqliteError {
    if (path.includes("\0"))
      throw new SqliteError("a database's path can't hold a NUL character", 14);
    const timeout = options.busyTimeout ?? 5000;
    if (timeout < 0)
      throw new SqliteError(
        "busyTimeout can't be negative; give 0 to fail at once on a lock",
        21,
      );
    const readonly = options.readonly === true;
    const wal = options.wal === true;
    const handle = unsafe { fsh_rt_sqlite_database() };
    const db = new Database(handle);
    unsafe {
      fsh_rt_sqlite_retain(handle);
    }
    await spawnBlocking(() => connect(handle, path, readonly, timeout, wal));
    return db;
  }

  // Runs every statement in sql in order, stopping at the first that fails; those before it stay
  // done, and rows any of them give are dropped.
  async exec(this: Ref<this>, sql: string): Promise<void> throws SqliteError {
    const text = checked(sql);
    await scripted(this.handle, made(this.handle), text, false, null);
  }

  // Runs a script that is one transaction, from its BEGIN to its COMMIT, and undoes it if any of
  // it fails. A BEGIN refused because another transaction is open leaves that one as it is.
  async __whole(
    this: Ref<this>,
    sql: string,
  ): Promise<void> throws SqliteError {
    const text = checked(sql);
    await scripted(this.handle, made(this.handle), text, true, null);
  }

  // The rows sql gives, each read by column name into a T.
  async query<T>(
    this: Ref<this>,
    sql: string,
    params: SqlParams = [],
  ): Promise<T[]> throws SqliteError | RowError {
    const out = await once(this.handle, made(this.handle), sql, params, -1);
    return rowsAs<T>(out.rows);
  }

  // The rows a query std:query compiled gives, typed by what it selected.
  async executeQuery<T>(
    this: Ref<this>,
    q: Ref<CompiledQuery<T>>,
  ): Promise<T[]> throws SqliteError | RowError {
    let params: SqlValue[] = [];
    for (const p of q.parameters) params.push(p.clone());
    return await this.query<T>(q.sql, params);
  }

  // The first row sql gives as a T, or null when it gives none.
  async queryOne<T>(
    this: Ref<this>,
    sql: string,
    params: SqlParams = [],
  ): Promise<T | null> throws SqliteError | RowError {
    const out = await once(this.handle, made(this.handle), sql, params, 1);
    let rows = rowsAs<T>(out.rows);
    return rows.pop();
  }

  // Runs sql for what it changes; rows it gives are dropped.
  async run(
    this: Ref<this>,
    sql: string,
    params: SqlParams = [],
  ): Promise<RunResult> throws SqliteError {
    const out = await once(this.handle, made(this.handle), sql, params, 0);
    return { changes: out.changes, lastInsertRowid: out.lastInsertRowid };
  }

  // Applies each migration the table fish_migrations doesn't record, made when it is missing, in
  // version order, each in a BEGIN IMMEDIATE transaction of its own that records it, and gives
  // the names applied. A migration that fails is rolled back, with its record, and thrown, its
  // message naming it; one another connection applied first is passed over.
  async migrate(
    this: Ref<this>,
    migrations: Ref<Migration[]>,
  ): Promise<string[]> throws SqliteError | RowError | MigrationError {
    const order = __migrationOrder(migrations);
    await this.exec(
      "CREATE TABLE IF NOT EXISTS fish_migrations (version INTEGER PRIMARY KEY, name TEXT NOT NULL, applied_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP)",
    );
    const recorded = await this.query<{ version: i64 }>(
      "SELECT version FROM fish_migrations",
    );
    let applied: string[] = [];
    for (const m of order) {
      if (recorded.some((r) => r.version === m.version)) continue;
      try {
        await this.__whole(__migrationScript("BEGIN IMMEDIATE", m));
        applied.push(m.name.clone());
      } catch (e) {
        const raced = await this.query<{ version: i64 }>(
          "SELECT version FROM fish_migrations WHERE version = ?",
          [m.version],
        );
        if (raced.length > 0) continue;
        throw new SqliteError(
          "the migration '" + m.name + "' failed: " + e.message,
          e.code,
        );
      }
    }
    return applied;
  }

  // std:db's Database, whose query, queryOne, execute and exec call these, the error as a value.
  dialect(): Dialect {
    return "sqlite";
  }

  async rowsJson(
    this: Ref<this>,
    sql: string,
    params: DbValue[],
  ): Promise<string[] | DatabaseError | IoError> {
    try {
      const out = await once(this.handle, made(this.handle), sql, params, -1);
      return out.rows;
    } catch (e) {
      return new DatabaseError(e.message, String(e.code));
    }
  }

  async changes(
    this: Ref<this>,
    sql: string,
    params: DbValue[],
  ): Promise<i64 | DatabaseError | IoError> {
    try {
      const out = await once(this.handle, made(this.handle), sql, params, 0);
      return out.changes;
    } catch (e) {
      return new DatabaseError(e.message, String(e.code));
    }
  }

  async script(
    this: Ref<this>,
    sql: string,
  ): Promise<DatabaseError | IoError | null> {
    try {
      await this.exec(sql);
      return null;
    } catch (e) {
      return new DatabaseError(e.message, String(e.code));
    }
  }

  // A transaction on this connection, begun now as a deferred one, so its first write takes the
  // database's write lock. A caller that stops waiting drops the Transaction made here first, so a
  // BEGIN that runs after it, or ran before, is undone.
  async begin(this: Ref<this>): Promise<Transaction> throws SqliteError {
    const db = this.handle;
    const id = unsafe { fsh_rt_sqlite_transaction() };
    const tx = new Transaction(this.clone(), new Connection(db, id));
    const statement = unsafe { fsh_rt_sqlite_statement_in(db, id) };
    await spawnBlocking(() => step(db, statement, "begin", null));
    unsafe {
      fsh_rt_sqlite_hand_over(id);
    }
    return tx;
  }

  // sql compiled once, to run many times with new parameters.
  async prepare(
    this: Ref<this>,
    sql: string,
  ): Promise<Statement> throws SqliteError {
    const db = this.handle;
    const statement = unsafe { fsh_rt_sqlite_statement(db) };
    const made = new Statement(new Prepared(db, statement), sql.clone());
    unsafe {
      fsh_rt_sqlite_statement_retain(statement);
    }
    await spawnBlocking(() => compile(db, statement, sql));
    return made;
  }

  // Closes the connection for every clone; a call on any of them after this throws.
  async close(this: Ref<this>): Promise<void> {
    const db = this.handle;
    unsafe {
      fsh_rt_sqlite_retain(db);
    }
    await spawnBlocking(() => disconnect(db));
  }

  clone(): Database {
    unsafe {
      fsh_rt_sqlite_retain(this.handle);
    }
    return new Database(this.handle);
  }

  [Symbol.dispose](this: Mut<this>): void {
    unsafe {
      fsh_rt_sqlite_release(this.handle);
    }
  }
}

// A connection's handle and a transaction's, which only begin can give a Transaction: a number
// passed for a handle would be read as an address.
class Connection {
  db: i64;
  transaction: i64;
  constructor(db: i64, transaction: i64) {
    this.db = db;
    this.transaction = transaction;
  }
}

// A savepoint's name, which goes into the SQL as it is, so only an identifier's letters are taken.
function savepointName(name: string): string throws TypeError {
  if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(name))
    throw new TypeError(
      "a savepoint's name is letters, digits and underscores, not starting with a digit, so '" +
        name +
        "' can't be one",
    );
  return name;
}

// Statements inside a transaction Database.begin began, until commit or rollback, after which a
// call throws. It runs on the Database's one connection, so a statement a clone of the Database
// runs meanwhile runs inside the transaction too. 'await using' one rolls it back at the end of
// its scope unless it was committed, and one dropped unfinished is rolled back as it drops. Its
// calls run one at a time, in the order they were made. One whose caller stops waiting once it has
// started still runs to its end, and the next waits for it, unless the transaction ends before the
// connection is free for it; one given up while calls before it are running never runs.
export class Transaction {
  private db: Database;
  private handle: i64;
  private id: i64;
  private turns: Semaphore;
  private open: boolean = true;

  constructor(db: Database, from: Connection) {
    this.db = db;
    this.handle = from.db;
    this.id = from.transaction;
    this.turns = new Semaphore(1);
  }

  // The rows sql gives, each read by column name into a T.
  async query<T>(
    this: Ref<this>,
    sql: string,
    params: SqlParams = [],
  ): Promise<T[]> throws SqliteError | RowError {
    const out = await this.once(sql, params, -1);
    return rowsAs<T>(out.rows);
  }

  // The first row sql gives as a T, or null when it gives none.
  async queryOne<T>(
    this: Ref<this>,
    sql: string,
    params: SqlParams = [],
  ): Promise<T | null> throws SqliteError | RowError {
    const out = await this.once(sql, params, 1);
    let rows = rowsAs<T>(out.rows);
    return rows.pop();
  }

  // Runs sql for what it changes; rows it gives are dropped.
  async run(
    this: Ref<this>,
    sql: string,
    params: SqlParams = [],
  ): Promise<RunResult> throws SqliteError {
    const out = await this.once(sql, params, 0);
    return { changes: out.changes, lastInsertRowid: out.lastInsertRowid };
  }

  // Runs every statement in sql in order, stopping at the first that fails.
  async exec(this: Ref<this>, sql: string): Promise<void> throws SqliteError {
    this.ongoing();
    const text = checked(sql);
    const turn = await this.turns.acquire();
    await scripted(this.handle, this.made(), text, false, turn);
  }

  // Marks a point rollbackTo can undo the transaction back to, keeping what came before it.
  async savepoint(
    this: Ref<this>,
    name: string,
  ): Promise<void> throws SqliteError | TypeError {
    await this.exec("SAVEPOINT " + savepointName(name));
  }

  // Undoes what ran since the savepoint, which stays.
  async rollbackTo(
    this: Ref<this>,
    name: string,
  ): Promise<void> throws SqliteError | TypeError {
    await this.exec("ROLLBACK TO SAVEPOINT " + savepointName(name));
  }

  // Forgets a savepoint and those after it, keeping what ran since.
  async release(
    this: Ref<this>,
    name: string,
  ): Promise<void> throws SqliteError | TypeError {
    await this.exec("RELEASE SAVEPOINT " + savepointName(name));
  }

  // Makes what the transaction did last. A COMMIT that fails, as one waiting too long for a lock
  // does, leaves the transaction open, to commit again or roll back.
  async commit(this: Mut<this>): Promise<void> throws SqliteError {
    this.ongoing();
    const turn = await this.turns.acquire();
    const db = this.handle;
    const statement = this.made();
    await spawnBlocking(() => step(db, statement, "commit", turn));
    this.open = false;
  }

  // Undoes everything the transaction did. It is undone before the connection runs anything else,
  // even when the caller stops waiting for it.
  async rollback(this: Mut<this>): Promise<void> throws SqliteError {
    this.ongoing();
    this.open = false;
    const db = this.handle;
    const statement = this.made();
    unsafe {
      fsh_rt_sqlite_forsake(this.id);
    }
    await spawnBlocking(() => step(db, statement, "rollback", null));
  }

  // What 'await using' a transaction awaits at the end of its scope: a rollback, unless it ended.
  async [Symbol.asyncDispose](this: Mut<this>): Promise<void> {
    if (!this.open) return;
    try {
      await this.rollback();
    } catch (_e) {}
  }

  // Never waits for the connection: a statement it is running rolls the transaction back as it ends.
  [Symbol.dispose](this: Mut<this>): void {
    if (this.open) {
      this.open = false;
      unsafe {
        fsh_rt_sqlite_abandon(this.handle, this.id);
      }
    }
    unsafe {
      fsh_rt_sqlite_transaction_release(this.id);
    }
  }

  private async once(
    this: Ref<this>,
    sql: string,
    params: SqlParams,
    wanted: i64,
  ): Promise<Outcome> throws SqliteError {
    this.ongoing();
    const turn = await this.turns.acquire();
    return await once(this.handle, this.made(), sql, params, wanted, turn);
  }

  private made(this: Ref<this>): i64 {
    return unsafe { fsh_rt_sqlite_statement_in(this.handle, this.id) };
  }

  private ongoing(this: Ref<this>): void throws SqliteError {
    if (!this.open)
      throw new SqliteError(
        "the transaction has ended; begin another with Database.begin",
        21,
      );
  }
}

// A statement compiled by prepare, run with all, get or run as often as wanted.
export class Statement {
  private db: i64;
  private handle: i64;
  private sql: string;

  constructor(from: Prepared, sql: string) {
    this.db = from.db;
    this.handle = from.statement;
    this.sql = sql;
  }

  // Every row the statement gives with params, each read by column name into a T.
  async all<T>(
    this: Ref<this>,
    params: SqlParams = [],
  ): Promise<T[]> throws SqliteError | RowError {
    const out = await again(this.db, this.handle, this.sql.clone(), params, -1);
    return rowsAs<T>(out.rows);
  }

  // The first row the statement gives with params as a T, or null when it gives none.
  async get<T>(
    this: Ref<this>,
    params: SqlParams = [],
  ): Promise<T | null> throws SqliteError | RowError {
    const out = await again(this.db, this.handle, this.sql.clone(), params, 1);
    let rows = rowsAs<T>(out.rows);
    return rows.pop();
  }

  // Runs the statement with params for what it changes; rows it gives are dropped.
  async run(
    this: Ref<this>,
    params: SqlParams = [],
  ): Promise<RunResult> throws SqliteError {
    const out = await again(this.db, this.handle, this.sql.clone(), params, 0);
    return { changes: out.changes, lastInsertRowid: out.lastInsertRowid };
  }

  // The rows the statement gives with params, each read into a T as it is stepped, 64 at a time on
  // the blocking pool, so a large result is never held whole. The iteration runs a statement of its
  // own compiled from the same SQL, so running this one meanwhile can't move its place; leaving it
  // early, as a break out of 'for await' does, finalizes it.
  async *iterate<T>(
    this: Ref<this>,
    params: SqlParams = [],
  ): AsyncGenerator<T> throws SqliteError | RowError {
    const db = this.db;
    let cursor = new Cursor(unsafe { fsh_rt_sqlite_statement(db) });
    const statement = cursor.statement;
    const sql = this.sql.clone();
    unsafe {
      fsh_rt_sqlite_statement_retain(statement);
    }
    let out = await spawnBlocking(() => chunk(db, statement, sql, params));
    while (true) {
      let rows = out.rows;
      rows.reverse();
      while (true) {
        const json = rows.pop();
        if (json === null) break;
        yield rowAs<T>(json);
      }
      if (out.done) break;
      unsafe {
        fsh_rt_sqlite_statement_retain(statement);
      }
      out = await spawnBlocking(() => chunk(db, statement, null, []));
    }
  }

  // Frees the compiled statement; a call on it after this throws.
  async close(this: Ref<this>): Promise<void> {
    const statement = this.handle;
    unsafe {
      fsh_rt_sqlite_statement_retain(statement);
    }
    await spawnBlocking(() => finalize(statement));
  }

  [Symbol.dispose](this: Mut<this>): void {
    unsafe {
      fsh_rt_sqlite_statement_release(this.handle);
    }
  }
}

const SQLITE_SCHEMA =
  "CREATE TABLE IF NOT EXISTS fish_jobs (id INTEGER PRIMARY KEY AUTOINCREMENT, queue TEXT NOT NULL, payload TEXT NOT NULL, state TEXT NOT NULL DEFAULT 'ready', attempts INTEGER NOT NULL DEFAULT 0, max_attempts INTEGER NOT NULL, run_at INTEGER NOT NULL, claim TEXT, last_error TEXT);\nCREATE INDEX IF NOT EXISTS fish_jobs_due ON fish_jobs (queue, run_at) WHERE state = 'ready';\nCREATE INDEX IF NOT EXISTS fish_jobs_claim ON fish_jobs (claim)";

function quoted(text: Ref<string>): string {
  return "'" + text.replaceAll("'", "''") + "'";
}

// The claim as one script: SQLite has no SKIP LOCKED, so the job is chosen and marked inside one
// BEGIN IMMEDIATE transaction, which holds the write lock from its start, and run as one exec, so
// no other task on the connection runs a statement inside it.
function claimScript(
  queue: Ref<string>,
  now: i64,
  lease: i64,
  claim: Ref<string>,
): string {
  const q = quoted(queue);
  return (
    "BEGIN IMMEDIATE;\nUPDATE fish_jobs SET state = 'dead', last_error = '" +
    __LEASE_LAPSED +
    "' WHERE queue = " +
    q +
    " AND state = 'ready' AND attempts >= max_attempts AND run_at <= " +
    String(now) +
    ";\nUPDATE fish_jobs SET attempts = attempts + 1, run_at = " +
    String(now + lease) +
    ", claim = " +
    quoted(claim) +
    " WHERE id = (SELECT id FROM fish_jobs WHERE queue = " +
    q +
    " AND state = 'ready' AND attempts < max_attempts AND run_at <= " +
    String(now) +
    " ORDER BY run_at, id LIMIT 1);\nCOMMIT"
  );
}

// A queue of jobs in the SQLite table fish_jobs. Connections in many processes may claim from it
// at once, taking turns at SQLite's write lock; each due job goes to one of them.
export class SqliteQueue {
  private db: Database;
  private options: QueueSettings;

  private constructor(db: Database, options: QueueSettings) {
    this.db = db;
    this.options = options;
  }

  // The queue in db, making fish_jobs when it is missing.
  static async open(
    db: Database,
    options: QueueOptions = {},
  ): Promise<SqliteQueue> throws SqliteError | TypeError {
    const s = __queueSettings(options);
    await db.exec(SQLITE_SCHEMA);
    return new SqliteQueue(db, s);
  }

  // Adds a job to queue and gives its id.
  async enqueue(
    this: Ref<this>,
    queue: string,
    payload: string,
    options: EnqueueOptions = {},
  ): Promise<i64> throws SqliteError | TypeError {
    const o = __jobSettings(options);
    const out = await this.db.run(
      "INSERT INTO fish_jobs (queue, payload, max_attempts, run_at) VALUES (?, ?, ?, ?)",
      [queue, payload, o.maxAttempts, Date.now() + o.delay],
    );
    return out.lastInsertRowid;
  }

  // The oldest due job of queue, claimed for the queue's lease, or null when none is due.
  async claim(
    this: Ref<this>,
    queue: string,
  ): Promise<Job | null> throws SqliteError | RowError {
    const claim = __claimToken();
    await this.db.__whole(
      claimScript(queue, Date.now(), this.options.lease, claim),
    );
    return await this.db.queryOne<Job>(
      "SELECT id, queue, payload, attempts, max_attempts AS maxAttempts FROM fish_jobs WHERE claim = ?",
      [claim],
    );
  }

  // Ends a job that ran. False when its lease ran out and another worker claimed it again.
  async complete(
    this: Ref<this>,
    job: Ref<Job>,
  ): Promise<boolean> throws SqliteError {
    const out = await this.db.run(
      "DELETE FROM fish_jobs WHERE id = ? AND attempts = ? AND state = 'ready'",
      [job.id, job.attempts],
    );
    return out.changes > 0;
  }

  // Retries a job that failed after the backoff, or once it has used its attempts moves it to the
  // dead letters, keeping error. False when its lease ran out and another worker claimed it again.
  async fail(
    this: Ref<this>,
    job: Ref<Job>,
    error: string,
  ): Promise<boolean> throws SqliteError {
    if (job.attempts >= job.maxAttempts) {
      const out = await this.db.run(
        "UPDATE fish_jobs SET state = 'dead', last_error = ? WHERE id = ? AND attempts = ? AND state = 'ready'",
        [error, job.id, job.attempts],
      );
      return out.changes > 0;
    }
    const due = Date.now() + __retryDelay(this.options.backoff, job.attempts);
    const out = await this.db.run(
      "UPDATE fish_jobs SET run_at = ?, last_error = ? WHERE id = ? AND attempts = ? AND state = 'ready'",
      [due, error, job.id, job.attempts],
    );
    return out.changes > 0;
  }

  // queue's dead letters, oldest first.
  async dead(
    this: Ref<this>,
    queue: string,
  ): Promise<DeadJob[]> throws SqliteError | RowError {
    return await this.db.query<DeadJob>(
      "SELECT id, queue, payload, attempts, coalesce(last_error, '') AS error FROM fish_jobs WHERE queue = ? AND state = 'dead' ORDER BY id",
      [queue],
    );
  }

  // Puts a dead letter back in its queue, due now with its attempts reset. False when id names
  // no dead job.
  async retry(this: Ref<this>, id: i64): Promise<boolean> throws SqliteError {
    const out = await this.db.run(
      "UPDATE fish_jobs SET state = 'ready', attempts = 0, run_at = ?, last_error = NULL WHERE id = ? AND state = 'dead'",
      [Date.now(), id],
    );
    return out.changes > 0;
  }
}

// What bun:sqlite's synchronous Database and Statement run on, called on the caller's thread.
export {
  connect as __connect,
  work as __work,
  compile as __compile,
  script as __script,
  disconnect as __disconnect,
  finalize as __finalize,
  rowsAs as __rowsAs,
};
