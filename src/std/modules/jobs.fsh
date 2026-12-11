declare function fsh_rt_random_fill(at: MutPtr<u8>, count: usize): void;

// Jobs in a database table, fish_jobs, made when a queue opens and finds it missing: std:postgres's
// PostgresQueue claims them with FOR UPDATE SKIP LOCKED, std:sqlite's SqliteQueue inside a
// BEGIN IMMEDIATE transaction. A job is tried until it completes or its attempts are spent, then
// kept as a dead letter with its last error.

// A job a worker claimed: run it, then complete or fail it. attempts counts this one.
export type Job = {
  id: i64;
  queue: string;
  payload: string;
  attempts: i64;
  maxAttempts: i64;
};

// A job that used up its attempts, with the error its last one failed with.
export type DeadJob = {
  id: i64;
  queue: string;
  payload: string;
  attempts: i64;
  error: string;
};

// How long a claim hides a job before another worker may claim it again (ms, default five
// minutes), and the first retry's delay (ms, default a second), doubling with each attempt up to
// an hour.
export type QueueOptions = { lease?: i64; backoff?: i64 };

// How long a job waits before it is due (ms, default none), and how many times it may be tried
// (default 5).
export type EnqueueOptions = { delay?: i64; maxAttempts?: i64 };

// A queue's options with their defaults filled in.
export type QueueSettings = { lease: i64; backoff: i64 };

const MAX_BACKOFF: i64 = 3_600_000;

// The error a job whose lease ran out on its last attempt is dead-lettered with.
export const __LEASE_LAPSED = "its lease ran out on its last attempt";

export function __queueSettings(
  options: Ref<QueueOptions>,
): QueueSettings throws TypeError {
  const lease = options.lease ?? 300_000;
  const backoff = options.backoff ?? 1000;
  if (lease < 0) throw new TypeError("a queue's lease can't be negative");
  if (backoff < 0) throw new TypeError("a queue's backoff can't be negative");
  return { lease, backoff };
}

export type JobSettings = { delay: i64; maxAttempts: i64 };

export function __jobSettings(
  options: Ref<EnqueueOptions>,
): JobSettings throws TypeError {
  const delay = options.delay ?? 0;
  const maxAttempts = options.maxAttempts ?? 5;
  if (delay < 0) throw new TypeError("a job's delay can't be negative");
  if (maxAttempts < 1)
    throw new TypeError("a job needs maxAttempts of at least 1");
  return { delay, maxAttempts };
}

// The delay before the retry after attempt n: backoff, doubled for each attempt after the first.
export function __retryDelay(backoff: i64, attempts: i64): i64 {
  let delay = backoff;
  for (let i: i64 = 1; i < attempts && delay < MAX_BACKOFF; i++)
    delay = delay * 2;
  return delay < MAX_BACKOFF ? delay : MAX_BACKOFF;
}

// A random token naming one claim, in hex.
export function __claimToken(): string {
  let bytes: u8[] = new Array(16).fill(0 as u8);
  unsafe {
    fsh_rt_random_fill(mutPtrOf(bytes[0]), 16);
  }
  let out = "";
  for (const b of bytes) out += (b as i64).toString(16).padStart(2, "0");
  return out;
}
