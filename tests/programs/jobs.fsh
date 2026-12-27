// std:jobs's queue in a database table, as std:sqlite's SqliteQueue keeps it in databases in
// memory; std:postgres's PostgresQueue, racing workers included, is in tests/unit/jobs.fsh.
// case: jobs_sqlite_claim_in_order
// expect: claimed mail a 1
// expect: claimed mail b 1
// expect: claimed other x 1
// expect: completed true
// expect: none due true
// expect: left 3
// Each queue gives its due jobs oldest first, once each; a delayed job waits, and a completed
// one is gone.
import { Database, RowError, SqliteError, SqliteQueue } from "std:sqlite";

async function main(): Promise<void> throws SqliteError | RowError | TypeError {
  const db = await Database.open(":memory:");
  const queue = await SqliteQueue.open(db.clone());
  await queue.enqueue("mail", "a");
  await queue.enqueue("other", "x");
  await queue.enqueue("mail", "b");
  await queue.enqueue("mail", "later", { delay: 60_000 });
  const a = await queue.claim("mail");
  if (a !== null) console.log("claimed", a.queue, a.payload, a.attempts);
  const b = await queue.claim("mail");
  if (b !== null) console.log("claimed", b.queue, b.payload, b.attempts);
  const x = await queue.claim("other");
  if (x !== null) console.log("claimed", x.queue, x.payload, x.attempts);
  if (a !== null) {
    const completed = await queue.complete(a);
    console.log("completed", completed);
  }
  const none = await queue.claim("mail");
  console.log("none due", none === null);
  await SqliteQueue.open(db.clone());
  const rows = await db.query<{ n: i64 }>("SELECT count(*) AS n FROM fish_jobs");
  console.log("left", rows[0].n);
}
// case: jobs_sqlite_retries_then_dead_letter
// expect: attempt 1 of 3
// expect: attempt 2 of 3
// expect: attempt 3 of 3
// expect: none due true
// expect: dead resize 3 disk full
// expect: retried true
// expect: retried again false
// expect: back resize 1
// A failed job is retried until its attempts are spent, then kept as a dead letter with its
// last error; retry puts it back with its attempts reset.
import { Database, RowError, SqliteError, SqliteQueue } from "std:sqlite";

async function main(): Promise<void> throws SqliteError | RowError | TypeError {
  const db = await Database.open(":memory:");
  const queue = await SqliteQueue.open(db, { backoff: 0 });
  await queue.enqueue("images", "resize", { maxAttempts: 3 });
  while (true) {
    const job = await queue.claim("images");
    if (job === null) break;
    console.log("attempt", job.attempts, "of", job.maxAttempts);
    await queue.fail(job, "disk full");
  }
  const none = await queue.claim("images");
  console.log("none due", none === null);
  const dead = await queue.dead("images");
  for (const d of dead) console.log("dead", d.payload, d.attempts, d.error);
  const retried = await queue.retry(dead[0].id);
  console.log("retried", retried);
  const again = await queue.retry(dead[0].id);
  console.log("retried again", again);
  const back = await queue.claim("images");
  if (back !== null) console.log("back", back.payload, back.attempts);
}
// case: jobs_sqlite_backoff_waits
// expect: retry due false
// expect: delays 1000 2000 4000 3600000
// A failed job waits out its backoff, doubling with each attempt up to an hour.
import { Database, RowError, SqliteError, SqliteQueue } from "std:sqlite";

async function main(): Promise<void> throws SqliteError | RowError | TypeError {
  const db = await Database.open(":memory:");
  const queue = await SqliteQueue.open(db.clone(), { backoff: 1000 });
  await queue.enqueue("q", "p", { maxAttempts: 50 });
  let delays: i64[] = [];
  for (const attempt of [1, 2, 3, 40]) {
    await db.run("UPDATE fish_jobs SET attempts = ?, run_at = 0", [attempt - 1]);
    const job = await queue.claim("q");
    const from = Date.now();
    if (job !== null) await queue.fail(job, "later");
    const rows = await db.query<{ run_at: i64 }>("SELECT run_at FROM fish_jobs");
    delays.push((rows[0].run_at - from) / 1000 * 1000);
  }
  const due = await queue.claim("q");
  console.log("retry due", due !== null);
  console.log("delays", delays.join(" "));
}
// case: jobs_sqlite_lease_runs_out
// expect: claimed 1
// expect: claimed again 2
// expect: stale complete false
// expect: stale fail false
// expect: complete true
// expect: none due true
// expect: dead [ 'its lease ran out on its last attempt' ]
// A claim hides a job only for the lease: once it runs out the job is claimed again, and the
// worker that lost it can no longer complete or fail it. One whose lease ran out on its last
// attempt is a dead letter.
import { Database, RowError, SqliteError, SqliteQueue } from "std:sqlite";

async function main(): Promise<void> throws SqliteError | RowError | TypeError {
  const db = await Database.open(":memory:");
  const queue = await SqliteQueue.open(db, { lease: 0 });
  await queue.enqueue("q", "p");
  const first = await queue.claim("q");
  if (first === null) return;
  console.log("claimed", first.attempts);
  const second = await queue.claim("q");
  if (second === null) return;
  console.log("claimed again", second.attempts);
  const staleComplete = await queue.complete(first);
  console.log("stale complete", staleComplete);
  const staleFail = await queue.fail(first, "lost");
  console.log("stale fail", staleFail);
  const completed = await queue.complete(second);
  console.log("complete", completed);
  await queue.enqueue("once", "p", { maxAttempts: 1 });
  await queue.claim("once");
  const none = await queue.claim("once");
  console.log("none due", none === null);
  const dead = await queue.dead("once");
  console.log("dead", dead.map((d) => d.error));
}
// case: jobs_refused_options
// expect: TypeError a job's delay can't be negative
// expect: TypeError a job needs maxAttempts of at least 1
// expect: quoted 1 it's
// expect: TypeError a queue's lease can't be negative
import { Database, RowError, SqliteError, SqliteQueue } from "std:sqlite";

async function main(): Promise<void> throws SqliteError | RowError {
  const db = await Database.open(":memory:");
  try {
    const queue = await SqliteQueue.open(db.clone());
    try {
      await queue.enqueue("q", "p", { delay: -1 });
    } catch (e) {
      console.log(e.name, e.message);
    }
    try {
      await queue.enqueue("q", "p", { maxAttempts: 0 });
    } catch (e) {
      console.log(e.name, e.message);
    }
    await queue.enqueue("it's", "it's");
    const job = await queue.claim("it's");
    if (job !== null) console.log("quoted", job.id, job.payload);
  } catch (e) {
    console.log("unexpected", e.message);
  }
  try {
    await SqliteQueue.open(db.clone(), { lease: -5 });
  } catch (e) {
    console.log(e.name, e.message);
  }
}
