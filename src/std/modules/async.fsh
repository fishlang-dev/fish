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
export async function withTimeout<T>(
  future: Promise<T>,
  ms: i64,
): Promise<T> throws TimeoutError {
  const r = await Promise.race([settle<T>(future), expire(ms)]);
  if (r instanceof Expired) throw new TimeoutError(ms);
  return r.value;
}

// withTimeout for a future giving nothing: a type parameter can't stand for void yet.
export async function withTimeoutVoid(
  future: Promise<void>,
  ms: i64,
): Promise<void> throws TimeoutError {
  const r = await Promise.race([finish(future), expire(ms)]);
  if (r instanceof Expired) throw new TimeoutError(ms);
}

// The items a mapConcurrent hands out, last first, and how many it has handed out.
type MapQueue<T> = shared<{ queue: Lock<{ left: T[]; taken: i64 }> }>;

// The first error a mapConcurrent worker threw, and the stop signal that drops the rest.
type MapFailure<E> = shared<{
  stopped: Atomic<boolean>;
  error: Lock<{ value: E }[]>;
  stop: Channel<boolean>;
}>;

async function mapStopOn(stop: Channel<boolean>): Promise<null> {
  await stop.receive();
  return null;
}

// Takes the next item until none is left or a sibling throws, giving each result with its item's
// index.
async function mapWorker<T, R, E>(
  work: MapQueue<T>,
  failure: MapFailure<E>,
  fn: (item: T) => Promise<R> throws E,
): Promise<{ index: i64; value: R }[]> {
  let done: { index: i64; value: R }[] = [];
  while (true) {
    if (failure.stopped.load()) break;
    const next = work.queue.update((q): { index: i64; item: T } | null => {
      if (q.left.length === 0) return null;
      // Not '!', which would panic on an item that is null.
      const item = q.left.pop() as T;
      const index = q.taken;
      q.taken += 1;
      return { index, item };
    });
    if (next === null) break;
    try {
      const value = await fn(next.item);
      done.push({ index: next.index, value });
    } catch (err) {
      if (!failure.stopped.exchange(true)) {
        failure.error.update((es) => {
          es.push({ value: err });
        });
        failure.stop.close();
      }
      break;
    }
  }
  return done;
}

async function runMapWorkers<T, R, E>(
  work: MapQueue<T>,
  failure: MapFailure<E>,
  n: i64,
  total: i64,
  fn: (item: T) => Promise<R> throws E,
): Promise<{ index: i64; value: R }[][]> {
  let workers: Promise<{ index: i64; value: R }[]>[] = [];
  for (let w = 0; w < n && w < total; w++)
    workers.push(mapWorker<T, R, E>(work.clone(), failure.clone(), fn.clone()));
  return await Promise.all(workers);
}

// fn's results for items, in the items' order, with at most n calls running at once, as p-map's
// concurrency option does: n workers each take the next item as their last call ends. They run as
// one task, interleaved at their awaits; spawn inside fn for work across threads. When one call
// throws, the calls still running are dropped where they wait, no further items are started, and
// the first error is thrown.
export async function mapConcurrent<T, R, E = never>(
  items: T[],
  n: i64,
  fn: (item: T) => Promise<R> throws E,
): Promise<R[]> throws E {
  assert(n >= 1, "mapConcurrent's concurrency must be at least 1");
  const total = items.length as i64;
  let left = items;
  left.reverse();
  const stop = new Channel<boolean>(1);
  const work: MapQueue<T> = shared({
    queue: new Lock<{ left: T[]; taken: i64 }>({ left, taken: 0 }),
  });
  const failure: MapFailure<E> = shared({
    stopped: new Atomic<boolean>(false),
    error: new Lock<{ value: E }[]>([]),
    stop: stop.clone(),
  });
  const parts = await Promise.race([
    runMapWorkers<T, R, E>(work, failure.clone(), n, total, fn),
    mapStopOn(stop),
  ]);
  const failed = failure.error.update((es) => es.pop());
  if (failed !== undefined) throw failed.value;
  if (parts === null) return [];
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

// Pipeline stages over async generators, each written as a call taking the stage before it as
// its first argument, as `source |> buffered(%, 64) |> mapStream(%, 8, fetchOne) |> batched(%, 100)`.
// Every stage holds a bounded number of items, so a slow consumer slows the producer down rather
// than letting items pile up.

// One item on its way through mapStream, with its place in the source.
type StreamSlot<T> = { index: i64; value: T };

// Closes a channel when what feeds it ends, finished, panicked or dropped, so whoever waits on it
// wakes.
class Closing<T> {
  private ch: Channel<T>;
  constructor(ch: Channel<T>) {
    this.ch = ch;
  }
  [Symbol.dispose](): void {
    this.ch.close();
  }
}

// The task that feeds a stage, stopped where it waits when the stage's consumer leaves before the
// end: with nobody left to receive, a send would wait for ever.
class Feeding {
  #task: JoinHandle<void>[];
  #stop: Channel<boolean>;
  constructor(task: JoinHandle<void>, stop: Channel<boolean>) {
    this.#task = [task];
    this.#stop = stop;
  }
  // Waits for the task to end, passing its panic on.
  async done(this: Mut<this>): Promise<void> {
    const task = this.#task.pop();
    if (task !== null) await task;
  }
  // Signals the producer task to leave its `for await` loop cleanly so the source's `finally`
  // runs, rather than aborting it before it can wake.
  stop(this: Mut<this>): void {
    this.#stop.close();
    this.#task.pop();
  }
  [Symbol.dispose](this: Mut<this>): void {
    const task = this.#task.pop();
    if (task !== null) task.abort();
  }
}

async function waitStop(stop: Channel<boolean>): Promise<boolean> {
  await stop.receive();
  return false;
}

async function sendItem<V>(ch: Channel<V>, value: V): Promise<boolean> {
  await ch.send(value);
  return true;
}

async function takeCredit(credits: Channel<boolean>): Promise<boolean> {
  return (await credits.receive()) !== null;
}

async function stopOn(stop: Channel<boolean>): Promise<void> {
  await stop.receive();
}

async function bufferFill<T>(
  source: AsyncGenerator<T>,
  ch: Channel<{ value: T }>,
  stop: Channel<boolean>,
): Promise<void> {
  using _closing = new Closing<{ value: T }>(ch.clone());
  let s = source;
  for await (const value of s) {
    if (stop.isClosed) break;
    const sent = await Promise.race([
      sendItem<{ value: T }>(ch.clone(), { value }),
      waitStop(stop.clone()),
    ]);
    if (!sent) break;
  }
}

// The source's items, read ahead by a task of their own while the consumer works, up to capacity
// items at a time.
export async function* buffered<T>(
  source: AsyncGenerator<T>,
  capacity: i64,
): AsyncGenerator<T> {
  assert(capacity >= 1, "buffered's capacity must be at least 1");
  // Each item wrapped, as a Channel can't carry one that is null.
  const ch = new Channel<{ value: T }>(capacity);
  const stop = new Channel<boolean>(1);
  using producer = new Feeding(
    spawn(bufferFill<T>(source, ch.clone(), stop.clone())),
    stop,
  );
  try {
    while (true) {
      const v = await ch.receive();
      if (v === null) break;
      yield v.value;
    }
    await producer.done();
  } finally {
    producer.stop();
  }
}

// Hands the source's items to the workers, each only once the consumer has made room for it.
async function streamFeed<T>(
  source: AsyncGenerator<T>,
  input: Channel<StreamSlot<T>>,
  credits: Channel<boolean>,
  stop: Channel<boolean>,
): Promise<void> {
  using _closing = new Closing<StreamSlot<T>>(input.clone());
  let s = source;
  let index: i64 = 0;
  for await (const v of s) {
    if (stop.isClosed) break;
    const credit = await Promise.race([
      takeCredit(credits.clone()),
      waitStop(stop.clone()),
    ]);
    if (!credit || stop.isClosed) break;
    const sent = await Promise.race([
      sendItem<StreamSlot<T>>(input.clone(), { index, value: v }),
      waitStop(stop.clone()),
    ]);
    if (!sent) break;
    index++;
  }
}

async function streamWork<T, R>(
  input: Channel<StreamSlot<T>>,
  output: Channel<StreamSlot<R>>,
  fn: (item: T) => Promise<R>,
): Promise<void> {
  while (true) {
    const job = await input.receive();
    if (job === null) break;
    const value = await fn(job.value);
    await output.send({ index: job.index, value });
  }
}

async function runWorkers<T, R>(
  n: i64,
  input: Channel<StreamSlot<T>>,
  output: Channel<StreamSlot<R>>,
  fn: (item: T) => Promise<R>,
): Promise<void> {
  let workers: Promise<void>[] = [];
  for (let w = 0; w < n; w++)
    workers.push(streamWork<T, R>(input.clone(), output.clone(), fn.clone()));
  await Promise.all(workers);
}

async function workUntilStopped<T, R>(
  n: i64,
  input: Channel<StreamSlot<T>>,
  output: Channel<StreamSlot<R>>,
  fn: (item: T) => Promise<R>,
  stop: Channel<boolean>,
): Promise<void> {
  await Promise.race([
    runWorkers<T, R>(n, input, output, fn),
    stopOn(stop),
  ]);
}

async function streamPool<T, R>(
  source: AsyncGenerator<T>,
  n: i64,
  fn: (item: T) => Promise<R>,
  output: Channel<StreamSlot<R>>,
  credits: Channel<boolean>,
  stop: Channel<boolean>,
): Promise<void> {
  using _closing = new Closing<StreamSlot<R>>(output.clone());
  const input = new Channel<StreamSlot<T>>(n);
  await Promise.all([
    streamFeed<T>(source, input.clone(), credits, stop.clone()),
    workUntilStopped<T, R>(n, input, output.clone(), fn, stop),
  ]);
}

// fn's result for each of the source's items, in the source's order, with at most concurrency
// calls running at once. A task of their own runs them; no more than concurrency items are taken
// from the source ahead of the one the consumer waits for.
export async function* mapStream<T, R>(
  source: AsyncGenerator<T>,
  concurrency: i64,
  fn: (item: T) => Promise<R>,
): AsyncGenerator<R> {
  assert(concurrency >= 1, "mapStream's concurrency must be at least 1");
  const output = new Channel<StreamSlot<R>>(concurrency);
  const credits = new Channel<boolean>(concurrency);
  const stop = new Channel<boolean>(1);
  for (let i = 0; i < concurrency; i++) await credits.send(true);
  using running = new Feeding(
    spawn(
      streamPool<T, R>(
        source,
        concurrency,
        fn,
        output.clone(),
        credits.clone(),
        stop.clone(),
      ),
    ),
    stop,
  );
  // Results that came back before the one next in order.
  let waiting: StreamSlot<R>[] = [];
  let next: i64 = 0;
  try {
    while (true) {
      const r = await output.receive();
      if (r === null) break;
      waiting.push(r);
      let found = true;
      while (found) {
        found = false;
        for (let k: usize = 0; k < waiting.length; k++) {
          if (waiting[k].index !== next) continue;
          let taken = waiting.splice(k as i64, 1);
          const ready = taken.pop()!;
          next++;
          found = true;
          await credits.send(true);
          yield ready.value;
          break;
        }
      }
    }
    credits.close();
    await running.done();
  } finally {
    credits.close();
    running.stop();
  }
}

// The source's items in arrays of size, the last holding what is left.
export async function* batched<T>(
  source: AsyncGenerator<T>,
  size: i64,
): AsyncGenerator<T[]> {
  assert(size >= 1, "batched's size must be at least 1");
  let s = source;
  let current: T[] = [];
  for await (const v of s) {
    current.push(v);
    if ((current.length as i64) >= size) {
      yield current;
      current = [];
    }
  }
  if (current.length > 0) yield current;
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
    const run: (arg: A) => void = fn.clone();
    setTimeout(
      (v: A) => {
        if (seen.gen.load() === mine) run(v);
      },
      ms,
      arg,
    );
  };
}

// debounce for an async fn, which runs as a timer's async callback does, on its own.
export function debounceAsync<A>(
  fn: (arg: A) => Promise<void>,
  ms: i64,
): (arg: A) => void {
  const latest: Latest = shared({ gen: new Atomic<i64>(0) });
  return (arg: A) => {
    const mine = latest.gen.add(1) + 1;
    const seen = latest.clone();
    const run = fn.clone();
    setTimeout(
      (v: A) => runIfLatest<A>(seen.clone(), mine, run.clone(), v),
      ms,
      arg,
    );
  };
}

async function runIfLatest<A>(
  seen: Latest,
  mine: i64,
  run: (arg: A) => Promise<void>,
  arg: A,
): Promise<void> {
  if (seen.gen.load() === mine) await run(arg);
}

// When the window a call opened ends, the last call made inside it, and whether a timer waits for it.
type Window<A> = shared<{
  held: Lock<{ until: i64; queued: A[]; armed: boolean }>;
}>;

function newWindow<A>(): Window<A> {
  return shared({
    held: new Lock<{ until: i64; queued: A[]; armed: boolean }>({
      until: 0,
      queued: [],
      armed: false,
    }),
  });
}

// A call outside the window runs now and opens one; inside it, the call replaces any queued one,
// and the first queued arms the timer, waiting the window's rest.
function throttleEnter<A>(
  window: Ref<Window<A>>,
  ms: i64,
  arg: A,
): { lead: A[]; wait: i64 } {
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

// The call queued when the window ends, in an array as its argument may be null, which opens the
// next window.
function throttleLeave<A>(window: Ref<Window<A>>, ms: i64): A[] {
  return window.held.update((w): A[] => {
    w.armed = false;
    const q = w.queued.splice(0);
    if (q.length > 0) w.until = Date.now() + ms;
    return q;
  });
}

// A function running fn at most once every ms milliseconds, as lodash's throttle does with its
// defaults: a call outside the last window runs at once, and the last call made inside it runs as
// the window ends. fn takes one argument, as debounce's does.
export function throttle<A>(fn: (arg: A) => void, ms: i64): (arg: A) => void {
  const window = newWindow<A>();
  const call: (arg: A) => void = fn;
  return (arg: A) => {
    let go = throttleEnter<A>(window, ms, arg);
    if (go.lead.length > 0) call(go.lead.pop() as A);
    if (go.wait <= 0) return;
    const s = window.clone();
    const run = call.clone();
    setTimeout(() => {
      let last = throttleLeave<A>(s, ms);
      if (last.length > 0) run(last.pop() as A);
    }, go.wait);
  };
}

// throttle for an async fn. A call can't start a task, so the leading run starts on the next timer
// tick rather than at once.
export function throttleAsync<A>(
  fn: (arg: A) => Promise<void>,
  ms: i64,
): (arg: A) => void {
  const window = newWindow<A>();
  return (arg: A) => {
    let go = throttleEnter<A>(window, ms, arg);
    if (go.lead.length > 0) {
      const first = go.lead.pop() as A;
      const run = fn.clone();
      setTimeout((v: A) => runAsync<A>(run.clone(), v), 0, first);
    }
    if (go.wait <= 0) return;
    const s = window.clone();
    const run = fn.clone();
    setTimeout(() => throttleTrail<A>(s.clone(), ms, run.clone()), go.wait);
  };
}

async function throttleTrail<A>(
  window: Window<A>,
  ms: i64,
  run: (arg: A) => Promise<void>,
): Promise<void> {
  let last = throttleLeave<A>(window, ms);
  if (last.length > 0) await run(last.pop() as A);
}

async function runAsync<A>(
  run: (arg: A) => Promise<void>,
  arg: A,
): Promise<void> {
  await run(arg);
}

// Shares one in-flight call per key among the callers asking for it together, as Go's
// singleflight.Group does: the first caller's pending runs, and callers arriving while it runs get a
// clone of its value instead of running theirs. Nothing is kept once it ends; std:cache's
// getOrSetAsync keeps values too. Share one between tasks with shared().
export class Singleflight<K, V> {
  // The call in flight per key: gen tells a waiter whether the call it waited on is still the one
  // recorded, done closes when it ends, and value holds what it gave, if it finished. Written out
  // in place, since a type argument inside an alias isn't carried into a class's instances.
  private calls: Lock<{
    gen: i64;
    running: Map<
      K,
      shared<{ gen: i64; done: Channel<boolean>; value: Lock<V[]> }>
    >;
  }> = new Lock<{
    gen: i64;
    running: Map<
      K,
      shared<{ gen: i64; done: Channel<boolean>; value: Lock<V[]> }>
    >;
  }>({
    gen: 0,
    running: new Map<
      K,
      shared<{ gen: i64; done: Channel<boolean>; value: Lock<V[]> }>
    >(),
  });

  // What pending gives, or what the call already running for key gives. A promise runs only once
  // awaited, so pass the call unstarted, as in 'group.run(id, loadUser(id))'. A call dropped before
  // it ends hands the key to a waiter's own pending.
  async run(key: K, pending: Promise<V>): Promise<V> {
    while (true) {
      const found = this.calls.update(
        (
          c,
        ): {
          flight: shared<{
            gen: i64;
            done: Channel<boolean>;
            value: Lock<V[]>;
          }>;
          leads: boolean;
        } => {
          const running = c.running.get(key.clone());
          if (running !== undefined)
            return { flight: running.clone(), leads: false };
          c.gen += 1;
          const flight = shared<{
            gen: i64;
            done: Channel<boolean>;
            value: Lock<V[]>;
          }>({
            gen: c.gen,
            done: new Channel<boolean>(1),
            value: new Lock<V[]>([]),
          });
          c.running.set(key.clone(), flight.clone());
          return { flight, leads: true };
        },
      );
      const flight = found.flight;
      if (found.leads) {
        using _done = new Closing<boolean>(flight.done.clone());
        const value = await pending;
        const kept = value.clone();
        flight.value.update((v) => {
          v.push(kept);
        });
        this.forget(key.clone(), flight.gen);
        return value;
      }
      await flight.done.receive();
      const got = flight.value.update((v) => v.slice());
      if (got.length > 0) return got[0].clone();
      // The call waited on was dropped before it ended: the first waiter back runs its own.
      this.forget(key.clone(), flight.gen);
    }
  }

  private forget(key: K, gen: i64): void {
    this.calls.update((c) => {
      const running = c.running.get(key.clone());
      if (running !== undefined && running.gen === gen) c.running.delete(key);
    });
  }
}

// Collects the keys loaded together into one call of a batch function, as the dataloader package
// does: loads made before the first of them resumes from one yield share a batch, and each gets
// the value at its key's place in what the batch gives. Keys aren't deduplicated or cached; put a
// std:cache Cache in front for that. Share one between tasks with shared().
export class DataLoader<K, V> {
  private fetch: (keys: K[]) => Promise<V[]>;
  // The batch still taking keys, if one is: done closes when its fetch ends, and values holds what
  // the fetch gave once it finished. Written out in place, since a type argument inside an alias
  // isn't carried into a class's instances.
  private open: Lock<
    shared<{ keys: Lock<K[]>; done: Channel<boolean>; values: Lock<V[][]> }>[]
  > = new Lock<
    shared<{ keys: Lock<K[]>; done: Channel<boolean>; values: Lock<V[][]> }>[]
  >([]);

  // fetch gets the batch's keys and must give one value per key, in the keys' order.
  constructor(fetch: (keys: K[]) => Promise<V[]>) {
    this.fetch = fetch;
  }

  // The value for key, from the batch it joins. A batch whose first load is dropped before its
  // fetch ends hands its waiting loads a batch of their own.
  async load(key: K): Promise<V> {
    while (true) {
      const joined = this.open.update(
        (
          o,
        ): {
          batch: shared<{
            keys: Lock<K[]>;
            done: Channel<boolean>;
            values: Lock<V[][]>;
          }>;
          index: i64;
          leads: boolean;
        } => {
          // A first load dropped before its batch was taken leaves it here, ended.
          if (o.length > 0 && o[0].done.isClosed) o.pop();
          const leads = o.length === 0;
          if (leads)
            o.push(
              shared<{
                keys: Lock<K[]>;
                done: Channel<boolean>;
                values: Lock<V[][]>;
              }>({
                keys: new Lock<K[]>([]),
                done: new Channel<boolean>(1),
                values: new Lock<V[][]>([]),
              }),
            );
          const batch = o[0].clone();
          const index = batch.keys.update((ks): i64 => {
            ks.push(key.clone());
            return (ks.length as i64) - 1;
          });
          return { batch, index, leads };
        },
      );
      const batch = joined.batch;
      const index = joined.index;
      if (joined.leads) {
        using _done = new Closing<boolean>(batch.done.clone());
        await yieldNow();
        this.open.update((o) => {
          o.pop();
        });
        const keys = batch.keys.update((ks) => ks.slice());
        const count = keys.length;
        const values = await this.fetch(keys);
        assert(
          values.length === count,
          "a DataLoader's batch function must give one value per key, in the keys' order",
        );
        const kept = values.slice();
        batch.values.update((vs) => {
          vs.push(kept);
        });
        return values[index as usize].clone();
      }
      await batch.done.receive();
      const got = batch.values.update((vs): V[] =>
        vs.length === 0 ? [] : [vs[0][index as usize].clone()],
      );
      if (got.length > 0) return got[0].clone();
    }
  }
}

// Wait schedule between retry attempts in milliseconds: a fixed number, or `{ initial, max }`
// doubling up to `max`.
export type Backoff = i64 | { initial: i64; max: i64 };

export type RetryOptions<E> = {
  attempts?: i64;
  backoff?: Backoff;
  jitter?: boolean;
  retryIf?: (error: Ref<E>) => boolean;
  signal?: AbortSignal;
};

async function retryAttempt<T, E>(
  fn: () => Promise<T> throws E,
): Promise<{ ok: true; value: T } | { ok: false; error: E }> {
  try {
    return { ok: true, value: await fn() };
  } catch (error) {
    return { ok: false, error };
  }
}

function nextRetryDelay(delay: i64, cap: i64): i64 {
  if (delay >= cap) return cap;
  if (delay > cap / 2) return cap;
  return delay * 2;
}

function pickRetryWait(delay: i64, jitter: boolean): i64 {
  if (delay <= 0) return 0;
  if (!jitter) return delay;
  let wait = Math.floor(Math.random() * ((delay as f64) + 1.0)) as i64;
  if (wait < 0) wait = 0;
  if (wait > delay) wait = delay;
  return wait;
}

// Runs `fn`, retrying on failure up to `attempts` total calls (3 by default). `backoff` sets the
// wait limit between attempts (a fixed number or `{ initial, max }` doubling up to `max`); each
// wait is chosen uniformly at random in `[0, limit]` unless `jitter: false`. `retryIf` decides
// whether a thrown error warrants another try. Aborting `signal` stops any wait or drops the
// in-flight call and throws `AbortError`.
export async function retry<T, E = never>(
  fn: () => Promise<T> throws E,
  options?: RetryOptions<E>,
): Promise<T> throws E | AbortError {
  const attempts = options?.attempts ?? 3;
  assert(attempts >= 1, "retry's attempts must be at least 1");
  const jitter = options?.jitter ?? true;
  const retryIf = options?.retryIf;
  const signal = options?.signal;
  let delay: i64 = 0;
  let cap: i64 = 0;
  const backoff = options?.backoff;
  if (backoff !== undefined) {
    if (typeof backoff === "number") {
      assert(backoff >= 0, "retry's backoff must be non-negative");
      delay = backoff;
      cap = backoff;
    } else {
      assert(
        backoff.initial >= 0,
        "retry's backoff.initial must be non-negative",
      );
      assert(backoff.max >= 0, "retry's backoff.max must be non-negative");
      delay = backoff.initial;
      cap = backoff.max;
      if (delay > cap) delay = cap;
    }
  }
  let attempt: i64 = 0;
  while (true) {
    if (signal !== undefined) signal.throwIfAborted();
    attempt += 1;
    let outcome: { ok: true; value: T } | { ok: false; error: E };
    if (signal !== undefined) {
      const r = await select([retryAttempt<T, E>(fn.clone()), signal]);
      outcome = r.value;
    } else {
      outcome = await retryAttempt<T, E>(fn.clone());
    }
    if (outcome.ok) return outcome.value;
    const err = outcome.error;
    if (signal !== undefined) signal.throwIfAborted();
    if (attempt >= attempts) throw err;
    if (retryIf !== undefined && !retryIf(err)) throw err;
    const wait = pickRetryWait(delay, jitter);
    delay = nextRetryDelay(delay, cap);
    if (wait > 0) {
      if (signal !== undefined) await sleep(wait, signal.clone());
      else await sleep(wait);
    }
  }
}

// Thrown by a circuit breaker when the circuit is open or a half-open trial is already running.
export class CircuitOpenError extends Error {
  constructor(message?: string) {
    super(message ?? "Circuit breaker is open");
    this.name = "CircuitOpenError";
  }
}

export type CircuitState = "closed" | "open" | "half-open";

export type CircuitBreakerOptions<E> = {
  failures: i64;
  cooldown: i64;
  failIf?: (error: Ref<E>) => boolean;
};

type CircuitInner = shared<{
  lock: Lock<{
    status: CircuitState;
    consecutiveFailures: i64;
    openedAt: f64;
    trialInFlight: boolean;
    generation: i64;
  }>;
}>;

// Releases the half-open trial slot if the trial call is dropped or exits with an uncounted error,
// so the breaker cannot wedge in half-open.
class CircuitTrialGuard {
  private inner: CircuitInner;
  private gen: i64;
  private settled: boolean = false;
  constructor(inner: CircuitInner, gen: i64) {
    this.inner = inner;
    this.gen = gen;
  }
  settle(this: Mut<this>): void {
    this.settled = true;
  }
  [Symbol.dispose](this: Mut<this>): void {
    if (this.settled) return;
    const gen = this.gen;
    this.inner.lock.update((s) => {
      if (s.generation === gen && s.status === "half-open" && s.trialInFlight) {
        s.trialInFlight = false;
      }
    });
  }
}

// Wraps a fallible async function in a three-state circuit breaker: opens after `failures`
// consecutive counted failures, fails fast with `CircuitOpenError` for `cooldown` milliseconds,
// then lets one trial call decide whether to close or re-open.
export class CircuitBreaker<T, E = never> {
  private fn: () => Promise<T> throws E;
  private failures: i64;
  private cooldown: i64;
  private failIf: (error: Ref<E>) => boolean;
  private inner: CircuitInner;

  constructor(
    fn: () => Promise<T> throws E,
    failures: i64,
    cooldown: i64,
    failIf?: (error: Ref<E>) => boolean,
  ) {
    assert(failures >= 1, "circuitBreaker's failures must be at least 1");
    assert(cooldown >= 0, "circuitBreaker's cooldown must be non-negative");
    this.fn = fn;
    this.failures = failures;
    this.cooldown = cooldown;
    this.failIf = failIf ?? ((_err: Ref<E>): boolean => true);
    this.inner = shared({
      lock: new Lock<{
        status: CircuitState;
        consecutiveFailures: i64;
        openedAt: f64;
        trialInFlight: boolean;
        generation: i64;
      }>({
        status: "closed",
        consecutiveFailures: 0,
        openedAt: 0,
        trialInFlight: false,
        generation: 0,
      }),
    });
  }

  get state(): CircuitState {
    const cooldown = this.cooldown as f64;
    return this.inner.lock.update((s): CircuitState => {
      if (s.status === "open" && performance.now() - s.openedAt >= cooldown) {
        s.status = "half-open";
        s.trialInFlight = false;
      }
      return s.status;
    });
  }

  reset(): void {
    this.inner.lock.update((s) => {
      s.status = "closed";
      s.consecutiveFailures = 0;
      s.openedAt = 0;
      s.trialInFlight = false;
      s.generation += 1;
    });
  }

  async run(): Promise<T> throws E | CircuitOpenError {
    const cooldown = this.cooldown as f64;
    const entered = this.inner.lock.update(
      (s): { allowed: boolean; isTrial: boolean; gen: i64 } => {
        if (s.status === "open") {
          if (performance.now() - s.openedAt < cooldown) {
            return { allowed: false, isTrial: false, gen: s.generation };
          }
          s.status = "half-open";
          s.trialInFlight = true;
          return { allowed: true, isTrial: true, gen: s.generation };
        }
        if (s.status === "half-open") {
          if (s.trialInFlight) {
            return { allowed: false, isTrial: false, gen: s.generation };
          }
          s.trialInFlight = true;
          return { allowed: true, isTrial: true, gen: s.generation };
        }
        return { allowed: true, isTrial: false, gen: s.generation };
      },
    );
    if (!entered.allowed) throw new CircuitOpenError();

    if (entered.isTrial) {
      using guard = new CircuitTrialGuard(this.inner.clone(), entered.gen);
      try {
        const value = await this.fn();
        this.inner.lock.update((s) => {
          if (s.generation === entered.gen) {
            s.status = "closed";
            s.consecutiveFailures = 0;
            s.openedAt = 0;
            s.trialInFlight = false;
          }
        });
        guard.settle();
        return value;
      } catch (err) {
        const counted = this.failIf(err);
        if (counted) {
          this.inner.lock.update((s) => {
            if (s.generation === entered.gen) {
              s.status = "open";
              s.openedAt = performance.now();
              s.trialInFlight = false;
            }
          });
          guard.settle();
        }
        throw err;
      }
    }

    try {
      const value = await this.fn();
      this.inner.lock.update((s) => {
        if (s.generation === entered.gen && s.status === "closed") {
          s.consecutiveFailures = 0;
        }
      });
      return value;
    } catch (err) {
      const counted = this.failIf(err);
      if (counted) {
        const threshold = this.failures;
        this.inner.lock.update((s) => {
          if (s.generation === entered.gen && s.status === "closed") {
            s.consecutiveFailures += 1;
            if (s.consecutiveFailures >= threshold) {
              s.status = "open";
              s.openedAt = performance.now();
              s.trialInFlight = false;
            }
          }
        });
      }
      throw err;
    }
  }
}

export function circuitBreaker<T, E = never>(
  fn: () => Promise<T> throws E,
  options: CircuitBreakerOptions<E>,
): CircuitBreaker<T, E> {
  return new CircuitBreaker<T, E>(
    fn,
    options.failures,
    options.cooldown,
    options.failIf,
  );
}
