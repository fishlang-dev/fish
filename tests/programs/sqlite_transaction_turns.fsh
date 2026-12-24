// Who runs on a shared Database while a transaction is open on it: the transaction alone, with every
// statement made through the Database waiting for its turn.
// case: sqlite_write_waits_for_a_transaction
// expect: 0 changed while it was open
// expect: 1 changed once it had ended
// expect: [ { n: 2 } ]
// Another task's write runs once the transaction has ended, so its rollback leaves the write alone.
import { Database, RowError, SqliteError } from "std:sqlite";

const changed = new Atomic<i64>(0);

async function add(db: Database): Promise<void> throws SqliteError {
  const r = await db.run("insert into t values (2)");
  changed.add(r.changes);
}

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await db.exec("create table t (n integer)");
  let tx = await db.begin();
  await tx.run("insert into t values (1)");
  const adding = spawn(add(db.clone()));
  await sleep(50);
  console.log(changed.load(), "changed while it was open");
  await tx.rollback();
  await adding;
  console.log(changed.load(), "changed once it had ended");
  const rows = await db.query<{ n: i64 }>("select n from t");
  console.log(rows);
}
// case: sqlite_told_writes_beside_cancelled_transactions
// expect: 0 writes told and lost
// Transactions given up around their commit, as a request that times out gives one up, never take
// another task's write with them.
import { Database, RowError, SqliteError } from "std:sqlite";

const told = new Atomic<i64>(0);

async function handler(db: Database): Promise<boolean> {
  try {
    let tx = await db.begin();
    await tx.commit();
  } catch (e) {
    console.log(e.message);
  }
  return true;
}

async function timer(turns: i64): Promise<boolean> {
  for (let i: i64 = 0; i < turns; i++) await yieldNow();
  return false;
}

async function cancels(db: Database): Promise<void> {
  for (let i: i64 = 0; i < 500; i++)
    await Promise.race([handler(db.clone()), timer(i % 40)]);
}

async function writes(db: Database): Promise<void> {
  try {
    for (let i: i64 = 0; i < 500; i++) {
      const r = await db.run("insert into t values (?)", [i]);
      told.add(r.changes);
    }
  } catch (e) {
    console.log(e.message);
  }
}

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await db.exec("create table t (n integer)");
  const a = spawn(cancels(db.clone()));
  const b = spawn(cancels(db.clone()));
  const c = spawn(writes(db.clone()));
  const d = spawn(writes(db.clone()));
  await a;
  await b;
  await c;
  await d;
  const rows = await db.query<{ n: i64 }>("select count(*) as n from t");
  console.log(told.load() - rows[0].n, "writes told and lost");
}
// case: sqlite_begin_held_by_a_dropped_future
// expect: gave up
// expect: [ { n: 1 } ]
// A finished begin() dropped with the Promise.all that held its result undoes no other task's write.
import { Database, RowError, SqliteError } from "std:sqlite";

async function both(db: Database): Promise<boolean> {
  try {
    const [_tx, _slept] = await Promise.all([db.begin(), sleep(60000)]);
  } catch (e) {
    console.log(e.message);
  }
  return true;
}

async function soon(): Promise<boolean> {
  await sleep(100);
  return false;
}

async function add(db: Database): Promise<void> {
  try {
    await sleep(50);
    await db.run("insert into t values (1)");
  } catch (e) {
    console.log(e.message);
  }
}

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await db.exec("create table t (n integer)");
  const adding = spawn(add(db.clone()));
  const raced = await Promise.race([both(db.clone()), soon()]);
  console.log(raced ? "began" : "gave up");
  await adding;
  const rows = await db.query<{ n: i64 }>("select n from t");
  console.log(rows);
}
// case: sqlite_statement_waiting_for_its_own_transaction
// expect: run: database is locked: this waited 50 ms for a transaction open on the same Database; run it on the transaction, or end that first
// expect: query: refused
// expect: begin: refused
// expect: prepared: refused
// expect: iterate: refused
// expect: beside the transaction's own: refused
// expect: [ { n: 1 }, { n: 2 }, { n: 3 } ]
// A statement made through the Database by the task whose own transaction it waits for is refused
// after busyTimeout and never runs, and the transaction goes on.
import { Database, RowError, SqliteError, Transaction } from "std:sqlite";

type One = { n: i64 };

function said(what: string, e: Ref<SqliteError>): void {
  console.log(
    `${what}:`,
    e.message.startsWith("database is locked") ? "refused" : e.message,
  );
}

async function helper(db: Ref<Database>): Promise<void> throws SqliteError {
  await db.run("insert into t values (9)");
}

async function beside(db: Ref<Database>, tx: Ref<Transaction>): Promise<void> {
  try {
    await Promise.all([tx.run("insert into t values (2)"), helper(db)]);
  } catch (e) {
    said("beside the transaction's own", e);
  }
}

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:", { busyTimeout: 50 });
  await db.exec("create table t (n integer)");
  const insert = await db.prepare("insert into t values (?)");
  const select = await db.prepare("select n from t");
  let tx = await db.begin();
  await tx.run("insert into t values (1)");
  try {
    await helper(db);
  } catch (e) {
    console.log("run:", e.message);
  }
  try {
    await db.query<One>("select n from t");
  } catch (e) {
    if (e instanceof SqliteError) said("query", e);
  }
  try {
    const _second = await db.begin();
  } catch (e) {
    said("begin", e);
  }
  try {
    await insert.run([9]);
  } catch (e) {
    said("prepared", e);
  }
  try {
    for await (const row of select.iterate<One>()) console.log(row);
  } catch (e) {
    if (e instanceof SqliteError) said("iterate", e);
  }
  await beside(db, tx);
  await tx.commit();
  await insert.run([3]);
  const rows = await db.query<One>("select n from t order by n");
  console.log(rows);
}
// case: sqlite_transactions_beside_each_other_in_one_task
// expect: ok ok ok
// expect: 5 rows
// Parts of one task that Promise.all runs side by side wait for each other's transactions, as
// separate tasks do.
import { Database, RowError, SqliteError } from "std:sqlite";

async function transfer(db: Ref<Database>): Promise<string> {
  try {
    let tx = await db.begin();
    await tx.run("insert into t values (1)");
    await sleep(20);
    await tx.run("insert into t values (2)");
    await tx.commit();
    return "ok";
  } catch (e) {
    return e.message;
  }
}

async function add(db: Ref<Database>): Promise<string> {
  try {
    await sleep(10);
    await db.run("insert into t values (3)");
    return "ok";
  } catch (e) {
    return e.message;
  }
}

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await db.exec("create table t (n integer)");
  const [a, b, c] = await Promise.all([transfer(db), transfer(db), add(db)]);
  console.log(a, b, c);
  const rows = await db.query<{ n: i64 }>("select n from t");
  console.log(rows.length, "rows");
}
// case: sqlite_helper_beside_a_transaction
// expect: order: refused
// expect: health: 0
// expect: log: 0
// A helper given the Database in place of the transaction it is called in, after an unrelated spawn,
// is refused, so the transaction ends and everyone else goes on.
import { Database, RowError, SqliteError } from "std:sqlite";

type One = { n: i64 };

async function metric(): Promise<void> {
  await sleep(1);
}

async function audit(db: Ref<Database>): Promise<void> throws SqliteError {
  await db.run("insert into log values ('order')");
}

async function order(db: Database): Promise<void> {
  try {
    let tx = await db.begin();
    await tx.run("insert into t values (1)");
    spawn(metric());
    await audit(db);
    await tx.commit();
    console.log("order: done");
  } catch (e) {
    console.log(
      "order:",
      e.message.startsWith("database is locked") ? "refused" : e.message,
    );
  }
}

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:", { busyTimeout: 800 });
  await db.exec("create table t (n integer); create table log (m text)");
  const ordering = spawn(order(db.clone()));
  await sleep(400);
  const seen = await db.query<One>("select count(*) as n from t");
  await ordering;
  console.log("health:", seen[0].n);
  const logged = await db.query<One>("select count(*) as n from log");
  console.log("log:", logged[0].n);
}
// case: sqlite_timed_out_waiter_leaves_the_line
// expect: 1 refused
// expect: 0 3 4
// A begin that waited too long leaves the line, and those behind it move up: the reads and writes it
// kept back run as soon as the transaction ends, and what it asked for never does.
import { Database, RowError, SqliteError } from "std:sqlite";

async function add(db: Database, n: i64): Promise<void> {
  try {
    if (n % 2 === 0) {
      await db.run("insert into t values (?)", [n]);
      return;
    }
    let tx = await db.begin();
    await tx.run("insert into t values (?)", [n]);
    await tx.commit();
  } catch (e) {
    console.log(
      n,
      e.message.startsWith("database is locked") ? "refused" : e.message,
    );
  }
}

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:", { busyTimeout: 1000 });
  await db.exec("create table t (n integer)");
  let tx = await db.begin();
  await tx.run("insert into t values (0)");
  const first = spawn(add(db.clone(), 1));
  await sleep(700);
  const third = spawn(add(db.clone(), 3));
  await sleep(50);
  const fourth = spawn(add(db.clone(), 4));
  await first;
  await tx.commit();
  await third;
  await fourth;
  const rows = await db.query<{ n: i64 }>("select n from t order by rowid");
  console.log(rows.map((r) => String(r.n)).join(" "));
}
// case: sqlite_told_writes_beside_timeouts_and_cancels
// expect: 0 writes told and lost, 0 kept untold
// Beside waiters that time out and others cancelled, every write told is kept and every one refused
// is not.
import { Database, RowError, SqliteError } from "std:sqlite";

const told = new Atomic<i64>(0);
const writing = new Atomic<i64>(4);

async function holds(db: Database): Promise<void> {
  let i: i64 = 0;
  while (writing.load() > 0) {
    i += 1;
    try {
      let tx = await db.begin();
      await sleep(i % 8);
      if (i % 2 === 0) await tx.commit();
    } catch (_) {}
  }
}

async function reads(db: Database): Promise<boolean> {
  try {
    await db.query<{ n: i64 }>("select n from t limit 1");
  } catch (_) {}
  return true;
}

async function late(ms: i64): Promise<boolean> {
  await sleep(ms);
  return false;
}

async function cancels(db: Database): Promise<void> {
  let i: i64 = 0;
  while (writing.load() > 0) {
    i += 1;
    await Promise.race([reads(db.clone()), late(i % 5)]);
  }
}

async function writes(db: Database): Promise<void> {
  for (let i: i64 = 0; i < 100; i++) {
    try {
      const r = await db.run("insert into t values (?)", [i]);
      told.add(r.changes);
    } catch (_) {}
  }
  writing.sub(1);
}

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:", { busyTimeout: 5 });
  await db.exec("create table t (n integer)");
  let all: JoinHandle<void>[] = [
    spawn(holds(db.clone())),
    spawn(cancels(db.clone())),
  ];
  for (let i = 0; i < 4; i++) all.push(spawn(writes(db.clone())));
  while (all.length > 0) {
    const h = all.pop();
    if (h !== null) await h;
  }
  const rows = await db.query<{ n: i64 }>("select count(*) as n from t");
  const off = told.load() - rows[0].n;
  console.log(
    `${Math.max(off, 0)} writes told and lost, ${Math.max(-off, 0)} kept untold`,
  );
}
// case: sqlite_waiting_generator_moved_and_dropped
// expect: finished
// A generator paused while its statement waits for a transaction can move to another task and be
// dropped there after both have ended.
import { Database, SqliteError, Statement } from "std:sqlite";

type One = { n: i64 };

async function* rows(s: Statement): AsyncGenerator<One> {
  try {
    for (const r of await s.all<One>()) yield { n: r.n };
  } catch (e) {
    console.log(e.message);
  }
}

async function nextOf(g: Mut<AsyncGenerator<One>>): Promise<boolean> {
  const r = await g.next();
  return !r.done;
}

async function late(ms: i64): Promise<boolean> {
  await sleep(ms);
  return false;
}

async function finish(_g: AsyncGenerator<One>): Promise<void> {
  await sleep(20);
}

async function start(db: Database, s: Statement): Promise<void> {
  try {
    let g = rows(s);
    let tx = await db.begin();
    await tx.run("insert into t values (1)");
    await Promise.race([nextOf(g), late(5)]);
    await tx.commit();
    spawn(finish(g));
  } catch (e) {
    console.log(e.message);
  }
}

async function main(): Promise<void> throws SqliteError {
  const db = await Database.open(":memory:");
  await db.exec("create table t (n integer); insert into t values (0)");
  for (let k = 0; k < 10; k++) {
    const s = await db.prepare("select n from t");
    await spawn(start(db.clone(), s));
    for (let i: i64 = 0; i < 200; i++) spawn(late(i % 7));
    await sleep(30);
  }
  console.log("finished");
}
// case: sqlite_paused_waiter_keeps_no_one_out
// expect: waiting
// expect: began
// expect: read 2
// A generator paused as its turn comes, which nobody then asks for a row, holds back a transaction no
// longer than busyTimeout, and reads once it is asked again.
import { Database, SqliteError, Statement } from "std:sqlite";

type One = { n: i64 };

async function* rows(s: Statement): AsyncGenerator<One> {
  try {
    for (const r of await s.all<One>()) {
      console.log("read", r.n);
      yield { n: r.n };
    }
  } catch (e) {
    console.log(e.message);
  }
}

async function nextOf(g: Mut<AsyncGenerator<One>>): Promise<string> {
  const r = await g.next();
  return r.done ? "done" : "row";
}

async function late(ms: i64): Promise<string> {
  await sleep(ms);
  return "waiting";
}

async function main(): Promise<void> throws SqliteError {
  const db = await Database.open(":memory:", { busyTimeout: 200 });
  await db.exec("create table t (n integer); insert into t values (1)");
  const s = await db.prepare("select sum(n) as n from t");
  let g = rows(s);
  let first = await db.begin();
  console.log(await Promise.race([nextOf(g), late(10)]));
  await first.commit();
  let second = await db.begin();
  console.log("began");
  await second.run("insert into t values (1)");
  await second.commit();
  await nextOf(g);
}
// case: sqlite_begin_waits_for_a_long_statement
// expect: began after it
// Statements end by themselves, so a begin waits for one running however short busyTimeout is.
import { Database, RowError, SqliteError } from "std:sqlite";

const done = new Atomic<i64>(0);

async function long(db: Database): Promise<void> {
  try {
    await db.query<{ n: i64 }>(
      "with recursive c(x) as (select 1 union all select x + 1 from c where x < 3000000) select count(*) as n from c",
    );
  } catch (e) {
    console.log(e.message);
  }
  done.store(1);
}

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:", { busyTimeout: 0 });
  const running = spawn(long(db.clone()));
  await sleep(20);
  const _tx = await db.begin();
  await running;
  console.log(done.load() === 1 ? "began after it" : "began beside it");
}
// case: sqlite_prepared_in_a_transaction
// expect: 499500 read, 3 deleted
// expect: run: the transaction has ended; begin another with Database.begin
// expect: iterate: the transaction has ended; begin another with Database.begin
// expect: prepare: the transaction has ended; begin another with Database.begin
// expect: after a rollback: the transaction has ended; begin another with Database.begin
// expect: beside the next: the transaction has ended; begin another with Database.begin
// expect: [ { n: 997 } ]
// A statement prepared on a transaction runs and iterates in it, beside the transaction's own
// calls, and never after it, in the next transaction or on its own.
import { Database, RowError, SqliteError, Statement } from "std:sqlite";

type One = { n: i64 };

async function left(db: Ref<Database>): Promise<Statement> throws SqliteError {
  const tx = await db.begin();
  return await tx.prepare("insert into t values (?)");
}

async function refused(what: string, s: Ref<Statement>): Promise<void> {
  try {
    await s.run([9]);
  } catch (e) {
    console.log(`${what}:`, e.message);
  }
}

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:", { busyTimeout: 1000 });
  await db.exec("create table t (n integer)");
  let tx = await db.begin();
  const insert = await tx.prepare("insert into t values (?)");
  for (let i: i64 = 0; i < 1000; i++) await insert.run([i]);
  const select = await tx.prepare("select n from t order by n");
  let sum: i64 = 0;
  let deleted: i64 = 0;
  for await (const row of select.iterate<One>()) {
    sum += row.n;
    if (row.n % 400 !== 0) continue;
    const r = await tx.run("delete from t where n = ?", [row.n]);
    deleted += r.changes;
  }
  console.log(`${sum} read, ${deleted} deleted`);
  await tx.commit();
  await refused("run", insert);
  try {
    for await (const row of select.iterate<One>()) console.log(row);
  } catch (e) {
    console.log("iterate:", e.message);
  }
  try {
    await tx.prepare("select 1");
  } catch (e) {
    console.log("prepare:", e.message);
  }
  const old = await left(db);
  await refused("after a rollback", old);
  let next = await db.begin();
  await refused("beside the next", old);
  await next.commit();
  const rows = await db.query<One>("select count(*) as n from t");
  console.log(rows);
}
// case: sqlite_job_enqueued_in_a_transaction
// expect: rolled back: null
// expect: before the commit: 1 order, job 1
// expect: claimed: ship 7
// A job enqueued in a transaction is there with the row beside it, or not at all.
import { Kysely } from "std:query";
import { Database, RowError, SqliteError, SqliteQueue } from "std:sqlite";

type DB = { orders: { id: i64 } };

async function main(): Promise<void> throws SqliteError | RowError | TypeError {
  const db = await Database.open(":memory:");
  await db.exec("create table orders (id integer)");
  const queue = await SqliteQueue.open(db.clone());
  {
    await using tx = await db.begin();
    await tx.run("insert into orders values (6)");
    await queue.enqueueIn(tx, "mail", "ship 6");
  }
  console.log("rolled back:", await queue.claim("mail"));
  let tx = await db.begin();
  await tx.run("insert into orders values (7)");
  const id = await queue.enqueueIn(tx, "mail", "ship 7", { maxAttempts: 2 });
  const all = new Kysely<DB>({ dialect: "sqlite" })
    .selectFrom("orders")
    .select(["id"])
    .compile();
  const orders = await tx.executeQuery(all);
  console.log(`before the commit: ${orders.length} order, job ${id}`);
  await tx.commit();
  const job = await queue.claim("mail");
  console.log("claimed:", job?.payload);
}
// case: sqlite_waiting_for_a_transaction_handed_over
// expect: spawned: [ { n: 1 }, { n: 2 } ]
// expect: sent: [ { n: 1 }, { n: 2 }, { n: 1 }, { n: 2 } ]
// A transaction handed to another task is that task's to end, so the one that began it waits for it.
import { Database, RowError, SqliteError, Transaction } from "std:sqlite";

async function finish(tx: Transaction): Promise<void> {
  let mine = tx;
  try {
    await sleep(50);
    await mine.run("insert into t values (1)");
    await mine.commit();
  } catch (e) {
    console.log(e.message);
  }
}

async function finishSent(sent: Channel<Transaction>): Promise<void> {
  const tx = await sent.receive();
  if (tx !== null) await finish(tx);
}

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await db.exec("create table t (n integer)");
  const first = await db.begin();
  spawn(finish(first));
  await db.run("insert into t values (2)");
  const a = await db.query<{ n: i64 }>("select n from t order by rowid");
  console.log("spawned:", a);
  const sent = new Channel<Transaction>(1);
  spawn(finishSent(sent.clone()));
  const second = await db.begin();
  await sent.send(second);
  await db.run("insert into t values (2)");
  const b = await db.query<{ n: i64 }>("select n from t order by rowid");
  console.log("sent:", b);
}
// case: sqlite_waiting_in_turn
// expect: 0 1 2 3 5 6 7
// Statements and transactions that waited run in the order they asked, and one given up is passed
// over. A transaction isn't kept waiting by the writes that asked after it.
import { Database, RowError, SqliteError } from "std:sqlite";

async function add(db: Database, n: i64): Promise<void> {
  try {
    if (n % 2 === 0) {
      await db.run("insert into t values (?)", [n]);
      return;
    }
    let tx = await db.begin();
    await tx.run("insert into t values (?)", [n]);
    await tx.commit();
  } catch (e) {
    console.log(e.message);
  }
}

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await db.exec("create table t (n integer)");
  let tx = await db.begin();
  await tx.run("insert into t values (0)");
  let adding: JoinHandle<void>[] = [];
  for (let n: i64 = 1; n < 8; n++) {
    const h = spawn(add(db.clone(), n));
    await sleep(20);
    if (n === 4) {
      h.abort();
      await sleep(20);
    } else adding.push(h);
  }
  await tx.commit();
  while (adding.length > 0) {
    const h = adding.pop();
    if (h !== null) await h;
  }
  const rows = await db.query<{ n: i64 }>("select n from t order by rowid");
  console.log(rows.map((r) => String(r.n)).join(" "));
}
// case: sqlite_close_during_a_transaction
// expect: waiting: the database is closed
// expect: transaction: the database is closed
// expect: 1 changed by another connection
// Closing rolls the open transaction back, so the file isn't left locked by a prepared statement
// still open, and refuses whoever waited.
import { Database, SqliteError } from "std:sqlite";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

function said(who: string, e: Ref<SqliteError>): void {
  console.log(`${who}:`, e.message.split(";")[0]);
}

async function add(db: Database): Promise<void> {
  try {
    await db.run("insert into t values (2)");
  } catch (e) {
    said("waiting", e);
  }
}

async function main(): Promise<void> throws SqliteError | IoError {
  const dir = mkdtempSync(join(tmpdir(), "fish-sqlite-"));
  const path = join(dir, "t.db");
  const db = await Database.open(path);
  await db.exec("create table t (n integer)");
  const other = await Database.open(path, { busyTimeout: 0 });
  const _open = await db.prepare("select n from t");
  let tx = await db.begin();
  await tx.run("insert into t values (1)");
  const adding = spawn(add(db.clone()));
  await sleep(50);
  await db.close();
  await adding;
  try {
    await tx.commit();
  } catch (e) {
    said("transaction", e);
  }
  const r = await other.run("insert into t values (3)");
  console.log(r.changes, "changed by another connection");
  rmSync(dir, { recursive: true });
}
// case: sqlite_transaction_ended_by_its_statement
// expect: UNIQUE constraint failed: t.n
// expect: the transaction has ended; begin another with Database.begin
// expect: [ { n: 0 }, { n: 5 } ]
// A transaction SQLite itself ends, as 'insert or rollback' does, runs nothing more and lets in who
// waited. Rolling it back is done already. Dropping it leaves alone a transaction begun since.
import { Database, RowError, SqliteError } from "std:sqlite";

async function add(db: Database): Promise<void> {
  try {
    await db.run("insert into t values (5)");
  } catch (e) {
    console.log(e.message);
  }
}

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await db.exec("create table t (n integer unique); insert into t values (0)");
  {
    let tx = await db.begin();
    await tx.run("insert into t values (1)");
    const adding = spawn(add(db.clone()));
    await sleep(50);
    try {
      await tx.run("insert or rollback into t values (0)");
    } catch (e) {
      console.log(e.message);
    }
    await adding;
    try {
      await tx.run("insert into t values (2)");
    } catch (e) {
      console.log(e.message);
    }
    try {
      await tx.rollback();
    } catch (e) {
      console.log(e.message);
    }
  }
  {
    const tx = await db.begin();
    await tx.exec("commit");
    await db.exec("begin");
    await db.run("insert into t values (6)");
  }
  await db.exec("rollback");
  const rows = await db.query<{ n: i64 }>("select n from t order by n");
  console.log(rows);
}
// case: sqlite_iterating_across_transactions
// expect: 300 rows
// expect: 200 inserted, 201 kept
// A read part done lets a transaction in between its rows, and an insert iterated for its RETURNING
// rows is whole before the first of them, so no transaction's rollback takes part of it.
import { Database, RowError, SqliteError } from "std:sqlite";

type One = { n: i64 };

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  await db.exec(
    "create table t (n integer); create table u (n integer); insert into t with recursive c(x) as (select 1 union all select x + 1 from c where x < 300) select x from c",
  );
  const select = await db.prepare("select n from t");
  let seen: i64 = 0;
  for await (const row of select.iterate<One>()) {
    seen += 1;
    if (row.n % 100 !== 0) continue;
    let tx = await db.begin();
    await tx.run("insert into u values (0)");
    if (row.n === 100) await tx.commit();
    else await tx.rollback();
  }
  console.log(seen, "rows");
  const insert = await db.prepare(
    "insert into u select n from t where n <= 200 returning n",
  );
  let inserted: i64 = 0;
  for await (const _row of insert.iterate<One>()) {
    inserted += 1;
    if (inserted > 1) continue;
    let tx = await db.begin();
    await tx.run("insert into u values (0)");
    await tx.rollback();
  }
  const kept = await db.query<One>("select n from u");
  console.log(`${inserted} inserted, ${kept.length} kept`);
}
// case: sqlite_handles_not_made_by_hand
// error: is missing in type '{ db: i64; statement: i64 }' but required in type 'Prepared'
import { Statement } from "std:sqlite";

async function main(): Promise<void> throws unknown {
  const made = new Statement({ db: 4096, statement: 4096 }, "select 1");
  await made.run();
}
// case: sqlite_connection_not_made_by_hand
// error: is missing in type '{ db: i64; transaction: i64 }' but required in type 'Connection'
import { Database, Transaction } from "std:sqlite";

async function main(): Promise<void> throws unknown {
  const db = await Database.open(":memory:");
  const _made = new Transaction(db, { db: 4096, transaction: 4096 });
}
