// std:postgres's PostgresQueue against a throwaway Postgres when one is installed: claims in order,
// retries and dead letters, a lease running out, and four pools racing for 200 jobs, each claimed
// once through FOR UPDATE SKIP LOCKED. tests/programs/jobs.fsh covers SQLite's SqliteQueue.
import { spawnSync } from "node:child_process";
import { existsSync } from "node:fs";
import { built, freePort, removed, same, scratch, text } from "./support.fsh";

function againstPostgres(): string {
  return `import { Pool, PostgresError, PostgresQueue, RowError } from "std:postgres";

async function worker(url: string): Promise<string> {
  try {
    const pool = await Pool.connect(url);
    const queue = await PostgresQueue.open(pool);
    let taken: string[] = [];
    while (true) {
      const job = await queue.claim("race");
      if (job === null) break;
      taken.push(job.payload.clone());
      await sleep(2);
      await queue.complete(job);
    }
    return taken.join(",");
  } catch (e) {
    return "failed " + e.message;
  }
}

async function main(): Promise<void> throws PostgresError | RowError | IoError | AbortError | TypeError {
  const url = process.argv[2];
  const pool = await Pool.connect(url);
  const queue = await PostgresQueue.open(pool.clone(), { backoff: 0 });
  await queue.enqueue("mail", "a");
  await queue.enqueue("mail", "b");
  await queue.enqueue("mail", "later", { delay: 60_000 });
  const a = await queue.claim("mail");
  if (a !== null) console.log("claimed", a.queue, a.payload, a.attempts, a.maxAttempts);
  const b = await queue.claim("mail");
  if (b !== null) console.log("claimed", b.payload);
  const none = await queue.claim("mail");
  console.log("none due", none === null);
  if (a !== null) {
    const done = await queue.complete(a);
    console.log("completed", done);
  }
  await queue.enqueue("images", "resize", { maxAttempts: 2 });
  while (true) {
    const job = await queue.claim("images");
    if (job === null) break;
    console.log("attempt", job.attempts, "of", job.maxAttempts);
    await queue.fail(job, "disk full");
  }
  const dead = await queue.dead("images");
  for (const d of dead) console.log("dead", d.payload, d.attempts, d.error);
  const retried = await queue.retry(dead[0].id);
  console.log("retried", retried);
  const leased = await PostgresQueue.open(pool.clone(), { lease: 0, backoff: 60_000 });
  await leased.enqueue("lease", "p");
  const first = await leased.claim("lease");
  const second = await leased.claim("lease");
  if (first !== null && second !== null) {
    const stale = await leased.complete(first);
    console.log("reclaimed", first.attempts, second.attempts, "stale complete", stale);
    const failed = await leased.fail(second, "later");
    console.log("failed", failed);
    const waiting = await leased.claim("lease");
    console.log("backoff waits", waiting === null);
  }
  await leased.enqueue("once", "p", { maxAttempts: 1 });
  await leased.claim("once");
  const gone = await leased.claim("once");
  const lapsed = await leased.dead("once");
  console.log("lapsed", gone === null, lapsed.map((d) => d.error));
  for (let i: i64 = 1; i <= 200; i++) await queue.enqueue("race", String(i));
  const h1 = spawn(worker(url.clone()));
  const h2 = spawn(worker(url.clone()));
  const h3 = spawn(worker(url.clone()));
  const h4 = spawn(worker(url.clone()));
  const g1 = await h1;
  const g2 = await h2;
  const g3 = await h3;
  const g4 = await h4;
  let all: string[] = [];
  for (const got of [g1, g2, g3, g4]) {
    if (got.startsWith("failed")) console.log(got);
    else if (got !== "") for (const p of got.split(",")) all.push(p.clone());
  }
  let seen = new Set<string>();
  for (const p of all) seen.add(p.clone());
  console.log("raced", all.length, "distinct", seen.size);
  const left = await pool.queryOne<{ n: i64 }>("SELECT count(*) AS n FROM fish_jobs WHERE queue = 'race'");
  if (left !== null) console.log("left", left.n);
}
`;
}

// Where Postgres's binaries are: Homebrew's postgresql@17, else the directory of initdb on PATH.
function pgBin(): string {
  if (existsSync("/opt/homebrew/opt/postgresql@17/bin/initdb")) return "/opt/homebrew/opt/postgresql@17/bin";
  const found = text(spawnSync("sh", ["-c", "command -v initdb"]).stdout).trim();
  return found === "" ? "" : found.slice(0, found.lastIndexOf("/") as i64);
}

test("a real Postgres: claimed in order, retried, dead-lettered, and each job claimed once by racing pools", () => {
  const bin = pgBin();
  if (bin === "") skip("no initdb found, in /opt/homebrew/opt/postgresql@17/bin or on PATH");
  const tmp = scratch("fish-jobs-");
  const binary = built(tmp, "pg", againstPostgres());
  const port = freePort();
  const script = `tmp=$1 bin=$2 port=$3
dir="$tmp/cluster"
"$bin/initdb" -D "$dir" -U fish --auth=trust -E UTF8 --no-locale > "$tmp/initdb.log" 2>&1 || { echo "initdb failed: $(cat "$tmp/initdb.log")"; exit 1; }
LC_ALL=\${LC_ALL:-C} "$bin/pg_ctl" -D "$dir" -o "-p $port -k $tmp -c listen_addresses=127.0.0.1" -l "$tmp/postgres.log" -w start > /dev/null 2>&1 || { echo "pg_ctl start failed: $(cat "$tmp/postgres.log")"; exit 1; }
trap '"$bin/pg_ctl" -D "$dir" -m immediate stop > /dev/null 2>&1' EXIT
"$4" "postgres://fish@127.0.0.1:$port/postgres" 2>&1`;
  const run = spawnSync("sh", ["-c", script, "sh", tmp, bin, `${port}`, binary]);
  removed(tmp);
  same(text(run.stdout), [
    "claimed mail a 1 5",
    "claimed b",
    "none due true",
    "completed true",
    "attempt 1 of 2",
    "attempt 2 of 2",
    "dead resize 2 disk full",
    "retried true",
    "reclaimed 1 2 stale complete false",
    "failed true",
    "backoff waits true",
    "lapsed true [ 'its lease ran out on its last attempt' ]",
    "raced 200 distinct 200",
    "left 0",
    "",
  ].join("\n"), "the program's output");
}, { timeout: 120_000 });
