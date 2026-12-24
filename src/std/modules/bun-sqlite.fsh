import {
  __compile,
  __connect,
  __disconnect,
  __finalize,
  __rowsAs,
  __script,
  __work,
  RowError,
  SqliteError,
  type RunResult,
  type SqlParams,
  type SqlValue,
} from "std:sqlite";

declare function access(path: Ptr<u8>, mode: i32): i32;
declare function fsh_rt_sqlite_database(): i64;
declare function fsh_rt_sqlite_retain(db: i64): void;
declare function fsh_rt_sqlite_release(db: i64): void;
declare function fsh_rt_sqlite_statement(db: i64): i64;
declare function fsh_rt_sqlite_statement_retain(statement: i64): void;
declare function fsh_rt_sqlite_statement_release(statement: i64): void;

export { SqliteError as SQLiteError, RowError };
export type { SqlValue };

// A value bound to a statement, or one object of values bound by name.
export type SQLQueryBindings = SqlValue | Record<string, SqlValue>;

// A row read with no type given: each column by name, as Bun gives an untyped row.
export type Row = Record<string, SqlValue>;

export type Changes = RunResult;

// Bun's options. strict and safeIntegers change nothing here: a named binding's key may be written
// with or without its $, : or @ either way, and an INTEGER is always read as an i64.
export type DatabaseOptions = {
  readonly?: boolean;
  create?: boolean;
  readwrite?: boolean;
  strict?: boolean;
  safeIntegers?: boolean;
};

// Whether a file is at path, asked of libc so as not to be one of fs's calls flagged as blocking:
// Bun's API blocks the caller throughout, by design.
function exists(path: string): boolean {
  let bytes = new TextEncoder().encode(path);
  bytes.push(0);
  return unsafe { access(ptrOf(bytes[0]), 0) } === 0;
}

// A statement's bindings as std:sqlite takes them: values in order, or one object's by name.
function paramsOf(bindings: SQLQueryBindings[]): SqlParams throws SqliteError {
  let values: SqlValue[] = [];
  for (const b of bindings) {
    if (
      b === null ||
      typeof b === "boolean" ||
      typeof b === "number" ||
      typeof b === "string" ||
      Array.isArray(b)
    ) {
      values.push(b.clone());
      continue;
    }
    if (bindings.length !== 1)
      throw new SqliteError(
        "named bindings are given as one object, not beside other values",
        25,
      );
    let named = new Map<string, SqlValue>();
    for (const [key, value] of Object.entries(b))
      named.set(/^[$:@]/.test(key) ? key.slice(1) : key, value.clone());
    return named;
  }
  return values;
}

// Runs every statement in sql in order, giving the last one's counts.
function script(db: i64, sql: string): Changes throws SqliteError {
  if (sql.includes("\0"))
    throw new SqliteError("the SQL can't hold a NUL character", 1);
  __script(db, unsafe { fsh_rt_sqlite_statement(db) }, sql);
  const out = __work(
    db,
    unsafe { fsh_rt_sqlite_statement(db) },
    "SELECT changes() AS changes, last_insert_rowid() AS lastInsertRowid",
    [],
    1,
  );
  try {
    let counts = __rowsAs<Changes>(out.rows);
    return counts.pop() ?? { changes: 0, lastInsertRowid: 0 };
  } catch (e) {
    throw new SqliteError(e.message, 1);
  }
}

// The handles a Statement is made from, which only this module can make: a number passed for a
// handle would be read as an address.
class Handles {
  db: i64;
  statement: i64;
  // A hidden field, so an object literal can't stand in for one.
  readonly #made: boolean = true;
  constructor(db: i64, statement: i64) {
    this.db = db;
    this.statement = statement;
  }
}

// A connection to one database, each call running on the caller's thread as Bun's do.
export class Database {
  readonly filename: string;
  private handle: i64;

  // The database in the file at filename, made when it isn't there unless readonly or create is
  // false, or one in memory for ":memory:" or no filename.
  constructor(
    filename: string = ":memory:",
    options: DatabaseOptions = {},
  ) throws SqliteError {
    if (filename.includes("\0"))
      throw new SqliteError("a database's path can't hold a NUL character", 14);
    const memory = filename === ":memory:" || filename === "";
    if (options.create === false && !memory && !exists(filename))
      throw new SqliteError("unable to open database file", 14);
    const handle = unsafe { fsh_rt_sqlite_database() };
    unsafe {
      fsh_rt_sqlite_retain(handle);
    }
    try {
      __connect(
        handle,
        memory ? ":memory:" : filename,
        options.readonly === true,
        0,
        false,
      );
    } catch (e) {
      unsafe {
        fsh_rt_sqlite_release(handle);
      }
      throw e;
    }
    this.handle = handle;
    this.filename = filename;
  }

  // sql compiled, to run with all, get, run or values. Bun caches it by its text; here each call
  // compiles it again, which gives the same statement.
  query<T = Row>(
    this: Ref<this>,
    sql: string,
  ): Statement<T> throws SqliteError {
    return this.prepare<T>(sql);
  }

  prepare<T = Row>(
    this: Ref<this>,
    sql: string,
  ): Statement<T> throws SqliteError {
    const db = this.handle;
    const statement = unsafe { fsh_rt_sqlite_statement(db) };
    const made = new Statement<T>(new Handles(db, statement), sql.clone());
    unsafe {
      fsh_rt_sqlite_statement_retain(statement);
    }
    __compile(db, statement, sql);
    return made;
  }

  // Runs sql with bindings for what it changes. With none, every statement in sql runs in order,
  // as a schema is written, and the counts are the last one's.
  run(
    this: Ref<this>,
    sql: string,
    ...bindings: SQLQueryBindings[]
  ): Changes throws SqliteError {
    const db = this.handle;
    if (bindings.length === 0) return script(db, sql);
    const params = paramsOf(bindings);
    const out = __work(
      db,
      unsafe { fsh_rt_sqlite_statement(db) },
      sql,
      params,
      0,
    );
    return { changes: out.changes, lastInsertRowid: out.lastInsertRowid };
  }

  exec(
    this: Ref<this>,
    sql: string,
    ...bindings: SQLQueryBindings[]
  ): Changes throws SqliteError {
    return this.run(sql, ...bindings);
  }

  // Closes the connection; a call after this throws.
  close(this: Ref<this>, _throwOnError: boolean = false): void {
    const db = this.handle;
    unsafe {
      fsh_rt_sqlite_retain(db);
    }
    __disconnect(db);
  }

  [Symbol.dispose](this: Mut<this>): void {
    unsafe {
      fsh_rt_sqlite_release(this.handle);
    }
  }
}

// A compiled statement, its rows read by column name into a T.
export class Statement<T = Row> {
  private db: i64;
  private handle: i64;
  private sql: string;

  constructor(from: Handles, sql: string) {
    this.db = from.db;
    this.handle = from.statement;
    this.sql = sql;
  }

  all(
    this: Ref<this>,
    ...bindings: SQLQueryBindings[]
  ): T[] throws SqliteError | RowError {
    const out = this.step(paramsOf(bindings), -1);
    return __rowsAs<T>(out);
  }

  // The first row, or null when there is none.
  get(
    this: Ref<this>,
    ...bindings: SQLQueryBindings[]
  ): T | null throws SqliteError | RowError {
    let rows = __rowsAs<T>(this.step(paramsOf(bindings), 1));
    return rows.pop();
  }

  run(
    this: Ref<this>,
    ...bindings: SQLQueryBindings[]
  ): Changes throws SqliteError {
    const params = paramsOf(bindings);
    unsafe {
      fsh_rt_sqlite_statement_retain(this.handle);
    }
    const out = __work(this.db, this.handle, null, params, 0);
    return { changes: out.changes, lastInsertRowid: out.lastInsertRowid };
  }

  // Each row's values in column order.
  values(
    this: Ref<this>,
    ...bindings: SQLQueryBindings[]
  ): SqlValue[][] throws SqliteError | RowError {
    let out: SqlValue[][] = [];
    for (const row of __rowsAs<Row>(this.step(paramsOf(bindings), -1)))
      out.push(Object.values(row));
    return out;
  }

  // Frees the compiled statement; a call on it after this throws.
  finalize(this: Ref<this>): void {
    unsafe {
      fsh_rt_sqlite_statement_retain(this.handle);
    }
    __finalize(this.handle);
  }

  toString(this: Ref<this>): string {
    return this.sql.clone();
  }

  private step(
    this: Ref<this>,
    params: SqlParams,
    wanted: i64,
  ): string[] throws SqliteError {
    unsafe {
      fsh_rt_sqlite_statement_retain(this.handle);
    }
    return __work(this.db, this.handle, null, params, wanted).rows;
  }

  [Symbol.dispose](this: Mut<this>): void {
    unsafe {
      fsh_rt_sqlite_statement_release(this.handle);
    }
  }
}
