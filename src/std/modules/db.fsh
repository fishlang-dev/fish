// A database whichever of std's drivers it is, for code that runs on any of them: std:postgres's
// Pool, std:mysql's Pool and std:sqlite's Database each are one. SQL written for it takes ?
// placeholders, which std:postgres numbers $1, $2 and on. Its methods give their error as a value,
// since an interface's async method can't declare what it throws; query, queryOne, execute and
// exec here throw it.

// A value a ? can take on every driver.
export type DbValue = null | boolean | i64 | f64 | string | u8[];

// Which SQL the database speaks.
export type Dialect = "postgres" | "mysql" | "sqlite";

// What the database said went wrong: its message, and its code as text: SQLSTATE's five characters
// for Postgres and MySQL, SQLite's primary result code, as 19 for a constraint.
export class DatabaseError extends Error {
  code: string;
  constructor(message: string, code: string) {
    super(message);
    this.name = "DatabaseError";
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

export interface Database {
  dialect(): Dialect;
  // The rows sql gives, each as a JSON object of its columns by name.
  rowsJson(
    sql: string,
    params: DbValue[],
  ): Promise<string[] | DatabaseError | IoError>;
  // How many rows sql inserted, updated or deleted.
  changes(
    sql: string,
    params: DbValue[],
  ): Promise<i64 | DatabaseError | IoError>;
  // Runs every statement in sql in order, stopping at the first that fails.
  script(sql: string): Promise<DatabaseError | IoError | null>;
}

// The rows sql gives, each read by column name into a T.
export async function query<T>(
  db: Ref<Database>,
  sql: string,
  params: DbValue[] = [],
): Promise<T[]> throws DatabaseError | IoError | RowError {
  const got = await db.rowsJson(sql, params);
  if (got instanceof DatabaseError) throw got;
  if (got instanceof IoError) throw got;
  let rows: T[] = [];
  for (const json of got) {
    try {
      rows.push(JSON.parse<T>(json));
    } catch (e) {
      throw new RowError(rowMessage(e.message, json));
    }
  }
  return rows;
}

// The first row sql gives as a T, or null when it gives none.
export async function queryOne<T>(
  db: Ref<Database>,
  sql: string,
  params: DbValue[] = [],
): Promise<T | null> throws DatabaseError | IoError | RowError {
  let rows = await query<T>(db, sql, params);
  let first = rows.splice(0, 1);
  return first.pop();
}

// How many rows sql inserted, updated or deleted.
export async function execute(
  db: Ref<Database>,
  sql: string,
  params: DbValue[] = [],
): Promise<i64> throws DatabaseError | IoError {
  const got = await db.changes(sql, params);
  if (got instanceof DatabaseError) throw got;
  if (got instanceof IoError) throw got;
  return got;
}

// Runs every statement in sql in order, stopping at the first that fails.
export async function exec(
  db: Ref<Database>,
  sql: string,
): Promise<void> throws DatabaseError | IoError {
  const failed = await db.script(sql);
  if (failed instanceof DatabaseError) throw failed;
  if (failed instanceof IoError) throw failed;
}

// sql with each ? outside a quoted string or name numbered as Postgres reads its parameters.
export function __numbered(sql: Ref<string>): string {
  let out = "";
  let n: i64 = 0;
  let quote = "";
  for (const c of sql) {
    if (quote.length > 0) {
      if (c === quote) quote = "";
    } else if (c === "'" || c === '"') quote = c;
    else if (c === "?") {
      n += 1;
      out += "$" + String(n);
      continue;
    }
    out += c;
  }
  return out;
}

// A JSON reading error put in terms of columns: "missing field 'x' at $" is column x missing,
// and "... at $.x" is about column x, which may be a null its field can't hold.
function rowMessage(message: string, json: Ref<string>): string {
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
