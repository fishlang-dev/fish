// std:sqlite's SqliteQueue: job priorities, unique keys, repeating cron jobs, and in-place
// schema upgrades of legacy fish_jobs tables.
// case: queue_priority_ordering
// expect: order urgent-tx,high1,high2,med,def1,def2,low
// expect: none true
// Higher priority jobs are claimed first regardless of insertion order; ties break by earliest
// run_at and then id, including jobs enqueued inside a transaction.
import { Database, RowError, SqliteError, SqliteQueue } from "std:sqlite";

async function main(): Promise<void> throws SqliteError | RowError | TypeError {
  const db = await Database.open(":memory:");
  const queue = await SqliteQueue.open(db.clone());
  await queue.enqueue("work", "low", { priority: -5 });
  await queue.enqueue("work", "def1");
  await queue.enqueue("work", "med", { priority: 5 });
  await queue.enqueue("work", "high1", { priority: 10 });
  await queue.enqueue("work", "high2", { priority: 10 });
  await queue.enqueue("work", "def2", { priority: 0 });
  let tx = await db.begin();
  await queue.enqueue("work", "urgent-tx", { tx, priority: 20 });
  await tx.commit();
  let order: string[] = [];
  while (true) {
    const job = await queue.claim("work");
    if (job === null) break;
    order.push(job.payload.clone());
    await queue.complete(job);
  }
  console.log("order", order.join(","));
  const none = await queue.claim("work");
  console.log("none", none === null);
}
// case: queue_unique_key_dedup
// expect: dup waiting true
// expect: count 1
// expect: other queue distinct true
// expect: dup tx true
// expect: dup running true
// expect: after complete distinct true
// expect: after dead distinct true
// expect: empty uniqueKey TypeError
// A uniqueKey deduplicates active (waiting or running) jobs per queue, including inside
// transactions, and allows re-enqueueing once the previous job completes or moves to dead.
import { Database, RowError, SqliteError, SqliteQueue } from "std:sqlite";

async function main(): Promise<void> throws SqliteError | RowError | TypeError {
  const db = await Database.open(":memory:");
  const queue = await SqliteQueue.open(db.clone(), { backoff: 0 });
  const id1 = await queue.enqueue("mail", "first", { uniqueKey: "order:42" });
  const idDupWaiting = await queue.enqueue("mail", "dup-waiting", {
    uniqueKey: "order:42",
  });
  console.log("dup waiting", id1 === idDupWaiting);
  const rows = await db.query<{ n: i64 }>(
    "SELECT count(*) AS n FROM fish_jobs WHERE queue = 'mail'",
  );
  console.log("count", rows[0].n);
  const otherId = await queue.enqueue("sms", "sms-first", {
    uniqueKey: "order:42",
  });
  console.log("other queue distinct", otherId !== id1);
  let tx = await db.begin();
  const txDup = await queue.enqueue("mail", "dup-tx", {
    tx,
    uniqueKey: "order:42",
  });
  await tx.commit();
  console.log("dup tx", txDup === id1);
  const claimed = await queue.claim("mail");
  const idDupRunning = await queue.enqueue("mail", "dup-running", {
    uniqueKey: "order:42",
  });
  console.log("dup running", idDupRunning === id1);
  if (claimed !== null) await queue.complete(claimed);
  const id2 = await queue.enqueue("mail", "second", {
    uniqueKey: "order:42",
    maxAttempts: 1,
  });
  console.log("after complete distinct", id2 !== id1);
  const claimed2 = await queue.claim("mail");
  if (claimed2 !== null) await queue.fail(claimed2, "boom");
  const id3 = await queue.enqueue("mail", "third", { uniqueKey: "order:42" });
  console.log("after dead distinct", id3 !== id2);
  try {
    await queue.enqueue("mail", "bad", { uniqueKey: "" });
  } catch (e) {
    console.log("empty uniqueKey", e.name);
  }
}
// case: queue_repeating_cron_jobs
// expect: dedup same true
// expect: aligned true
// expect: priority 7
// expect: next scheduled true
// expect: next strictly later true
// expect: unrepeat 1
// expect: bad cron TypeError
// expect: bad tz TypeError
// Repeating cron jobs schedule their next matching slot with at-most-once deduplication per
// slot and automatically enqueue the following future slot when claimed.
import { Database, RowError, SqliteError, SqliteQueue } from "std:sqlite";

async function main(): Promise<void> throws SqliteError | RowError | TypeError {
  const db = await Database.open(":memory:");
  const queue = await SqliteQueue.open(db.clone());
  const id1 = await queue.repeat("reports", "nightly", "*/5 * * * *", {
    repeatKey: "nightly-report",
    tz: "UTC",
    priority: 7,
  });
  const idDup = await queue.enqueue("reports", "nightly", {
    cron: "*/5 * * * *",
    repeatKey: "nightly-report",
    tz: "UTC",
    priority: 7,
  });
  console.log("dedup same", id1 === idDup);
  const rows1 = await db.query<{ id: i64; run_at: i64; priority: i64 }>(
    "SELECT id, run_at, priority FROM fish_jobs WHERE queue = 'reports'",
  );
  console.log("aligned", rows1.length === 1 && rows1[0].run_at % 300000 === 0);
  console.log("priority", rows1[0].priority);
  const slot1 = rows1[0].run_at;
  await db.run("UPDATE fish_jobs SET run_at = 0 WHERE id = ?", [id1]);
  const claimed = await queue.claim("reports");
  const rows2 = await db.query<{ id: i64; run_at: i64 }>(
    "SELECT id, run_at FROM fish_jobs WHERE queue = 'reports' ORDER BY id",
  );
  console.log("next scheduled", rows2.length === 2);
  console.log(
    "next strictly later",
    rows2.length === 2 &&
      rows2[1].run_at > slot1 &&
      rows2[1].run_at % 300000 === 0,
  );
  if (claimed !== null) await queue.complete(claimed);
  const removed = await queue.unrepeat("reports", "nightly-report");
  console.log("unrepeat", removed);
  try {
    await queue.repeat("reports", "bad", "not a cron");
  } catch (e) {
    console.log("bad cron", e.name);
  }
  try {
    await queue.repeat("reports", "bad", "* * * * *", { tz: "Mars/Olympus" });
  } catch (e) {
    console.log("bad tz", e.name);
  }
}
// case: queue_legacy_schema_upgrade
// expect: unique dedup true
// expect: first high-new
// expect: second old-job
// Opening SqliteQueue on a legacy fish_jobs table upgrades it in place with priority, unique_key,
// cron, tz, and repeat_key columns and indexes while preserving existing rows.
import { Database, RowError, SqliteError, SqliteQueue } from "std:sqlite";

async function main(): Promise<void> throws SqliteError | RowError | TypeError {
  const db = await Database.open(":memory:");
  await db.exec(
    "CREATE TABLE fish_jobs (id INTEGER PRIMARY KEY AUTOINCREMENT, queue TEXT NOT NULL, payload TEXT NOT NULL, state TEXT NOT NULL DEFAULT 'ready', attempts INTEGER NOT NULL DEFAULT 0, max_attempts INTEGER NOT NULL, run_at INTEGER NOT NULL, claim TEXT, last_error TEXT);\nINSERT INTO fish_jobs (queue, payload, max_attempts, run_at) VALUES ('legacy', 'old-job', 5, 0);",
  );
  const queue = await SqliteQueue.open(db.clone());
  await SqliteQueue.open(db.clone());
  const idNew = await queue.enqueue("legacy", "high-new", {
    priority: 5,
    uniqueKey: "k1",
  });
  const idDup = await queue.enqueue("legacy", "high-dup", {
    priority: 5,
    uniqueKey: "k1",
  });
  console.log("unique dedup", idNew === idDup);
  const first = await queue.claim("legacy");
  const second = await queue.claim("legacy");
  if (first !== null) console.log("first", first.payload);
  if (second !== null) console.log("second", second.payload);
}
