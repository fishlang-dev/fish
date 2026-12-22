// What a reader's read() gives: a value, or the end of the stream, as a generator's next() does.
type ReadableStreamReadResult<T> = { done: true } | { done: false; value: T };

// A stream's state, shared by the stream, its reader and its controller: the generator its
// values come from, whether a reader holds it, and for a stream made from an underlying source,
// the values queued and not yet read, its state (0 open, 1 close requested, 2 errored, 3 closed),
// the error it reported, its cancel callback, the one-shot channel a reader waiting on an empty
// queue is woken through, and how many enqueued values no read has taken yet. Written out in place rather than named, and one level deep, since a type
// argument inside an alias or a shared inside a shared isn't carried into a generic class's
// instances.
class ReadableStream<T> {
  // For a branch tee() made, or the stream pipeThrough gave, the error its source failed with,
  // which a read of this stream throws too: kept beside the state, not in it, so the generator
  // holds no handle to its own stream.
  private teeFailure: shared<{ failed: Lock<string[]> }>[] = [];
  private state: shared<{
    source: Lock<Dyn<AsyncGenerator<T>>[]>;
    locked: Atomic<i64>;
    items: Lock<T[]>;
    closed: Atomic<i64>;
    failure: Lock<Error[]>;
    cancel: Lock<((reason: string) => void)[]>;
    wake: Lock<Channel<boolean>[]>;
    unread: Atomic<i64>;
  }>;

  constructor(source?: UnderlyingSource<T>) {
    const generators: Dyn<AsyncGenerator<T>>[] = [];
    const cancels: ((reason: string) => void)[] = [];
    this.state = shared<{
      source: Lock<Dyn<AsyncGenerator<T>>[]>;
      locked: Atomic<i64>;
      items: Lock<T[]>;
      closed: Atomic<i64>;
      failure: Lock<Error[]>;
      cancel: Lock<((reason: string) => void)[]>;
      wake: Lock<Channel<boolean>[]>;
      unread: Atomic<i64>;
    }>({
      source: new Lock(generators),
      locked: new Atomic(0),
      items: new Lock<T[]>([]),
      closed: new Atomic(0),
      failure: new Lock<Error[]>([]),
      cancel: new Lock(cancels),
      wake: new Lock<Channel<boolean>[]>([]),
      unread: new Atomic(0),
    });
    if (source !== null) {
      const start = source.start;
      const pull = source.pull;
      const cancel = source.cancel;
      if (cancel !== null) this.state.cancel.update((c) => c.push(cancel));
      const controller = new ReadableStreamDefaultController<T>(
        this.state.clone(),
      );
      this.state.source.update((g) =>
        g.push(__streamPulled<T>(start, pull, controller)),
      );
    }
  }

  // A stream of what the generator yields, as ReadableStream.from reads an async iterable.
  static from<V>(generator: AsyncGenerator<V>): ReadableStream<V> {
    let stream = new ReadableStream<V>();
    stream.state.source.update((g) => g.push(generator));
    return stream;
  }

  // Whether a reader holds the stream, so no other can read it.
  get locked(): boolean {
    return this.state.locked.load() === 1;
  }

  // A reader of the stream, which locks it until the reader lets it go.
  getReader(): ReadableStreamDefaultReader<T> throws TypeError {
    if (this.state.locked.load() === 1)
      throw new TypeError(
        "this ReadableStream is locked to a reader; release it with 'reader.releaseLock()' first",
      );
    this.state.locked.store(1);
    return new ReadableStreamDefaultReader<T>(this.__handle());
  }

  // Ends the stream without reading the rest, running its source's cancel.
  async cancel(reason?: string): Promise<void> throws TypeError {
    if (this.state.locked.load() === 1)
      throw new TypeError(
        "a locked ReadableStream can't be cancelled; cancel it through its reader",
      );
    this.__cancel(reason ?? "");
  }

  // A second handle on the same stream, which a reader, a controller or a pipe in another task
  // reads and changes it through.
  __handle(): ReadableStream<T> {
    let stream = new ReadableStream<T>();
    stream.state = this.state.clone();
    stream.teeFailure = this.teeFailure.clone();
    return stream;
  }

  // The generator, taken out while a read runs it, since a lock can't be held across an await.
  __pop(): Dyn<AsyncGenerator<T>> | null {
    return this.state.source.update((s) => s.pop());
  }

  __push(g: Dyn<AsyncGenerator<T>>) {
    this.state.source.update((s) => s.push(g));
  }

  __lock(): void throws TypeError {
    if (this.state.locked.load() === 1)
      throw new TypeError(
        "this ReadableStream is locked to a reader; release it with 'reader.releaseLock()' first",
      );
    this.state.locked.store(1);
  }

  // Throws the error the stream's source reported through its controller, if it did.
  __failed(): void throws Error {
    const failed = this.state.failure.update((f) =>
      f.length > 0 ? f[0]!.message : null,
    );
    if (failed !== null) throw new Error(failed);
    for (const t of this.teeFailure) {
      const upstream = t.failed.update((f) =>
        f.length > 0 ? f[0]!.clone() : null,
      );
      if (upstream !== null) throw new Error(upstream);
    }
  }

  // Drops the stream's generator unread and runs its source's cancel, once.
  __cancel(reason: string) {
    this.state.source.update((s) => {
      while (s.length > 0) s.pop();
    });
    if (this.state.closed.compareExchange(0, 3) !== 0)
      this.state.closed.compareExchange(1, 3);
    const woken = this.state.wake.update((w) => w.pop());
    if (woken !== null) woken.settle(true);
    const cancel = this.state.cancel.update((c) => c.pop());
    if (cancel !== null) cancel(reason);
  }

  __unlock() {
    this.state.locked.store(0);
  }

  // A controller of the stream, which a transform stream's writable side feeds it through: only
  // for a stream made from an underlying source, whose generator reads what is queued.
  __controller(): ReadableStreamDefaultController<T> {
    return new ReadableStreamDefaultController<T>(this.state.clone());
  }

  // What 'for await' over the stream reads, which locks it for good: the generator itself. A
  // loop can't catch, so reading a locked stream this way panics, where JavaScript throws.
  __values(): Dyn<AsyncGenerator<T>> {
    assert(
      this.state.locked.load() === 0,
      "this ReadableStream is locked to a reader, so 'for await' can't read it; release the reader's lock first",
    );
    this.state.locked.store(1);
    const g = this.state.source.update((s) => s.pop());
    if (g === null) return __streamNone<T>();
    return g;
  }

  // Writes each value into the destination, closing it at the end; a failure on either side
  // aborts the destination and is thrown here.
  async pipeTo(
    dest: Ref<WritableStream<T>>,
  ): Promise<void> throws Error | TypeError {
    await __streamPipe<T>(this, dest);
  }

  // Two streams that each give every value this one gives, so one can be hashed, logged or cached
  // while the other is forwarded. This stream is locked to them. A value read through one branch
  // is cloned into the other's queue until that branch reads it, so a branch read slowly, or not
  // at all, holds what the other has read past; an error this stream fails with reaches both.
  tee(): [ReadableStream<T>, ReadableStream<T>] throws TypeError {
    this.__lock();
    const tee = shared<{ left: Lock<T[]>; right: Lock<T[]>; gate: Semaphore }>({
      left: new Lock<T[]>([]),
      right: new Lock<T[]>([]),
      gate: new Semaphore(1),
    });
    const failure = shared<{ failed: Lock<string[]> }>({
      failed: new Lock<string[]>([]),
    });
    let a = ReadableStream.from<T>(
      __streamBranch<T>(this.__handle(), tee.clone(), failure.clone(), 0),
    );
    a.teeFailure.push(failure.clone());
    let b = ReadableStream.from<T>(
      __streamBranch<T>(this.__handle(), tee, failure.clone(), 1),
    );
    b.teeFailure.push(failure);
    return [a, b];
  }

  // The pair's readable side, with this stream piped into its writable side once it is read.
  pipeThrough<U>(pair: {
    writable: WritableStream<T>;
    readable: ReadableStream<U>;
  }): ReadableStream<U> {
    const writable = pair.writable;
    const readable = pair.readable;
    const failure = shared<{ failed: Lock<string[]> }>({
      failed: new Lock<string[]>([]),
    });
    let through = ReadableStream.from<U>(
      __streamThrough<T, U>(
        this.__handle(),
        writable,
        readable,
        failure.clone(),
      ),
    );
    through.teeFailure.push(failure);
    return through;
  }
}

async function* __streamNone<T>(): AsyncGenerator<T> {}

// The readable side of a pair, with the pipe into its writable side started on the first read,
// where a task can be spawned. A generator a stream holds can't throw, so the error the readable
// side fails with is kept where a read of the stream pipeThrough gave looks for it.
async function* __streamThrough<T, U>(
  from: ReadableStream<T>,
  to: WritableStream<T>,
  out: ReadableStream<U>,
  failure: shared<{ failed: Lock<string[]> }>,
): AsyncGenerator<U> {
  const _piping = spawn(__streamPiped<T>(from, to));
  while (true) {
    try {
      const r = await __streamRead<U>(out);
      if (r.done === true) return;
      yield r.value;
    } catch (e) {
      const message = e.message.clone();
      failure.failed.update((f) => {
        if (f.length === 0) f.push(message);
      });
      return;
    }
  }
}

// A pipe run for its effect: its failure has already aborted the destination.
async function __streamPiped<T>(
  from: ReadableStream<T>,
  to: WritableStream<T>,
): Promise<void> {
  try {
    await __streamPipe<T>(from, to);
  } catch (_e) {}
}

// The value a tee's branch has queued for it, if any.
function __streamTaken<T>(
  tee: Ref<shared<{ left: Lock<T[]>; right: Lock<T[]>; gate: Semaphore }>>,
  side: i64,
): T | null {
  if (side === 0) return tee.left.update((q) => q.shift());
  return tee.right.update((q) => q.shift());
}

// A tee branch's next value, read from the source by one branch at a time: what the other branch
// queued for it while it waited for its turn, or the source's next, cloned into the other's queue.
async function __streamTeeRead<T>(
  source: Ref<ReadableStream<T>>,
  tee: Ref<shared<{ left: Lock<T[]>; right: Lock<T[]>; gate: Semaphore }>>,
  side: i64,
): Promise<ReadableStreamReadResult<T>> throws Error {
  const _turn = await tee.gate.acquire();
  const queued = __streamTaken<T>(tee, side);
  if (queued !== null) return { done: false, value: queued };
  const r = await __streamRead<T>(source);
  if (r.done === true) return r;
  const copy = r.value.clone();
  if (side === 0) tee.right.update((q) => q.push(copy));
  else tee.left.update((q) => q.push(copy));
  return r;
}

// One of a tee's branches. A generator a stream holds can't throw, so the source's error is kept
// where both branches' reads look for it, and the branch ends.
async function* __streamBranch<T>(
  source: ReadableStream<T>,
  tee: shared<{ left: Lock<T[]>; right: Lock<T[]>; gate: Semaphore }>,
  failure: shared<{ failed: Lock<string[]> }>,
  side: i64,
): AsyncGenerator<T> {
  while (true) {
    const queued = __streamTaken<T>(tee, side);
    if (queued !== null) {
      yield queued;
      continue;
    }
    try {
      const r = await __streamTeeRead<T>(source, tee, side);
      if (r.done === true) return;
      yield r.value;
    } catch (e) {
      const message = e.message.clone();
      failure.failed.update((f) => {
        if (f.length === 0) f.push(message);
      });
      return;
    }
  }
}

// Generic code awaits these free functions rather than a stream's async methods, which
// code generation can't yet reach from inside another generic body.

// A stream's next value, or its end; an error its source reported is thrown here.
async function __streamRead<T>(
  s: Ref<ReadableStream<T>>,
): Promise<ReadableStreamReadResult<T>> throws Error {
  const taken = s.__pop();
  if (taken === null) {
    s.__failed();
    return { done: true };
  }
  let g = taken;
  const step = await g.next();
  s.__push(g);
  if (step.done === false) return { done: false, value: step.value };
  s.__failed();
  return { done: true };
}

// Writes each of a stream's values into the destination and closes it; a failure aborts the
// destination and is thrown.
async function __streamPipe<T>(
  from: Ref<ReadableStream<T>>,
  to: Ref<WritableStream<T>>,
): Promise<void> throws Error | TypeError {
  from.__lock();
  try {
    to.__lock();
  } catch (e) {
    from.__unlock();
    throw e;
  }
  try {
    while (true) {
      const r = await __streamRead<T>(from);
      if (r.done === true) break;
      to.__write(r.value);
    }
  } catch (e) {
    to.__abort(e.message);
    to.__unlock();
    from.__unlock();
    throw e;
  }
  to.__close();
  to.__unlock();
  from.__unlock();
}

class ReadableStreamDefaultReader<T> {
  private stream: ReadableStream<T>;
  private released: boolean = false;

  constructor(stream: ReadableStream<T>) {
    this.stream = stream;
  }

  // The stream's next value, or its end; an error its source reported is thrown here.
  async read(): Promise<ReadableStreamReadResult<T>> throws Error | TypeError {
    if (this.released)
      throw new TypeError(
        "this reader has released its lock, so it can't read",
      );
    const r = await __streamRead<T>(this.stream);
    return r;
  }

  // Ends the stream without reading the rest, running its source's cancel.
  async cancel(reason?: string): Promise<void> throws TypeError {
    if (this.released)
      throw new TypeError(
        "this reader has released its lock, so it can't cancel the stream",
      );
    this.stream.__cancel(reason ?? "");
  }

  // Lets the stream go, so another reader can take it.
  releaseLock(this: Mut<this>) {
    if (this.released) return;
    this.released = true;
    this.stream.__unlock();
  }
}

// What a writable stream's sink is given: each chunk to write, then close at the end, or abort
// with the reason when the pipe or writer gives up.
// Plain functions, not async ones: a function stored in an object can't be async yet.
type UnderlyingSink<T> = {
  write?: (chunk: T) => void;
  close?: () => void;
  abort?: (reason: string) => void;
};

// A destination values are written into through a writer, one at a time.
class WritableStream<T> {
  private sink: shared<{
    write: Lock<((chunk: T) => void)[]>;
    close: Lock<(() => void)[]>;
    abort: Lock<((reason: string) => void)[]>;
    locked: Atomic<i64>;
    closed: Atomic<i64>;
  }>;

  constructor(sink?: UnderlyingSink<T>) {
    let writes: ((chunk: T) => void)[] = [];
    let closes: (() => void)[] = [];
    let aborts: ((reason: string) => void)[] = [];
    if (sink !== null) {
      const write = sink.write;
      if (write !== null) writes.push(write);
      const close = sink.close;
      if (close !== null) closes.push(close);
      const abort = sink.abort;
      if (abort !== null) aborts.push(abort);
    }
    this.sink = shared<{
      write: Lock<((chunk: T) => void)[]>;
      close: Lock<(() => void)[]>;
      abort: Lock<((reason: string) => void)[]>;
      locked: Atomic<i64>;
      closed: Atomic<i64>;
    }>({
      write: new Lock(writes),
      close: new Lock(closes),
      abort: new Lock(aborts),
      locked: new Atomic(0),
      closed: new Atomic(0),
    });
  }

  get locked(): boolean {
    return this.sink.locked.load() === 1;
  }

  __lock(): void throws TypeError {
    if (this.sink.locked.load() === 1)
      throw new TypeError(
        "this WritableStream is locked to a writer; release it with 'writer.releaseLock()' first",
      );
    this.sink.locked.store(1);
  }

  __unlock() {
    this.sink.locked.store(0);
  }

  __write(chunk: T) {
    if (this.sink.closed.load() === 1) return;
    const write = this.sink.write.update((w) =>
      w.length > 0 ? w[0]!.clone() : null,
    );
    if (write !== null) write(chunk);
  }

  __close() {
    if (this.sink.closed.load() === 1) return;
    this.sink.closed.store(1);
    const close = this.sink.close.update((c) => c.pop());
    if (close !== null) close();
  }

  __abort(reason: string) {
    if (this.sink.closed.load() === 1) return;
    this.sink.closed.store(1);
    const abort = this.sink.abort.update((a) => a.pop());
    if (abort !== null) abort(reason);
  }

  // A writer of the stream, which locks it until the writer lets it go.
  getWriter(): WritableStreamDefaultWriter<T> throws TypeError {
    if (this.sink.locked.load() === 1)
      throw new TypeError(
        "this WritableStream is locked to a writer; release it with 'writer.releaseLock()' first",
      );
    this.sink.locked.store(1);
    return new WritableStreamDefaultWriter<T>(this.sink.clone());
  }
}

class WritableStreamDefaultWriter<T> {
  private sink: shared<{
    write: Lock<((chunk: T) => void)[]>;
    close: Lock<(() => void)[]>;
    abort: Lock<((reason: string) => void)[]>;
    locked: Atomic<i64>;
    closed: Atomic<i64>;
  }>;
  private released: boolean = false;

  constructor(
    sink: shared<{
      write: Lock<((chunk: T) => void)[]>;
      close: Lock<(() => void)[]>;
      abort: Lock<((reason: string) => void)[]>;
      locked: Atomic<i64>;
      closed: Atomic<i64>;
    }>,
  ) {
    this.sink = sink;
  }

  // Hands the chunk to the sink's write, waiting until it has taken it.
  async write(chunk: T): Promise<void> throws TypeError {
    if (this.released)
      throw new TypeError(
        "this writer has released its lock, so it can't write",
      );
    if (this.sink.closed.load() === 1)
      throw new TypeError(
        "this WritableStream is closed, so nothing more can be written",
      );
    const write = this.sink.write.update((w) =>
      w.length > 0 ? w[0]!.clone() : null,
    );
    if (write !== null) write(chunk);
  }

  // Ends the stream, running the sink's close once.
  async close(): Promise<void> throws TypeError {
    if (this.released)
      throw new TypeError(
        "this writer has released its lock, so it can't close the stream",
      );
    if (this.sink.closed.load() === 1) return;
    this.sink.closed.store(1);
    const close = this.sink.close.update((c) => c.pop());
    if (close !== null) close();
  }

  // Gives the stream up, running the sink's abort with the reason once.
  abort(reason?: string): void throws TypeError {
    if (this.released)
      throw new TypeError(
        "this writer has released its lock, so it can't abort the stream",
      );
    if (this.sink.closed.load() === 1) return;
    this.sink.closed.store(1);
    const abort = this.sink.abort.update((a) => a.pop());
    if (abort !== null) abort(reason ?? "");
  }

  releaseLock(this: Mut<this>) {
    if (this.released) return;
    this.released = true;
    this.sink.locked.store(0);
  }
}

// What an underlying source's callbacks are given: start once before the first read, pull when
// the queue is empty, and cancel with its reason when a reader cancels.
// Plain functions, not async ones: a function stored in an object can't be async yet.
type UnderlyingSource<T> = {
  start?: (controller: ReadableStreamDefaultController<T>) => void;
  pull?: (controller: ReadableStreamDefaultController<T>) => void;
  cancel?: (reason: string) => void;
};

// What a source queues values through. The queue is unbounded and enqueue never waits: a source
// held back reads the queue's emptiness through pull being called only when nothing is queued.
// It holds the stream's state itself, so the copy each callback is given makes no stream.
class ReadableStreamDefaultController<T> {
  private state: shared<{
    source: Lock<Dyn<AsyncGenerator<T>>[]>;
    locked: Atomic<i64>;
    items: Lock<T[]>;
    closed: Atomic<i64>;
    failure: Lock<Error[]>;
    cancel: Lock<((reason: string) => void)[]>;
    wake: Lock<Channel<boolean>[]>;
    unread: Atomic<i64>;
  }>;

  constructor(
    state: shared<{
      source: Lock<Dyn<AsyncGenerator<T>>[]>;
      locked: Atomic<i64>;
      items: Lock<T[]>;
      closed: Atomic<i64>;
      failure: Lock<Error[]>;
      cancel: Lock<((reason: string) => void)[]>;
      wake: Lock<Channel<boolean>[]>;
      unread: Atomic<i64>;
    }>,
  ) {
    this.state = state;
  }

  // Queuing into a closed stream panics, where JavaScript throws, so a source's callbacks
  // needn't declare a throw.
  enqueue(chunk: T) {
    // The queue's lock is held from the check to the push, and by close, so a value is either
    // read or refused.
    const state = this.state.clone();
    const open = this.state.items.update((xs) => {
      if (state.closed.load() !== 0) return false;
      state.unread.add(1);
      xs.push(chunk);
      return true;
    });
    assert(
      open,
      "this ReadableStream is closed, so nothing more can be enqueued",
    );
    this.__wake();
  }

  // Asks the stream to close once what is queued has been read, as WHATWG's close does: until
  // then an error still wins. A stream already closing, closed or errored stays as it is.
  close() {
    const state = this.state.clone();
    this.state.items.update((_xs) => {
      if (state.closed.compareExchange(0, 1) === 0 && state.unread.load() === 0)
        state.closed.compareExchange(1, 3);
    });
    this.__wake();
  }

  // Ends the stream with an error, which its reader's next read throws; only a stream not yet
  // closed or errored errors, as WHATWG has it. The state turns errored under the failure's
  // lock, so a reader that sees it finds the error.
  error(e: Error) {
    const state = this.state.clone();
    const errored = this.state.failure.update((f) => {
      const was = state.closed.compareExchange(0, 2);
      if (was !== 0 && (was !== 1 || state.closed.compareExchange(1, 2) !== 1))
        return false;
      f.push(e);
      return true;
    });
    if (!errored) return;
    this.state.items.update((xs) => {
      while (xs.length > 0) xs.pop();
    });
    this.__wake();
  }

  __copy(): ReadableStreamDefaultController<T> {
    return new ReadableStreamDefaultController<T>(this.state.clone());
  }

  // Everything queued, taken out last first, so the reader pops them in order.
  __drain(): T[] {
    return this.state.items.update((xs) => {
      let out: T[] = [];
      while (xs.length > 0) out.push(xs.pop()!);
      return out;
    });
  }

  // 0 while open, 1 once close is requested, 2 once errored, 3 once closed or cancelled.
  __closed(): i64 {
    return this.state.closed.load();
  }

  // A value handed to a read: the last one left after a close request closes the stream.
  __took() {
    if (this.state.unread.sub(1) === 1) this.state.closed.compareExchange(1, 3);
  }

  __empty(): boolean {
    return this.state.items.update((xs) => xs.length === 0);
  }

  // A one-shot channel the next enqueue, close, error or cancel settles, replacing any earlier.
  __waiter(): Channel<boolean> {
    const waiter = new Channel<boolean>(1);
    const kept = waiter.clone();
    this.state.wake.update((w) => {
      while (w.length > 0) w.pop();
      w.push(kept);
    });
    return waiter;
  }

  __wake() {
    const woken = this.state.wake.update((w) => w.pop());
    if (woken !== null) woken.settle(true);
  }
}

// A source's values as a generator: start first, then each queued value, pulling for more when
// none is queued, until the source closes or errors. The queue is drained a batch at a time into
// a local stack, so a value is taken in constant time.
async function* __streamPulled<T>(
  start: ((controller: ReadableStreamDefaultController<T>) => void) | null,
  pull: ((controller: ReadableStreamDefaultController<T>) => void) | null,
  controller: ReadableStreamDefaultController<T>,
): AsyncGenerator<T> {
  if (start !== null) start(controller.__copy());
  let queued: T[] = [];
  while (true) {
    if (queued.length === 0) queued = controller.__drain();
    if (queued.length > 0) {
      // An error drops what was queued, the batch taken out included.
      if (controller.__closed() === 2) return;
      controller.__took();
      yield queued.pop()!;
      continue;
    }
    if (controller.__closed() !== 0) return;
    if (pull !== null) pull(controller.__copy());
    // The waiter is in place before the queue is looked at, so an enqueue from another task
    // between the two still wakes it.
    const waiter = controller.__waiter();
    if (controller.__closed() === 0 && controller.__empty())
      await waiter.receive();
  }
}
