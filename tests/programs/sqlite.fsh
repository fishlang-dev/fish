// The sqlite module over the system's SQLite, on databases in memory and in a temp directory.
// case: sqlite_typed_rows
// expect: 0 0
// expect: 1 1
// expect: 1 9007199254740993
// expect: 1 true 2.5 [ 0, 1, 255 ] null 1
// expect: 9007199254740993 "" 3 [] héllo 0
// expect: integer real real text blob null integer integer
// expect: Infinity -Infinity null 0.1
// Every parameter shape goes in and comes back by column name: a boolean as 0 or 1, bytes as a
// BLOB, an i64 past what an f64 holds whole, and text with what JSON escapes.
import { Database, RowError, SqliteError } from "sqlite";

type Item = { id: i64; name: string; price: f64; data: u8[]; note: string | null; live: i64 };
type Kinds = { a: string; b: string; c: string; d: string; e: string; f: string; g: string; h: string };

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  const made = await db.run("create table items (id integer primary key, name text not null, price real, data blob, note text, live integer)");
  console.log(made.changes, made.lastInsertRowid);
  const awkward = "tea \"green\"\\\n\tcha\u0001";
  const bytes: u8[] = [0, 1, 255];
  const first = await db.run("insert into items (name, price, data, note, live) values (?, ?, ?, ?, ?)", [awkward, 2.5, bytes.clone(), null, true]);
  console.log(first.changes, first.lastInsertRowid);
  const big: i64 = 9007199254740993;
  const second = await db.run("insert into items values (?, ?, ?, ?, ?, ?)", [big, "", 3, [], "héllo", false]);
  console.log(second.changes, second.lastInsertRowid);
  const rows = await db.query<Item>("select * from items order by id");
  console.log(rows[0].id, rows[0].name === awkward, rows[0].price, rows[0].data, rows[0].note, rows[0].live);
  console.log(rows[1].id, JSON.stringify(rows[1].name), rows[1].price, rows[1].data, rows[1].note, rows[1].live);
  const whole: f64 = 2.0;
  const k = await db.queryOne<Kinds>(
    "select typeof(?) as a, typeof(?) as b, typeof(?) as c, typeof(?) as d, typeof(?) as e, typeof(?) as f, typeof(?) as g, typeof(?) as h",
    [2, whole, 2.5, "x", bytes, null, true, big],
  );
  if (k !== null) console.log(k.a, k.b, k.c, k.d, k.e, k.f, k.g, k.h);
  const infinity: f64 = 1e300 * 1e300;
  const edges = await db.query<{ up: f64; down: f64; nan: f64 | null; tenth: f64 }>("select ? as up, ? as down, ? as nan, ? as tenth", [infinity, -infinity, infinity - infinity, 0.1]);
  console.log(edges[0].up, edges[0].down, edges[0].nan, edges[0].tenth);
}
// case: sqlite_query_one
// expect: { name: 'b' }
// expect: null
// expect: 3
// queryOne gives the first row, or null when there is none, and stops reading there.
import { Database, RowError, SqliteError } from "sqlite";

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await db.run("create table t (id integer primary key, name text)");
  const filled = await db.run("insert into t (name) values ('a'), ('b'), ('c')");
  const one = await db.queryOne<{ name: string }>("select name from t where id >= ? order by id", [2]);
  console.log(one);
  const none = await db.queryOne<{ name: string }>("select name from t where id = ?", [7]);
  console.log(none);
  console.log(filled.changes);
}
// case: sqlite_errors
// expect: SqliteError 1 near "selec": syntax error
// expect: SqliteError 1 no such table: nowhere
// expect: SqliteError 19 UNIQUE constraint failed: t.id
// expect: SqliteError 19 NOT NULL constraint failed: t.name
// expect: SqliteError 25 the statement takes 2 parameters, but 1 was given
// expect: SqliteError 25 the statement takes 1 parameter, but 0 were given
// expect: SqliteError 1 the SQL holds more than one statement; run each with a call of its own
// expect: SqliteError 1 the SQL holds more than one statement; run each with a call of its own
// expect: SqliteError 1 the SQL holds no statement
// expect: SqliteError 14 unable to open database file
// expect: SqliteError 14 a database's path can't hold a NUL character
// expect: 1
// What SQLite refuses is a SqliteError with its message and primary result code, and so is what
// the module refuses before SQLite would drop it unsaid: parameters that don't match the
// statement's, and SQL holding more than one statement. The connection goes on after each.
import { Database, SqliteError, SqlValue } from "sqlite";

async function attempt(db: Ref<Database>, sql: string, params: SqlValue[]): Promise<void> {
  try {
    await db.run(sql, params);
    console.log("ran");
  } catch (e) {
    console.log(e.name, e.code, e.message);
  }
}

async function opening(path: string): Promise<void> {
  try {
    const _db = await Database.open(path);
    console.log("opened");
  } catch (e) {
    console.log(e.name, e.code, e.message);
  }
}

async function main(): Promise<void> throws SqliteError {
  const db = await Database.open(":memory:");
  await db.run("create table t (id integer primary key, name text not null)");
  await db.run("insert into t values (1, 'a')");
  await attempt(db, "selec 1", []);
  await attempt(db, "select * from nowhere", []);
  await attempt(db, "insert into t values (1, 'again')", []);
  await attempt(db, "insert into t values (2, ?)", [null]);
  await attempt(db, "insert into t values (?, ?)", [2]);
  await attempt(db, "insert into t (name) values (?)", []);
  await attempt(db, "insert into t values (2, 'b'); insert into t values (3, 'c')", []);
  await attempt(db, "create table u (x); insert into u values (1)", []);
  await attempt(db, "  -- nothing to run\n", []);
  await opening("/nowhere/at/all/fish.db");
  await opening("a\0b");
  const left = await db.run("delete from t");
  console.log(left.changes);
}
// case: sqlite_row_errors
// expect: RowError column 'id': expected string
// expect: RowError column 'note' is null, which its field can't hold; type it 'T | null'
// expect: RowError the row has no column 'missing', which the type reads
// expect: RowError column 'data[0]': expected string
// expect: [ { id: 1, note: null } ]
// A row that doesn't fit the type asked for is a RowError naming the column.
import { Database, RowError, SqliteError } from "sqlite";

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await db.run("create table t (id integer primary key, note text, data blob)");
  const bytes: u8[] = [1, 2];
  await db.run("insert into t (data) values (?)", [bytes]);
  try {
    await db.query<{ id: string }>("select id from t");
  } catch (e) {
    console.log(e.name, e.message);
  }
  try {
    await db.query<{ note: string }>("select note from t");
  } catch (e) {
    console.log(e.name, e.message);
  }
  try {
    await db.queryOne<{ missing: string }>("select note from t");
  } catch (e) {
    console.log(e.name, e.message);
  }
  try {
    await db.query<{ data: string[] }>("select data from t");
  } catch (e) {
    console.log(e.name, e.message);
  }
  const rows = await db.query<{ id: i64; note: string | null }>("select id, note from t");
  console.log(rows);
}
// case: sqlite_param_types
// error: type 'i32' is not assignable to type 'boolean | number | i64 | null | string | u8[]'
// Parameters are i64, f64, boolean, string, bytes or null; a narrower integer is converted first.
import { Database, SqliteError } from "sqlite";

async function main(): Promise<void> throws SqliteError {
  const db = await Database.open(":memory:");
  const id: i32 = 3;
  await db.run("delete from t where id = ?", [id]);
}
// case: sqlite_statement_not_made_by_hand
// error: only a class can be constructed with 'new'
// A Statement comes from prepare alone: what it is made from isn't a program's to write.
import { Database, Statement } from "sqlite";

function main() {
  const s = new Statement(new Prepared(0, 0));
}
// case: sqlite_prepared
// expect: 1 1
// expect: 1 2
// expect: 1 3
// expect: 1 4
// expect: 1 5
// expect: 15 9 0
// expect: [ { label: 'row 4' }, { label: 'row 5' } ]
// expect: { label: 'row 1' }
// expect: null
// expect: 5
// One statement is compiled once and run again with new parameters: for what it changes, for
// every row, or for its first.
import { Database, RowError, SqliteError, Statement } from "sqlite";

async function total(sum: Ref<Statement>, least: i64): Promise<i64> throws SqliteError | RowError {
  const row = await sum.get<{ total: i64 | null }>([least]);
  if (row === null) return -1;
  return row.total ?? 0;
}

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await db.run("create table t (n integer, label text)");
  const insert = await db.prepare("insert into t (n, label) values (?, ?)");
  for (let i: i64 = 1; i <= 5; i++) {
    const r = await insert.run([i, "row " + String(i)]);
    console.log(r.changes, r.lastInsertRowid);
  }
  const sum = await db.prepare("select sum(n) as total from t where n >= ?");
  const all = await total(sum, 1);
  const top = await total(sum, 4);
  const past = await total(sum, 9);
  console.log(all, top, past);
  const labels = await db.prepare("select label from t where n > ? order by n");
  const some = await labels.all<{ label: string }>([3]);
  console.log(some);
  const first = await labels.get<{ label: string }>([0]);
  console.log(first);
  const none = await labels.get<{ label: string }>([5]);
  console.log(none);
  const emptied = await db.prepare("delete from t");
  const gone = await emptied.run();
  console.log(gone.changes);
}
// case: sqlite_close
// expect: SqliteError 21 the statement is closed; prepare it again
// expect: [ { n: 1 } ]
// expect: SqliteError 21 the database is closed; open it again with Database.open
// expect: SqliteError 21 the database is closed; open it again with Database.open
// expect: SqliteError 21 the database is closed; open it again with Database.open
// expect: SqliteError 21 the database is closed; open it again with Database.open
// close() may be called twice, on a statement and on a database, and what is closed throws when
// used. Closing a database closes it for its clones and its statements.
import { Database, RowError, SqliteError } from "sqlite";

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await db.run("create table t (n integer)");
  await db.run("insert into t values (1)");
  const read = await db.prepare("select n from t");
  const kept = await db.prepare("select n from t");
  await read.close();
  await read.close();
  try {
    await read.all<{ n: i64 }>();
  } catch (e) {
    if (e instanceof SqliteError) console.log(e.name, e.code, e.message);
  }
  const rows = await kept.all<{ n: i64 }>();
  console.log(rows);
  const other = db.clone();
  await db.close();
  await db.close();
  try {
    await db.run("insert into t values (2)");
  } catch (e) {
    console.log(e.name, e.code, e.message);
  }
  try {
    await other.query<{ n: i64 }>("select n from t");
  } catch (e) {
    if (e instanceof SqliteError) console.log(e.name, e.code, e.message);
  }
  try {
    await kept.all<{ n: i64 }>();
  } catch (e) {
    if (e instanceof SqliteError) console.log(e.name, e.code, e.message);
  }
  try {
    const _late = await other.prepare("select 1");
  } catch (e) {
    console.log(e.name, e.code, e.message);
  }
}
// case: sqlite_file_and_drop
// expect: wrote 2
// expect: [ { word: 'still' }, { word: 'here' } ]
// expect: [ { word: 'still' }, { word: 'here' }, { word: 'again' } ]
// expect: false
// Nothing here is closed by hand. The first connection holds its file's lock for as long as it
// is open, so the second reads the file only because dropping the first, its clone and its
// statement closed it; a statement may outlive its database, and 'using' ends a scope the same.
import { Database, RowError, SqliteError, Statement } from "sqlite";
import { existsSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

async function write(path: string): Promise<void> throws SqliteError {
  const db = await Database.open(path);
  const _shared = db.clone();
  await db.run("pragma locking_mode = exclusive");
  await db.run("create table kept (word text)");
  const insert = await db.prepare("insert into kept values (?)");
  await insert.run(["still"]);
  const last = await insert.run(["here"]);
  console.log("wrote", last.lastInsertRowid);
}

async function reader(path: string): Promise<Statement> throws SqliteError {
  const db = await Database.open(path);
  return await db.prepare("select word from kept order by rowid");
}

async function main(): Promise<void> throws SqliteError | RowError | IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-sqlite-"));
  const path = join(dir, "kept.db");
  await write(path);
  {
    const read = await reader(path);
    const words = await read.all<{ word: string }>();
    console.log(words);
  }
  {
    using db = await Database.open(path);
    await db.run("pragma locking_mode = exclusive");
    await db.run("insert into kept values ('again')");
  }
  const db = await Database.open(path);
  const words = await db.query<{ word: string }>("select word from kept order by rowid");
  console.log(words);
  rmSync(dir, { recursive: true });
  console.log(existsSync(path));
}
// case: sqlite_concurrent
// expect: 50 { n: 50, tasks: 50 }
// Fifty tasks each hold a clone of one Database: their statements run one at a time on the
// connection they share, and every insert lands.
import { Database, RowError, SqliteError } from "sqlite";

async function add(db: Database, task: i64): Promise<i64> {
  try {
    const r = await db.run("insert into hits (task) values (?)", [task]);
    return r.changes;
  } catch (e) {
    console.log("task", task, e.message);
    return 0;
  }
}

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await db.run("create table hits (task integer)");
  let tasks: JoinHandle<i64>[] = [];
  for (let i: i64 = 0; i < 50; i++) tasks.push(spawn(add(db.clone(), i)));
  let changed: i64 = 0;
  while (true) {
    const t = tasks.pop();
    if (t === null) break;
    const one = await t;
    changed += one;
  }
  const counted = await db.queryOne<{ n: i64; tasks: i64 }>("select count(*) as n, count(distinct task) as tasks from hits");
  console.log(changed, counted);
}
// case: sqlite_caller_stops_waiting
// expect: gave up
// expect: [ { n: 1 } ]
// A caller that stops waiting leaves its statement running to its end: the job holds the
// connection open under it, and the next statement takes its turn after.
import { Database, RowError, SqliteError } from "sqlite";

async function slow(db: Database): Promise<i64> {
  try {
    const row = await db.queryOne<{ n: i64 }>("with recursive c(x) as (select 1 union all select x + 1 from c where x < 3000000) select count(*) as n from c");
    return row === null ? 0 : row.n;
  } catch (e) {
    return -1;
  }
}

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  const raced = await Promise.race([slow(db.clone()), sleep(10)]);
  console.log(raced === null ? "gave up" : "finished first");
  const rows = await db.query<{ n: i64 }>("select 1 as n");
  console.log(rows);
}
// case: sqlite_open_options
// expect: SqliteError 14 unable to open database file
// expect: delete
// expect: 1
// expect: SqliteError 8 attempt to write a readonly database
// expect: wal
// expect: 2
// expect: SqliteError 21 busyTimeout can't be negative; give 0 to fail at once on a lock
// A read-only connection neither makes its file nor writes to it, wal switches the file's journal
// to a write-ahead log, and a negative timeout is refused before anything opens.
import { Database, OpenOptions, RowError, SqliteError } from "sqlite";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

async function opening(path: string, options: OpenOptions): Promise<void> {
  try {
    const _db = await Database.open(path, options);
    console.log("opened");
  } catch (e) {
    console.log(e.name, e.code, e.message);
  }
}

async function journal(db: Ref<Database>): Promise<void> throws SqliteError | RowError {
  const mode = await db.queryOne<{ journal_mode: string }>("pragma journal_mode");
  if (mode !== null) console.log(mode.journal_mode);
}

async function main(): Promise<void> throws SqliteError | RowError | IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-sqlite-"));
  const path = join(dir, "options.db");
  await opening(path, { readonly: true });
  {
    const db = await Database.open(path);
    await db.run("create table t (x integer)");
    await db.run("insert into t values (1)");
    await journal(db);
  }
  {
    const db = await Database.open(path, { readonly: true });
    const rows = await db.query<{ x: i64 }>("select x from t");
    console.log(rows.length);
    try {
      await db.run("insert into t values (2)");
    } catch (e) {
      console.log(e.name, e.code, e.message);
    }
  }
  {
    const db = await Database.open(path, { wal: true, busyTimeout: 100 });
    await journal(db);
    await db.run("insert into t values (2)");
    const rows = await db.query<{ x: i64 }>("select x from t");
    console.log(rows.length);
  }
  await opening(":memory:", { busyTimeout: -1 });
  rmSync(dir, { recursive: true });
}
// case: sqlite_exec
// expect: [ { x: 1 }, { x: 2 } ]
// expect: [ { y: 'one' } ]
// expect: SqliteError 1 no such table: nowhere
// expect: [ { n: 3 } ]
// expect: SqliteError 1 the SQL can't hold a NUL character
// expect: SqliteError 21 the database is closed; open it again with Database.open
// exec runs a whole script, dropping any rows, and stops at the first statement that fails with
// those before it kept.
import { Database, RowError, SqliteError } from "sqlite";

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await db.exec(`
    create table a (x integer);
    create table b (y text);
    insert into a values (1), (2);
    insert into b values ('one');
    select * from a; -- its rows are dropped
  `);
  await db.exec("");
  const a = await db.query<{ x: i64 }>("select x from a order by x");
  console.log(a);
  const b = await db.query<{ y: string }>("select y from b");
  console.log(b);
  try {
    await db.exec("insert into a values (3); insert into nowhere values (4); insert into a values (5)");
  } catch (e) {
    console.log(e.name, e.code, e.message);
  }
  const n = await db.query<{ n: i64 }>("select count(*) as n from a");
  console.log(n);
  try {
    await db.exec("select 1;\0 drop table a");
  } catch (e) {
    console.log(e.name, e.code, e.message);
  }
  await db.close();
  try {
    await db.exec("select 1");
  } catch (e) {
    console.log(e.name, e.code, e.message);
  }
}
// case: sqlite_iterate
// expect: 200 rows read whole meanwhile
// expect: 200 rows, sum 19900
// expect: 1 logged
// Rows come a chunk at a time across chunk boundaries, and the connection and the same Statement
// stay usable between them without moving the iteration's place.
import { Database, RowError, SqliteError } from "sqlite";

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await db.run("create table t (n integer)");
  await db.run("create table log (note text)");
  await db.run("insert into t (n) with recursive c(x) as (select 0 union all select x + 1 from c where x < 199) select x from c");
  const st = await db.prepare("select n from t order by n");
  let count: i64 = 0;
  let sum: i64 = 0;
  for await (const row of st.iterate<{ n: i64 }>()) {
    count += 1;
    sum += row.n;
    if (row.n === 100) {
      const whole = await st.all<{ n: i64 }>();
      console.log(whole.length, "rows read whole meanwhile");
      await db.run("insert into log (note) values (?)", ["at 100"]);
    }
  }
  console.log(count, "rows, sum", sum);
  const logged = await db.query<{ c: i64 }>("select count(*) as c from log");
  console.log(logged[0].c, "logged");
}
// case: sqlite_iterate_break
// expect: 0
// expect: 1
// expect: 2
// expect: dropped
// expect: 2 rows
// Leaving an iteration early finalizes its statement, so the table it read can be dropped, which
// SQLite refuses while a statement is still reading it.
import { Database, RowError, SqliteError } from "sqlite";

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await db.run("create table t (n integer)");
  await db.run("insert into t (n) with recursive c(x) as (select 0 union all select x + 1 from c where x < 199) select x from c");
  const st = await db.prepare("select n from t where n >= ? order by n");
  for await (const row of st.iterate<{ n: i64 }>([0])) {
    if (row.n === 3) break;
    console.log(row.n);
  }
  await db.run("drop table t");
  console.log("dropped");
  await db.run("create table t (n integer)");
  await db.run("insert into t (n) values (1), (2)");
  let seen: i64 = 0;
  for await (const _row of st.iterate<{ n: i64 }>([0])) seen += 1;
  console.log(seen, "rows");
}
// case: sqlite_iterate_row_error
// expect: a
// expect: RowError column 'name' is null, which its field can't hold; type it 'T | null'
// A row that doesn't fit stops the iteration with a RowError where it is read.
import { Database, RowError, SqliteError } from "sqlite";

async function main(): Promise<void> throws SqliteError {
  const db = await Database.open(":memory:");
  await db.run("create table t (id integer primary key, name text)");
  await db.run("insert into t (name) values ('a'), (null), ('c')");
  const st = await db.prepare("select name from t order by id");
  try {
    for await (const row of st.iterate<{ name: string }>()) console.log(row.name);
  } catch (e) {
    if (e instanceof RowError) console.log(e.name, e.message);
    else console.log("sqlite", e.message);
  }
}
// case: sqlite_named_params
// expect: 1 1
// expect: 1 2
// expect: [ { name: 'tea', price: 2.5 } ]
// expect: { name: 'cake', price: 4 }
// expect: 2
// expect: tea cake
// expect: 1
// :name, $name and @name parameters take their values from a Map keyed by the name, in every call
// that takes parameters, a name written twice binding both places.
import { Database, RowError, SqliteError, type SqlValue } from "sqlite";

type Item = { name: string; price: f64 };

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await db.run("create table items (id integer primary key, name text, price real)");
  const insert = await db.prepare("insert into items (name, price) values (:name, $price)");
  const tea = await insert.run(new Map<string, SqlValue>([["name", "tea"], ["price", 2.5]]));
  console.log(tea.changes, tea.lastInsertRowid);
  const cake = await db.run("insert into items (name, price) values (@name, :price)", new Map<string, SqlValue>([["price", 4.0], ["name", "cake"]]));
  console.log(cake.changes, cake.lastInsertRowid);
  const cheap = await db.query<Item>("select name, price from items where price < :most", new Map<string, SqlValue>([["most", 3.0]]));
  console.log(cheap);
  const one = await db.queryOne<Item>("select name, price from items where name = :name", new Map<string, SqlValue>([["name", "cake"]]));
  console.log(one);
  const both = await db.prepare("select name from items where price >= :least or name = :least order by id");
  const all = await both.all<{ name: string }>(new Map<string, SqlValue>([["least", 0]]));
  console.log(all.length);
  let names: string[] = [];
  for await (const row of both.iterate<{ name: string }>(new Map<string, SqlValue>([["least", 0]]))) names.push(row.name);
  console.log(names.join(" "));
  const got = await both.get<{ name: string }>(new Map<string, SqlValue>([["least", 3]]));
  if (got !== null) console.log(got.name === "cake" ? 1 : 0);
}
// case: sqlite_named_params_refused
// expect: 25 no value is given for the statement's parameter :price; the Map needs the key 'price'
// expect: 25 the statement has no parameter named 'colour'; a Map's keys are the names written after ':', '$' or '@'
// expect: 25 parameter 1 has no name for a Map to give it a value by; write it as :name or $name, or pass the values in an array
// expect: 0
// A Map must give every named parameter a value and nothing else, and can't fill a ? parameter.
import { Database, RowError, SqliteError, type SqlValue } from "sqlite";

async function attempt(db: Ref<Database>, sql: string, params: Map<string, SqlValue>): Promise<void> {
  try {
    await db.run(sql, params);
  } catch (e) {
    console.log(e.code, e.message);
  }
}

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await db.run("create table items (name text, price real)");
  await attempt(db, "insert into items values (:name, :price)", new Map<string, SqlValue>([["name", "tea"]]));
  await attempt(db, "insert into items values (:name, 1)", new Map<string, SqlValue>([["name", "tea"], ["colour", "green"]]));
  await attempt(db, "insert into items values (?, 1)", new Map<string, SqlValue>([["name", "tea"]]));
  const left = await db.query<{ c: i64 }>("select count(*) as c from items");
  console.log(left[0].c);
}
// case: sqlite_transactions
// expect: rolled back after: stopped
// expect: TypeError: a savepoint's name is letters, digits and underscores, not starting with a digit, so 'a; DROP TABLE t' can't be one
// expect: after commit: the transaction has ended; begin another with Database.begin
// expect: inside: 1
// expect: [ 1, 3, 5 ]
// Database.begin's transactions: commit makes them last, a throw out of an 'await using' scope
// rolls one back, a savepoint undoes part of one, and one dropped unfinished is rolled back as it
// drops, so the next statement runs outside it.
import { Database, SqliteError, RowError } from "std:sqlite";

async function main(): Promise<void> throws SqliteError | RowError | TypeError {
  const db = await Database.open(":memory:");
  await db.exec("CREATE TABLE t (n INTEGER)");
  {
    await using tx = await db.begin();
    await tx.run("INSERT INTO t VALUES (?)", [1]);
    await tx.commit();
  }
  try {
    await using tx = await db.begin();
    await tx.run("INSERT INTO t VALUES (?)", [2]);
    throw new TypeError("stopped");
  } catch (e) {
    console.log("rolled back after:", e.message);
  }
  {
    await using tx = await db.begin();
    await tx.run("INSERT INTO t VALUES (?)", [3]);
    await tx.savepoint("a");
    await tx.run("INSERT INTO t VALUES (?)", [4]);
    await tx.rollbackTo("a");
    await tx.release("a");
    try {
      await tx.savepoint("a; DROP TABLE t");
    } catch (e) {
      if (e instanceof TypeError) console.log("TypeError:", e.message);
    }
    await tx.commit();
    try {
      await tx.run("INSERT INTO t VALUES (?)", [9]);
    } catch (e) {
      console.log("after commit:", e.message);
    }
  }
  {
    const tx = await db.begin();
    await tx.run("INSERT INTO t VALUES (?)", [6]);
    const inside = await tx.query<{ n: i64 }>("SELECT n FROM t WHERE n = 6");
    console.log("inside:", inside.length);
  }
  await db.run("INSERT INTO t VALUES (?)", [5]);
  const rows = await db.query<{ n: i64 }>("SELECT n FROM t ORDER BY n");
  console.log(rows.map((r) => r.n));
}
// case: sqlite_statement_from_a_literal
// error: property 'turns' is missing
import { Statement } from "std:sqlite";
function main(): void {
  new Statement({ db: 4096, statement: 4096 }, "SELECT 1");
}
// case: sqlite_transaction_from_a_literal
// error: property 'turn' is missing
import { Database, SqliteError, Transaction } from "std:sqlite";
async function main(): Promise<void> throws SqliteError {
  new Transaction(await Database.open(":memory:"), { db: 0, transaction: 7 });
}
// case: sqlite_database_from_a_number
// error: the constructor of class 'Database' is private, so only code inside 'Database' can call it
import { Database } from "std:sqlite";
function main(): void {
  new Database(4096);
}
// case: sqlite_database_extended
// error: can't extend 'Database': its constructor is private, so only code inside 'Database' may
import { Database } from "std:sqlite";
class Mine extends Database { constructor() { super(4096); } }
function main(): void {
  new Mine();
}
// case: sqlite_numbers_as_held_release
// mode: release
// expect: integer real real null integer
// A parameter goes as the number it holds: an f64 of a whole value stays a REAL, though 2 and 2.0
// are equal.
import { Database, RowError, SqliteError } from "sqlite";

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  const infinity: f64 = 1e300 * 1e300;
  const k = await db.queryOne<{ a: string; b: string; c: string; d: string; e: string }>(
    "select typeof(?) as a, typeof(?) as b, typeof(?) as c, typeof(?) as d, typeof(?) as e",
    [2, 2.0, -infinity, infinity - infinity, 9007199254740993],
  );
  if (k !== null) console.log(k.a, k.b, k.c, k.d, k.e);
}
// case: sqlite_prepared_errors_and_i64_bounds
// expect: prepare syntax: SqliteError 1
// expect: prepare empty: SqliteError
// expect: prepare multi: SqliteError
// expect: constraint: SqliteError 19
// expect: reused: 1
// expect: all RowError: RowError
// expect: get RowError: RowError
// expect: bounds: -9223372036854775808 9223372036854775807
// Prepared statement error paths (syntax, empty, multi-statement), reuse after a constraint
// failure, RowError from Statement.all and Statement.get, and i64 min/max round-trip.
import { Database, RowError, SqliteError } from "sqlite";

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  try {
    const _s = await db.prepare("select from where");
    console.log("syntax ok");
  } catch (e) {
    console.log("prepare syntax:", e.name, e.code);
  }
  try {
    const _s = await db.prepare("");
    console.log("empty ok");
  } catch (e) {
    console.log("prepare empty:", e.name);
  }
  try {
    const _s = await db.prepare("select 1; select 2");
    console.log("multi ok");
  } catch (e) {
    console.log("prepare multi:", e.name);
  }
  await db.run("create table uniq (id integer primary key, v text)");
  const ins = await db.prepare("insert into uniq (id, v) values (?, ?)");
  await ins.run([1, "one"]);
  try {
    await ins.run([1, "dup"]);
  } catch (e) {
    console.log("constraint:", e.name, e.code);
  }
  const ok = await ins.run([2, "two"]);
  console.log("reused:", ok.changes);
  const bad = await db.prepare("select v as id from uniq where id = ?");
  try {
    await bad.all<{ id: i64 }>([1]);
  } catch (e) {
    if (e instanceof RowError) console.log("all RowError:", e.name);
  }
  try {
    await bad.get<{ id: i64 }>([1]);
  } catch (e) {
    if (e instanceof RowError) console.log("get RowError:", e.name);
  }
  const minVal: i64 = -9223372036854775807 - 1;
  const maxVal: i64 = 9223372036854775807;
  const bIns = await db.prepare("insert into uniq (id, v) values (?, ?)");
  await bIns.run([minVal, "min"]);
  await bIns.run([maxVal, "max"]);
  const bSel = await db.prepare("select id from uniq where v = ?");
  const lo = await bSel.get<{ id: i64 }>(["min"]);
  const hi = await bSel.get<{ id: i64 }>(["max"]);
  console.log("bounds:", lo === null ? 0 : lo.id, hi === null ? 0 : hi.id);
}
