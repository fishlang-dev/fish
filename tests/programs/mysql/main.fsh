// expect: login shop to shop
// expect: MysqlError: 1045 28000 Access denied for user 'shop'@'localhost' (using password: YES)
// expect: TypeError: a MySQL URL starts with mysql://, not postgres:
// expect: TypeError: ssl-mode is 'DISABLED', 'REQUIRED' or 'VERIFY_IDENTITY', not 'PREFERRED'
// expect: TypeError: max, the pool's size, is a whole number of at least 1, not '0'
// expect: login native to no database
// expect: caching_sha2_password: f490e76f66d9d86665ce54d98c78d0acfe2fb0b08b423da807144873d30b312c
// expect: native: 1
// expect: login shop to shop
// expect: caching_sha2_password: f490e76f66d9d86665ce54d98c78d0acfe2fb0b08b423da807144873d30b312c
// expect: 1 pen's "best" null true 1.25 [ 1, 2 ] 2024-05-06 07:08:09.500000 3.50
// expect: 2 cup blue false -0.5 [] 1970-01-01 00:00:00 -1.00
// expect: none: true
// expect: fake params: LONGLONG 7 | VAR_STRING it's | NULL | TINY 1 | DOUBLE 2.5 | BLOB 00ff | VAR_STRING 1970-01-01 00:00:00.000
// expect: fake params: LONGLONG 2 | DOUBLE 2 | DOUBLE -3 | DOUBLE Infinity | DOUBLE -Infinity | DOUBLE NaN | LONGLONG 9007199254740993
// expect: inserted: 1 42
// expect: RowError: column 'name' is null, which its field can't hold; type it 'T | null'
// expect: malformed: the MySQL server sent a malformed packet
// expect: login shop to shop
// expect: caching_sha2_password: f490e76f66d9d86665ce54d98c78d0acfe2fb0b08b423da807144873d30b312c
// expect: MysqlError: 1062 23000 Duplicate entry '1' for key 'items.PRIMARY'
// expect: MysqlError: 1064 42000 You have an error in your SQL syntax near 'SELEC 1'
// expect: MysqlError: 1210 the statement takes 1 parameter, but 0 were given
// expect: fake: ROLLBACK
// expect: fake: a script of 3 statements
// expect: again: 2
// expect: fake: BEGIN
// expect: fake: SAVEPOINT one
// expect: fake: ROLLBACK TO SAVEPOINT one
// expect: fake: RELEASE SAVEPOINT one
// expect: fake: COMMIT
// expect: committed: 42
// expect: fake: BEGIN
// expect: fake: ROLLBACK
// expect: std:db: mysql 2
// expect: fake: SELECT too_long
// expect: IoError: the MySQL server sent a malformed packet
// expect: login shop to shop
// expect: caching_sha2_password: f490e76f66d9d86665ce54d98c78d0acfe2fb0b08b423da807144873d30b312c
// expect: closed: quit
// expect: IoError: the pool is closed; connect a new one with Pool.connect
// std:mysql against a small MySQL server in fake.fsh: caching_sha2_password and a switch to
// mysql_native_password, prepared statements whose values travel in binary apart from the SQL,
// binary rows read by column name into a type, the server's errors as MysqlError, a transaction a
// statement left open rolled back, Pool.begin's transactions with a savepoint, one rolled back at
// the end of an 'await using' scope, the pool as std:db's Database, a script of statements, and
// COM_QUIT when the pool closes.
import { Pool, MysqlError, RowError, SqlValue } from "std:mysql";
import { query, DatabaseError, RowError as DbRowError } from "std:db";
import { fakeMysql } from "./fake.fsh";

type Item = { id: i64; name: string; note: string | null; ok: boolean; score: f64; raw: u8[]; born: string; price: string };

const SELECT = "SELECT id, name, note, ok, score, raw, born, price FROM items WHERE id > ?";

async function attempt(url: string) {
  try {
    const _pool = await Pool.connect(url);
    console.log("connected");
  } catch (e) {
    if (e instanceof TypeError) console.log("TypeError:", e.message);
    else if (e instanceof MysqlError) console.log("MysqlError:", e.errno, e.sqlState, e.message);
    else console.log("other:", e.message);
  }
}

async function main(): Promise<void> throws IoError | AbortError | TypeError | MysqlError | RowError | DatabaseError | DbRowError {
  const quits = new Channel<string>(4);
  const port = await fakeMysql(quits.clone());
  const base = "127.0.0.1:" + String(port);
  await attempt("mysql://shop:nope@" + base + "/shop");
  await attempt("postgres://shop@" + base + "/shop");
  await attempt("mysql://shop@" + base + "/shop?ssl-mode=preferred");
  await attempt("mysql://shop@" + base + "/shop?max=0");
  const native = await Pool.connect("mysql://native:secret@" + base);
  const mugs = await native.execute(INSERT_NAME, ["mug"]);
  console.log("native:", mugs);
  const pool = await Pool.connect("mysql://shop:secret@" + base + "/shop?max=2");
  const items = await pool.query<Item>(SELECT, [0]);
  for (const i of items) console.log(i.id, i.name, i.note, i.ok, i.score, i.raw, i.born, i.price);
  const none = await pool.queryOne<Item>(SELECT, [5]);
  console.log("none:", none === null);
  const bytes: u8[] = [0, 255];
  const kinds: SqlValue[] = [7, "it's", null, true, 2.5, bytes, new Date(0)];
  await pool.execute("DO ?, ?, ?, ?, ?, ?, ?", kinds);
  const infinity: f64 = 1e300 * 1e300;
  const numbers: SqlValue[] = [2, 2.0, -3.0, infinity, -infinity, infinity - infinity, 9007199254740993];
  await pool.execute("DO ?, ?, ?, ?, ?, ?, ?", numbers);
  const inserted = await pool.run(INSERT_NAME, ["pen"]);
  console.log("inserted:", inserted.affectedRows, inserted.insertId);
  try {
    await pool.query<Item>(SELECT, [99]);
  } catch (e) {
    if (e instanceof RowError) console.log("RowError:", e.message);
  }
  try {
    await pool.query<Item>(SELECT, [98]);
  } catch (e) {
    console.log("malformed:", e.message);
  }
  for (const sql of ["INSERT INTO items (id) VALUES (?)", "SELEC 1"]) {
    try {
      await pool.execute(sql, [1]);
    } catch (e) {
      if (e instanceof MysqlError) console.log("MysqlError:", e.errno, e.sqlState, e.message);
    }
  }
  try {
    await pool.query<Item>(SELECT);
  } catch (e) {
    if (e instanceof MysqlError) console.log("MysqlError:", e.errno, e.message);
  }
  await pool.execute("START TRANSACTION");
  await pool.exec("CREATE TABLE t (id INT); INSERT INTO t VALUES (1); DROP TABLE t");
  const again = await pool.query<Item>(SELECT, [0]);
  console.log("again:", again.length);
  {
    let tx = await pool.begin();
    const added = await tx.run(INSERT_NAME, ["tray"]);
    await tx.savepoint("one");
    await tx.execute(INSERT_NAME, ["lid"]);
    await tx.rollbackTo("one");
    await tx.release("one");
    await tx.commit();
    console.log("committed:", added.insertId);
  }
  {
    await using tx = await pool.begin();
    await tx.execute(INSERT_NAME, ["box"]);
  }
  const portable = await query<Item>(pool, SELECT, [0]);
  console.log("std:db:", pool.dialect(), portable.length);
  try {
    await pool.exec("SELECT too_long");
  } catch (e) {
    console.log(e instanceof IoError ? "IoError: " + e.message : "other: " + e.message);
  }
  // Another connection for the pool to close, that one having broken.
  await pool.query<Item>(SELECT, [0]);
  await pool.close();
  const quit = await quits.receive();
  console.log("closed:", quit);
  try {
    await pool.execute(INSERT_NAME, ["cup"]);
  } catch (e) {
    console.log(e instanceof IoError ? "IoError: " + e.message : "other: " + e.message);
  }
}

const INSERT_NAME = "INSERT INTO items (name) VALUES (?)";
