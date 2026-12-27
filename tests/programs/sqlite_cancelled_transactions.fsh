// A transaction whose caller stopped waiting part way: it ends whole, and never takes in or lets
// out another statement.
// case: sqlite_cancelled_begin
// expect: gave up
// expect: 1 row on disk
// expect: 2 rows on disk
// A begin() whose caller has gone leaves no transaction open: what runs next is on disk at once,
// and another transaction can begin. The slow query gives the BEGIN time to run before them.
import { Database, RowError, SqliteError } from "std:sqlite";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const SLOW =
  "with recursive c(x) as (select 1 union all select x + 1 from c where x < 1000000) select count(*) as n from c";

async function now(): Promise<boolean> {
  return true;
}

async function main(): Promise<void> throws SqliteError | RowError | IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-sqlite-"));
  const path = join(dir, "t.db");
  const db = await Database.open(path);
  const other = await Database.open(path);
  await db.exec("create table t (n integer)");
  const raced = await Promise.race([db.begin(), now()]);
  console.log(raced === true ? "gave up" : "began");
  await db.query<{ n: i64 }>(SLOW);
  await db.run("insert into t values (1)");
  const one = await other.query<{ n: i64 }>("select n from t");
  console.log(one.length, "row on disk");
  let tx = await db.begin();
  await tx.run("insert into t values (2)");
  await tx.commit();
  const two = await other.query<{ n: i64 }>("select n from t");
  console.log(two.length, "rows on disk");
  rmSync(dir, { recursive: true });
}
// case: sqlite_begin_cancelled_behind_a_statement
// expect: gave up
// expect: [ { n: 1 }, { n: 2 }, { n: 3 } ]
// A begin() given up while another statement holds the connection, here one waiting for the lock of
// a second connection, never opens its transaction.
import { Database, RowError, SqliteError } from "std:sqlite";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

async function add(db: Database, n: i64): Promise<void> {
  try {
    await db.run("insert into t values (?)", [n]);
  } catch (e) {
    console.log(e.message);
  }
}

async function main(): Promise<void> throws SqliteError | RowError | IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-sqlite-"));
  const path = join(dir, "t.db");
  const db = await Database.open(path, { wal: true, busyTimeout: 60000 });
  const other = await Database.open(path);
  await db.exec("create table t (n integer)");
  let holder = await other.begin();
  await holder.run("insert into t values (1)");
  const waiting = spawn(add(db.clone(), 2));
  await sleep(100);
  const raced = await Promise.race([db.begin(), sleep(100)]);
  console.log(raced === null ? "gave up" : "began");
  await holder.commit();
  await waiting;
  await sleep(20);
  await add(db.clone(), 3);
  const rows = await other.query<{ n: i64 }>("select n from t order by n");
  console.log(rows);
  rmSync(dir, { recursive: true });
}
// case: sqlite_drop_before_queued_insert
// expect: []
// An insert whose caller has gone, still waiting to run as its transaction is dropped, is undone
// with it rather than committed alone after the rollback.
import { Database, RowError, SqliteError } from "std:sqlite";

async function now(): Promise<boolean> {
  return true;
}

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await db.exec("create table t (n integer)");
  for (let i: i64 = 0; i < 50; i++) {
    const tx = await db.begin();
    await Promise.race([tx.run("insert into t values (?)", [i]), now()]);
  }
  const rows = await db.query<{ n: i64 }>("select n from t");
  console.log(rows);
}
// case: sqlite_cancelled_rollback
// expect: 0 rows missing
// The connection's next statement runs outside a transaction whose rollback nobody waited for.
import { Database, RowError, SqliteError } from "std:sqlite";

async function now(): Promise<boolean> {
  return true;
}

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await db.exec("create table t (n integer)");
  const insert = "insert into t values (1)";
  for (let i = 0; i < 1000; i++) {
    let tx = await db.begin();
    await Promise.race([tx.rollback(), now()]);
    await Promise.all([
      db.run(insert),
      db.run(insert),
      db.run(insert),
      db.run(insert),
    ]);
  }
  await db.query<{ n: i64 }>("select 1 as n");
  const rows = await db.query<{ n: i64 }>("select n from t");
  console.log(4000 - rows.length, "rows missing");
}
// case: sqlite_transaction_keeps_order
// expect: 0 undone inserts kept
// expect: 0 inserts missing
// A transaction's calls run in the order they were made, though nobody waited for the one before:
// what a savepoint's rollback follows is undone, and what a commit follows is committed.
import { Database, RowError, SqliteError } from "std:sqlite";

async function now(): Promise<boolean> {
  return true;
}

async function main(): Promise<void> throws SqliteError | RowError | TypeError {
  const db = await Database.open(":memory:");
  await db.exec(
    "create table undone (n integer); create table kept (n integer)",
  );
  const undo = "insert into undone values (1)";
  const keep = "insert into kept values (1)";
  for (let i = 0; i < 300; i++) {
    let tx = await db.begin();
    await tx.savepoint("a");
    for (let k = 0; k < 8; k++) await Promise.race([tx.run(undo), now()]);
    await tx.rollbackTo("a");
    await Promise.race([tx.run(keep), now()]);
    await tx.commit();
  }
  const undone = await db.query<{ n: i64 }>("select n from undone");
  console.log(undone.length, "undone inserts kept");
  const kept = await db.query<{ n: i64 }>("select n from kept");
  console.log(300 - kept.length, "inserts missing");
}
// case: sqlite_statement_after_cancelled_commit
// expect: [ { n: 1 } ]
// expect: the transaction has ended; begin another with Database.begin
// A commit nobody waited for still happens, whole, and what the transaction is asked to run after
// it is refused rather than committed alone.
import { Database, RowError, SqliteError } from "std:sqlite";

async function now(): Promise<boolean> {
  return true;
}

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await db.exec("create table t (n integer)");
  let tx = await db.begin();
  await tx.run("insert into t values (1)");
  await Promise.race([tx.commit(), now()]);
  let said = "ran";
  try {
    await tx.run("insert into t values (2)");
  } catch (e) {
    said = e.message;
  }
  const rows = await db.query<{ n: i64 }>("select n from t");
  console.log(rows);
  console.log(said);
}
// case: sqlite_drop_during_a_query
// env: FISH_WORKERS=1
// expect: committed elsewhere
// expect: [ { n: 1 }, { n: 3 } ]
// Dropping a transaction never waits for the statement its connection is running. Here that
// statement waits for a lock only this program's one worker can have given back.
import { Database, RowError, SqliteError } from "std:sqlite";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

async function main(): Promise<void> throws SqliteError | RowError | IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-sqlite-"));
  const path = join(dir, "t.db");
  const db = await Database.open(path, { wal: true, busyTimeout: 60000 });
  const other = await Database.open(path);
  await db.exec("create table t (n integer)");
  let holder = await other.begin();
  await holder.run("insert into t values (1)");
  const start = Date.now();
  {
    const tx = await db.begin();
    await Promise.race([tx.run("insert into t values (2)"), sleep(100)]);
  }
  await holder.commit();
  console.log(
    Date.now() - start < 30000 ? "committed elsewhere" : "waited for the lock",
  );
  await db.run("insert into t values (3)");
  const rows = await other.query<{ n: i64 }>("select n from t order by n");
  console.log(rows);
  rmSync(dir, { recursive: true });
}
// case: sqlite_migrate_beside_a_transaction
// expect: database is locked: this waited 50 ms for a transaction open on the same Database; run it on the transaction, or end that first
// expect: database is locked: this waited 50 ms for a transaction open on the same Database; run it on the transaction, or end that first
// expect: [ { n: 1 } ]
// A migration or a job's claim refused because its own task has a transaction open leaves that transaction open.
import { Database, RowError, SqliteError, SqliteQueue } from "std:sqlite";
import { type Migration, MigrationError } from "std:migrations";

async function main(): Promise<void> throws
  SqliteError | RowError | MigrationError | TypeError {
  const db = await Database.open(":memory:", { busyTimeout: 50 });
  const queue = await SqliteQueue.open(db.clone());
  await db.exec("create table t (n integer)");
  const migrations: Migration[] = [
    { name: "1_users", sql: "create table users (id integer)" },
  ];
  let tx = await db.begin();
  await tx.run("insert into t values (1)");
  try {
    await db.migrate(migrations);
  } catch (e) {
    console.log(e.message);
  }
  try {
    await queue.claim("mail");
  } catch (e) {
    console.log(e.message);
  }
  await tx.commit();
  const rows = await db.query<{ n: i64 }>("select n from t");
  console.log(rows);
}
// case: sqlite_cancelled_migration
// expect: 1 row on disk
// A migration that fails after its caller has gone is rolled back all the same. It waits for the
// other connection's lock while the caller gives up.
import { Database, RowError, SqliteError } from "std:sqlite";
import { type Migration, MigrationError } from "std:migrations";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const SLOW =
  "with recursive c(x) as (select 1 union all select x + 1 from c where x < 1000000) select count(*) as n from c";

async function main(): Promise<void> throws
  SqliteError | RowError | MigrationError | IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-sqlite-"));
  const path = join(dir, "t.db");
  const db = await Database.open(path, { wal: true, busyTimeout: 60000 });
  const other = await Database.open(path);
  await db.exec("create table t (n integer)");
  const none: Migration[] = [];
  await db.migrate(none);
  const broken: Migration[] = [
    {
      name: "1_broken",
      sql: "create table u (n integer); insert into nowhere values (1)",
    },
  ];
  let holder = await other.begin();
  await holder.run("delete from t");
  await Promise.race([db.migrate(broken), sleep(200)]);
  await holder.commit();
  await db.query<{ n: i64 }>(SLOW);
  await db.run("insert into t values (1)");
  const rows = await other.query<{ n: i64 }>("select n from t");
  console.log(rows.length, "row on disk");
  rmSync(dir, { recursive: true });
}
// case: sqlite_write_beside_a_cancelled_begin
// env: FISH_WORKERS=4
// expect: gave up
// expect: 1 changed
// expect: [ { n: 1 } ]
// Another task's write asked for after the BEGIN of a begin() then given up is kept. The race's
// second call holds its thread, so the first can't take the transaction before the write is asked for.
import { Database, RowError, SqliteError } from "std:sqlite";

type Wrote = shared<{ changes: Atomic<i64> }>;

async function add(db: Database, wrote: Wrote): Promise<void> {
  try {
    const r = await db.run("insert into t values (1)");
    wrote.changes.store(r.changes);
  } catch (e) {
    console.log(e.message);
  }
}

async function giveUp(db: Database, wrote: Wrote): Promise<boolean> {
  Bun.sleepSync(100);
  spawn(add(db, wrote));
  Bun.sleepSync(100);
  return true;
}

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await db.exec("create table t (n integer)");
  const wrote: Wrote = shared({ changes: new Atomic<i64>(-1) });
  const raced = await Promise.race([
    db.begin(),
    giveUp(db.clone(), wrote.clone()),
  ]);
  console.log(raced === true ? "gave up" : "began");
  while (wrote.changes.load() < 0) await sleep(2);
  console.log(wrote.changes.load(), "changed");
  const rows = await db.query<{ n: i64 }>("select n from t");
  console.log(rows);
}
// case: sqlite_own_transaction_after_a_cancelled_begin
// env: FISH_WORKERS=4
// expect: refused
// expect: 200 rows read
// expect: [ { n: 0 } ]
// A statement that rolls back runs after a begin() given up while a RETURNING is part read. The
// program's own transaction after it isn't committed early, so its rollback undoes both rows.
import { Database, RowError, SqliteError } from "std:sqlite";

const started = new Atomic<i64>(0);
const resume = new Atomic<i64>(0);
const finished = new Atomic<i64>(0);

async function read(db: Database): Promise<void> {
  let seen: i64 = 0;
  try {
    const insert = await db.prepare(
      "insert into t with recursive c(x) as (select 1 union all select x + 1 from c where x < 200) select x from c returning n",
    );
    for await (const _row of insert.iterate<{ n: i64 }>()) {
      seen += 1;
      if (seen === 1) {
        started.store(1);
        while (resume.load() < 1) await sleep(2);
      }
    }
  } catch (e) {
    console.log(e.message);
  }
  console.log(seen, "rows read");
  finished.store(1);
}

async function giveUp(): Promise<boolean> {
  Bun.sleepSync(60);
  return true;
}

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await db.exec(
    "create table t (n integer); create table u (n integer unique); insert into u values (0)",
  );
  spawn(read(db.clone()));
  while (started.load() < 1) await sleep(2);
  await Promise.race([db.begin(), giveUp()]);
  try {
    await db.run("insert or rollback into u values (0)");
  } catch (_) {
    console.log("refused");
  }
  resume.store(1);
  while (finished.load() < 1) await sleep(2);
  await db.exec("begin");
  await db.run("insert into u values (1)");
  await db.run("insert into u values (2)");
  await db.exec("rollback");
  const rows = await db.query<{ n: i64 }>("select n from u");
  console.log(rows);
}
// case: sqlite_own_transaction_in_place_of_a_cancelled_one
// env: FISH_WORKERS=4
// expect: 200 rows read
// expect: [ { n: 0 } ]
// A script opens the program's own transaction right after a begin() given up while a RETURNING is
// part read. That one isn't committed early, so its rollback undoes both rows.
import { Database, RowError, SqliteError } from "std:sqlite";

const started = new Atomic<i64>(0);
const resume = new Atomic<i64>(0);
const finished = new Atomic<i64>(0);

async function read(db: Database): Promise<void> {
  let seen: i64 = 0;
  try {
    const insert = await db.prepare(
      "insert into t with recursive c(x) as (select 1 union all select x + 1 from c where x < 200) select x from c returning n",
    );
    for await (const _row of insert.iterate<{ n: i64 }>()) {
      seen += 1;
      if (seen === 1) {
        started.store(1);
        while (resume.load() < 1) await sleep(2);
      }
    }
  } catch (e) {
    console.log(e.message);
  }
  console.log(seen, "rows read");
  finished.store(1);
}

async function giveUp(): Promise<boolean> {
  Bun.sleepSync(60);
  return true;
}

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await db.exec(
    "create table t (n integer); create table u (n integer unique); insert into u values (0)",
  );
  spawn(read(db.clone()));
  while (started.load() < 1) await sleep(2);
  await Promise.race([db.begin(), giveUp()]);
  await db.exec("begin; rollback; begin");
  resume.store(1);
  while (finished.load() < 1) await sleep(2);
  await db.run("insert into u values (1)");
  await db.run("insert into u values (2)");
  await db.exec("rollback");
  const rows = await db.query<{ n: i64 }>("select n from u");
  console.log(rows);
}
// case: sqlite_transaction_ended_before_its_handover
// env: FISH_WORKERS=4
// expect: 200 rows read
// expect: refused
// expect: [ { n: 0 } ]
// Another task's statement that would roll back a transaction between its BEGIN and begin() giving
// it waits for its end. Its owner gets one that is open, so its own rollback undoes both rows.
import { Database, RowError, SqliteError } from "std:sqlite";

const started = new Atomic<i64>(0);
const resume = new Atomic<i64>(0);
const finished = new Atomic<i64>(0);
const ended = new Atomic<i64>(0);

async function read(db: Database): Promise<void> {
  let seen: i64 = 0;
  try {
    const insert = await db.prepare(
      "insert into t with recursive c(x) as (select 1 union all select x + 1 from c where x < 200) select x from c returning n",
    );
    for await (const _row of insert.iterate<{ n: i64 }>()) {
      seen += 1;
      if (seen === 1) {
        started.store(1);
        while (resume.load() < 1) await sleep(2);
      }
    }
  } catch (e) {
    console.log(e.message);
  }
  console.log(seen, "rows read");
  finished.store(1);
}

async function refuse(db: Database): Promise<void> {
  try {
    await db.run("insert or rollback into u values (0)");
  } catch (_) {
    console.log("refused");
  }
  ended.store(1);
}

// Holds the thread begin() would go on with until another task's statement has been asked for.
async function interfere(db: Database): Promise<boolean> {
  Bun.sleepSync(60);
  spawn(refuse(db));
  Bun.sleepSync(100);
  return true;
}

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await db.exec(
    "create table t (n integer); create table u (n integer unique); insert into u values (0)",
  );
  spawn(read(db.clone()));
  while (started.load() < 1) await sleep(2);
  const [begun, _held] = await Promise.all([db.begin(), interfere(db.clone())]);
  let tx = begun;
  resume.store(1);
  while (finished.load() < 1) await sleep(2);
  await tx.run("insert into u values (1)");
  await tx.run("insert into u values (2)");
  await tx.rollback();
  while (ended.load() < 1) await sleep(2);
  const rows = await db.query<{ n: i64 }>("select n from u");
  console.log(rows);
}
