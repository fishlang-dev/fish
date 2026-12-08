// What withTimeout throws when its future runs past the time it was given, worded as p-timeout's.
export class TimeoutError extends Error {
  ms: i64;
  constructor(ms: i64) {
    super("Promise timed out after " + String(ms) + " milliseconds");
    this.name = "TimeoutError";
    this.ms = ms;
  }
}

// Told apart from any value a future gives, null included, by instanceof.
class Expired {}
async function expire(ms: i64): Promise<Expired> {
  await sleep(ms);
  return new Expired();
}
// Promise.race takes calls, so a future given as a value is awaited in one.
async function settle<T>(future: Promise<T>): Promise<{ value: T }> {
  const value = await future;
  return { value };
}
async function finish(future: Promise<void>): Promise<boolean> {
  await future;
  return true;
}

// What future gives, if it finishes within ms milliseconds; past them it is dropped, which stops
// it at the await it was waiting on, and a TimeoutError is thrown.
export async function withTimeout<T>(future: Promise<T>, ms: i64): Promise<T> throws TimeoutError {
  const r = await Promise.race([settle<T>(future), expire(ms)]);
  if (r instanceof Expired) throw new TimeoutError(ms);
  return r.value;
}

// withTimeout for a future giving nothing: a type parameter can't stand for void yet.
export async function withTimeoutVoid(future: Promise<void>, ms: i64): Promise<void> throws TimeoutError {
  const r = await Promise.race([finish(future), expire(ms)]);
  if (r instanceof Expired) throw new TimeoutError(ms);
}

// The items a mapConcurrent hands out, last first, and how many it has handed out.
type MapQueue<T> = shared<{ queue: Lock<{ left: T[]; taken: i64 }> }>;

// Takes the next item until none is left, giving each result with its item's index.
async function mapWorker<T, R>(work: MapQueue<T>, fn: (item: T) => Promise<R>): Promise<{ index: i64; value: R }[]> {
  let done: { index: i64; value: R }[] = [];
  while (true) {
    const next = work.queue.update((q): { index: i64; item: T } | null => {
      const item = q.left.pop();
      if (item === undefined) return null;
      const index = q.taken;
      q.taken += 1;
      return { index, item };
    });
    if (next === null) break;
    const value = await fn(next.item);
    done.push({ index: next.index, value });
  }
  return done;
}

// fn's results for items, in the items' order, with at most n calls running at once, as p-map's
// concurrency option does: n workers each take the next item as their last call ends. They run as
// one task, interleaved at their awaits; spawn inside fn for work across threads.
export async function mapConcurrent<T, R>(items: T[], n: i64, fn: (item: T) => Promise<R>): Promise<R[]> {
  assert(n >= 1, "mapConcurrent's concurrency must be at least 1");
  const total = items.length as i64;
  let left = items;
  left.reverse();
  const work: MapQueue<T> = shared({ queue: new Lock<{ left: T[]; taken: i64 }>({ left, taken: 0 }) });
  let workers: Promise<{ index: i64; value: R }[]>[] = [];
  for (let w = 0; w < n && w < total; w++) workers.push(mapWorker<T, R>(work.clone(), fn.clone()));
  const parts = await Promise.all(workers);
  let all = parts.flat();
  all.sort((a, b) => b.index - a.index);
  let out: R[] = [];
  while (true) {
    const d = all.pop();
    if (d === undefined) break;
    out.push(d.value);
  }
  return out;
}
