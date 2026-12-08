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

// Counts calls, so a timer knows whether a later call has come since it was set.
type Latest = shared<{ gen: Atomic<i64> }>;

// A function running fn with its last argument once ms milliseconds pass with no further call, as
// lodash's debounce does with its defaults. fn takes one argument; for none, give it a null one, as
// in 'debounce<null>(() => save(), 500)', called as 'saveSoon(null)'.
export function debounce<A>(fn: (arg: A) => void, ms: i64): (arg: A) => void {
  const latest: Latest = shared({ gen: new Atomic<i64>(0) });
  return (arg: A) => {
    const mine = latest.gen.add(1) + 1;
    const seen = latest.clone();
    const run = fn.clone();
    setTimeout((v: A) => { if (seen.gen.load() === mine) run(v); }, ms, arg);
  };
}

// debounce for an async fn, which runs as a timer's async callback does, on its own.
export function debounceAsync<A>(fn: (arg: A) => Promise<void>, ms: i64): (arg: A) => void {
  const latest: Latest = shared({ gen: new Atomic<i64>(0) });
  return (arg: A) => {
    const mine = latest.gen.add(1) + 1;
    const seen = latest.clone();
    const run = fn.clone();
    setTimeout((v: A) => runIfLatest<A>(seen.clone(), mine, run.clone(), v), ms, arg);
  };
}

async function runIfLatest<A>(seen: Latest, mine: i64, run: (arg: A) => Promise<void>, arg: A): Promise<void> {
  if (seen.gen.load() === mine) await run(arg);
}

// When the window a call opened ends, the last call made inside it, and whether a timer waits for it.
type Window<A> = shared<{ held: Lock<{ until: i64; queued: A[]; armed: boolean }> }>;

function newWindow<A>(): Window<A> {
  return shared({ held: new Lock<{ until: i64; queued: A[]; armed: boolean }>({ until: 0, queued: [], armed: false }) });
}

// A call outside the window runs now and opens one; inside it, the call replaces any queued one,
// and the first queued arms the timer, waiting the window's rest.
function throttleEnter<A>(window: Ref<Window<A>>, ms: i64, arg: A): { lead: A[]; wait: i64 } {
  const now = Date.now();
  return window.held.update((w): { lead: A[]; wait: i64 } => {
    if (!w.armed && now >= w.until) {
      w.until = now + ms;
      return { lead: [arg], wait: 0 };
    }
    w.queued = [arg];
    if (w.armed) return { lead: [], wait: 0 };
    w.armed = true;
    return { lead: [], wait: w.until - now };
  });
}

// The call queued when the window ends, which opens the next window.
function throttleLeave<A>(window: Ref<Window<A>>, ms: i64): A | undefined {
  return window.held.update((w): A | undefined => {
    w.armed = false;
    const q = w.queued.pop();
    if (q !== undefined) w.until = Date.now() + ms;
    return q;
  });
}

// A function running fn at most once every ms milliseconds, as lodash's throttle does with its
// defaults: a call outside the last window runs at once, and the last call made inside it runs as
// the window ends. fn takes one argument, as debounce's does.
export function throttle<A>(fn: (arg: A) => void, ms: i64): (arg: A) => void {
  const window = newWindow<A>();
  return (arg: A) => {
    let go = throttleEnter<A>(window, ms, arg);
    const first = go.lead.pop();
    if (first !== undefined) fn(first);
    if (go.wait <= 0) return;
    const s = window.clone();
    const run = fn.clone();
    setTimeout(() => {
      const last = throttleLeave<A>(s, ms);
      if (last !== undefined) run(last);
    }, go.wait);
  };
}

// throttle for an async fn. A call can't start a task, so the leading run starts on the next timer
// tick rather than at once.
export function throttleAsync<A>(fn: (arg: A) => Promise<void>, ms: i64): (arg: A) => void {
  const window = newWindow<A>();
  return (arg: A) => {
    let go = throttleEnter<A>(window, ms, arg);
    const first = go.lead.pop();
    if (first !== undefined) {
      const run = fn.clone();
      setTimeout((v: A) => runAsync<A>(run.clone(), v), 0, first);
    }
    if (go.wait <= 0) return;
    const s = window.clone();
    const run = fn.clone();
    setTimeout(() => throttleTrail<A>(s.clone(), ms, run.clone()), go.wait);
  };
}

async function throttleTrail<A>(window: Window<A>, ms: i64, run: (arg: A) => Promise<void>): Promise<void> {
  const last = throttleLeave<A>(window, ms);
  if (last !== undefined) await run(last);
}

async function runAsync<A>(run: (arg: A) => Promise<void>, arg: A): Promise<void> {
  await run(arg);
}
