// case: bun_sqlite_statements
// expect: { changes: 0, lastInsertRowid: 0 }
// expect: { changes: 1, lastInsertRowid: 1 }
// expect: { changes: 1, lastInsertRowid: 2 }
// expect: { changes: 1, lastInsertRowid: 3 }
// expect: [
// expect:   { age: 3, id: 1, name: 'Tom' },
// expect:   { age: null, id: 2, name: 'Kit' },
// expect:   { age: 9, id: 3, name: 'Ada' }
// expect: ]
// expect: null
// expect: { name: 'Tom', age: 3 }
// expect: [ [ 1, 'Tom' ], [ 2, 'Kit' ], [ 3, 'Ada' ] ]
// expect: { n: 3 }
// expect: SqliteError 1 near "SELEC": syntax error
// expect: SELECT 1 AS one
// expect: the statement is closed; prepare it again
// Bun's synchronous API: a script of statements run with no bindings, a statement prepared once and
// run many times, rows typed through query<T> or read as an object of columns, and values in order.
import { Database, RowError, SQLiteError } from "bun:sqlite";

type Cat = { id: i64; name: string; age: i64 | null };

function main(): void throws SQLiteError | RowError {
  const db = new Database();
  console.log(db.run("CREATE TABLE cats (id INTEGER PRIMARY KEY, name TEXT NOT NULL, age INTEGER); CREATE INDEX cats_name ON cats (name)"));
  const insert = db.prepare("INSERT INTO cats (name, age) VALUES (?, ?)");
  console.log(insert.run("Tom", 3));
  console.log(insert.run("Kit", null));
  console.log(db.exec("INSERT INTO cats (name, age) VALUES (?, ?)", "Ada", 9));
  console.log(db.query<Cat>("SELECT * FROM cats ORDER BY id").all());
  console.log(db.query<Cat>("SELECT * FROM cats WHERE id = ?").get(99));
  console.log(db.query("SELECT name, age FROM cats WHERE id = ?1").get(1));
  console.log(db.query("SELECT id, name FROM cats ORDER BY id").values());
  console.log(db.query<{ n: i64 }>("SELECT count(*) AS n FROM cats").get());
  try {
    db.run("SELEC 1");
  } catch (e) {
    console.log(e.name, e.code, e.message);
  }
  const s = db.prepare("SELECT 1 AS one");
  console.log(s.toString());
  s.finalize();
  try {
    s.all();
  } catch (e) {
    console.log(e.message);
  }
  db.close();
}
// case: bun_sqlite_named_bindings
// expect: { age: null, id: 2, name: 'Kit' }
// expect: { age: 3, id: 1, name: 'Tom' }
// expect: the statement takes 1 parameter, but 2 were given
// One object binds by name, its keys written with their $, : or @ or without.
import { Database, RowError, SQLiteError } from "bun:sqlite";

type Cat = { id: i64; name: string; age: i64 | null };

function main(): void throws SQLiteError | RowError {
  const db = new Database(":memory:");
  db.run("CREATE TABLE cats (id INTEGER PRIMARY KEY, name TEXT NOT NULL, age INTEGER)");
  db.run("INSERT INTO cats (name, age) VALUES ($name, $age)", { $name: "Tom", $age: 3 });
  db.run("INSERT INTO cats (name, age) VALUES (:name, :age)", { name: "Kit", age: null });
  console.log(db.query<Cat>("SELECT * FROM cats WHERE name = $name").get({ $name: "Kit" }));
  console.log(db.query<Cat>("SELECT * FROM cats WHERE id = @id").get({ "@id": 1 }));
  try {
    db.query("SELECT ?").all(1, 2);
  } catch (e) {
    console.log(e.message);
  }
}
// case: bun_sqlite_file_options
// expect: { changes: 1, lastInsertRowid: 1 }
// expect: [ { x: 5 } ]
// expect: attempt to write a readonly database
// expect: unable to open database file
// A file made when it isn't there, opened again read-only, and create: false refusing a missing one.
import { Database, RowError, SQLiteError } from "bun:sqlite";
import { rmSync } from "fs";

function main(): void throws SQLiteError | RowError | IoError {
  const dir = process.env.TMPDIR ?? "/tmp";
  const path = dir + "/fish-bun-sqlite-" + String(process.pid) + ".db";
  {
    const db = new Database(path);
    db.exec("CREATE TABLE t (x INTEGER)");
    console.log(db.exec("INSERT INTO t VALUES (?)", 5));
    db.close();
  }
  const ro = new Database(path, { readonly: true, create: false });
  console.log(ro.query<{ x: i64 }>("SELECT x FROM t").all());
  try {
    ro.run("INSERT INTO t VALUES (1)");
  } catch (e) {
    console.log(e.message);
  }
  ro.close();
  rmSync(path, { force: true });
  try {
    new Database(path + ".missing", { create: false });
  } catch (e) {
    console.log(e.message);
  }
}
// case: bun_sqlite_not_std
// error: std has no module named 'bun:sqlite'
import { Database } from "std:bun:sqlite";

function main() {
  console.log(new Database());
}
// case: bun_sqlite_handles_not_made_by_hand
// error: an object literal can't build 'Handles' because '#made' is private
// What a Statement is made from is read as addresses, so only the module can make it.
import { Statement } from "bun:sqlite";

function main() {
  console.log(new Statement({ db: 4096, statement: 4096 }, "select 1").run());
}
