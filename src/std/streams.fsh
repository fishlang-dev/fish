// What a reader's read() gives: a value, or the end of the stream, as a generator's next() does.
type ReadableStreamReadResult<T> = { done: true } | { done: false; value: T };

// What a stream's values come from: the errors its source, or one further back, ended with, and
// whether all of them are at hand, as a file's are. A generator can't throw into the stream it feeds,
// so a stream made from another keeps the other's, and whoever reads to an end can tell it from a cut.
type __streamOrigin = {
  failed: shared<{ failed: Lock<string[]> }>[];
  ready: boolean;
};

// The error a stream's source ended with, or null.
function __streamBroken(origin: Ref<__streamOrigin>): string | null {
  for (const t of origin.failed) {
    const message = t.failed.update((f) =>
      f.length > 0 ? f[0]!.clone() : null,
    );
    if (message !== null) return message;
  }
  return null;
}

// Where a stream's failure is kept.
function __streamCell(): shared<{ failed: Lock<string[]> }> {
  return shared<{ failed: Lock<string[]> }>({ failed: new Lock<string[]>([]) });
}

declare function fsh_rt_unwinding(): Ptr<u8>;

// The reason of the panic a disposer runs for, or null where it runs for an ordinary drop.
function __streamPanic(): string | null {
  unsafe {
    const reason = fsh_rt_unwinding();
    return reason.isNull() ? null : fromCString(reason);
  }
}

function __streamFail(
  cell: Ref<shared<{ failed: Lock<string[]> }>>,
  message: string,
) {
  cell.failed.update((f) => {
    if (f.length === 0) f.push(message);
  });
}

// Fails a stream whose source panicked, as the panic unwinds out of the source. A
// source parked at its yield is no failure, so a panic in a loop's body leaves the stream alone;
// one dropped in the middle of a pull can't go on, so a panic that drops it there does fail it.
class __StreamPull {
  pulling: boolean = true;
  private failure: shared<{ failed: Lock<string[]> }>;
  constructor(failure: shared<{ failed: Lock<string[]> }>) {
    this.failure = failure;
  }
  [Symbol.dispose](this: Mut<this>) {
    const reason = this.pulling ? __streamPanic() : null;
    if (reason !== null) __streamFail(this.failure, reason);
  }
}

// A source's values, its panic kept in failure before any other reader can find it finished. Put
// around each source once: what passes a stream's values on, as a tee's branch or a clone's body
// does, isn't one, since the reader that drops it leaves the source to the others.
async function* __streamGuarded<T>(
  values: Dyn<AsyncGenerator<T>>,
  failure: shared<{ failed: Lock<string[]> }>,
): AsyncGenerator<T> {
  using pull = new __StreamPull(failure);
  let source = values;
  for await (const value of source) {
    pull.pulling = false;
    yield value;
    pull.pulling = true;
  }
  pull.pulling = false;
}

// How a pipe into a writable stream keeps pace with what reads the other side, shared by the two. A
// paced one, a transform's, takes a chunk only once its readable side has been read empty and is
// asked for more. Whichever side gives up first leaves its reason here, which stops the pipe.
class __StreamFlow {
  private state: shared<{
    paced: boolean;
    wanted: Atomic<i64>;
    wake: Lock<Channel<boolean>[]>;
    ended: Lock<string[]>;
    source: Lock<((reason: string) => void)[]>;
  }>;

  constructor(paced: boolean) {
    this.state = shared({
      paced,
      wanted: new Atomic(0),
      wake: new Lock<Channel<boolean>[]>([]),
      ended: new Lock<string[]>([]),
      source: new Lock<((reason: string) => void)[]>([]),
    });
  }

  __copy(): __StreamFlow {
    let flow = new __StreamFlow(false);
    flow.state = this.state.clone();
    return flow;
  }

  // The readable side has nothing left for a reader that waits.
  want() {
    this.state.wanted.store(1);
    this.wakeUp();
  }

  // The readable side is about to be given a chunk. Said before it is, since a reader may take the
  // chunk and ask for the next at once.
  fed() {
    this.state.wanted.store(0);
  }

  // Stops the pipe for good, cancelling its source; only the first reason counts.
  end(reason: string) {
    this.state.ended.update((e) => {
      if (e.length === 0) e.push(reason.clone());
    });
    const source = this.state.source.update((s) => s.pop());
    if (source !== null) source(reason);
    this.wakeUp();
  }

  // Why the pipe was stopped, or null.
  why(): string | null {
    return this.state.ended.update((e) =>
      e.length > 0 ? e[0]!.clone() : null,
    );
  }

  // What a pipe that runs is stopped by, taken back when it ends.
  piped(source: (reason: string) => void) {
    this.state.source.update((s) => s.push(source));
  }

  unpiped() {
    const _source = this.state.source.update((s) => s.pop());
  }

  // What to wait on before the next chunk, or null when it may be written now. The waiter is in
  // place before the last look, so a reader asking between the two still wakes it.
  held(): Channel<boolean> | null {
    if (this.open()) return null;
    const waiter = new Channel<boolean>(1);
    const kept = waiter.clone();
    this.state.wake.update((w) => {
      while (w.length > 0) w.pop();
      w.push(kept);
    });
    return this.open() ? null : waiter;
  }

  private open(): boolean {
    return (
      !this.state.paced || this.state.wanted.load() === 1 || this.why() !== null
    );
  }

  private wakeUp() {
    const woken = this.state.wake.update((w) => w.pop());
    if (woken !== null) woken.settle(true);
  }
}

// Held by every handle that can read a stream, but not by its controllers: a stream that is fed from
// outside is held by what feeds it, so dropping the last of these is how its source learns that
// nobody will read it.
class __StreamReaders {
  private cancel: (reason: string) => void;
  constructor(cancel: (reason: string) => void) {
    this.cancel = cancel;
  }
  [Symbol.dispose]() {
    const cancel = this.cancel.clone();
    cancel("the stream was dropped before its end");
  }
}

// A stream's state, shared by the stream, its reader and its controller: the generator its
// values come from, whether a reader holds it, and for a stream made from an underlying source,
// the values queued and not yet read, its state (0 open, 1 close requested, 2 errored, 3 closed,
// 4 cancelled), the error it reported, its cancel callback, the one-shot channel a reader waiting on an empty
// queue is woken through, how many enqueued values no read has taken yet, and the turn a read
// holds, so one waits for the one before it. Written out in place rather than named, and one level deep, since a type
// argument inside an alias or a shared inside a shared isn't carried into a generic class's
// instances.
class ReadableStream<T> {
  // A read of this stream throws its origin's error too. Kept beside the state, not in it, so the
  // generator holds no handle to its own stream.
  private origin: __streamOrigin = { failed: [], ready: false };
  // Kept beside the state too, for a stream with an underlying source; one of a generator is let go
  // with its generator.
  private readers: shared<{ of: __StreamReaders }>[] = [];
  private state: shared<{
    source: Lock<Dyn<AsyncGenerator<T>>[]>;
    locked: Atomic<i64>;
    queue: Lock<{ items: T[]; wake: Channel<T[]>[] }>;
    closed: Atomic<i64>;
    failure: Lock<Error[]>;
    cancel: Lock<((reason: string) => void)[]>;
    unread: Atomic<i64>;
    turn: Semaphore;
  }>;

  constructor(source?: UnderlyingSource<T>) {
    const generators: Dyn<AsyncGenerator<T>>[] = [];
    const cancels: ((reason: string) => void)[] = [];
    const emptyItems: T[] = [];
    const emptyWake: Channel<T[]>[] = [];
    this.state = shared<{
      source: Lock<Dyn<AsyncGenerator<T>>[]>;
      locked: Atomic<i64>;
      queue: Lock<{ items: T[]; wake: Channel<T[]>[] }>;
      closed: Atomic<i64>;
      failure: Lock<Error[]>;
      cancel: Lock<((reason: string) => void)[]>;
      unread: Atomic<i64>;
      turn: Semaphore;
    }>({
      source: new Lock(generators),
      locked: new Atomic(0),
      queue: new Lock({ items: emptyItems, wake: emptyWake }),
      closed: new Atomic(0),
      failure: new Lock<Error[]>([]),
      cancel: new Lock(cancels),
      unread: new Atomic(0),
      turn: new Semaphore(1),
    });
    if (source !== null) {
      const start = source.start;
      const pull = source.pull;
      const cancel = source.cancel;
      if (cancel !== null) this.state.cancel.update((c) => c.push(cancel));
      const controller = new ReadableStreamDefaultController<T>(
        this.state.clone(),
      );
      const unread = this.__controller();
      this.readers.push(
        shared({
          of: new __StreamReaders(move (reason: string) =>
            unread.__cancel(reason),
          ),
        }),
      );
      const failure = __streamCell();
      this.origin.failed.push(failure.clone());
      this.state.source.update((g) =>
        g.push(
          __streamGuarded<T>(
            __streamPulled<T>(start, pull, controller, failure.clone()),
            failure,
          ),
        ),
      );
    }
  }

  // A stream of what the generator yields, as ReadableStream.from reads an async iterable.
  static from<V>(generator: AsyncGenerator<V>): ReadableStream<V> {
    return ReadableStream.__made<V>(generator, { failed: [], ready: false });
  }

  // from, for a generator that makes its values from those of the stream origin tells of, and so
  // can fail by itself too.
  static __made<V>(
    generator: AsyncGenerator<V>,
    origin: __streamOrigin,
  ): ReadableStream<V> {
    const failure = __streamCell();
    let failed = [failure.clone()];
    for (const f of origin.failed) failed.push(f.clone());
    return ReadableStream.__of<V>(__streamGuarded<V>(generator, failure), {
      failed,
      ready: origin.ready,
    });
  }

  // from, for a generator that only passes on the values of the stream origin tells of.
  static __of<V>(
    generator: AsyncGenerator<V>,
    origin: __streamOrigin,
  ): ReadableStream<V> {
    let stream = new ReadableStream<V>();
    stream.state.source.update((g) => g.push(generator));
    stream.origin = origin;
    return stream;
  }

  __origin(): __streamOrigin {
    return this.origin.clone();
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
    stream.origin = this.origin.clone();
    for (const readers of this.readers) stream.readers.push(readers.clone());
    return stream;
  }

  // The generator, taken out while a read runs it, since a lock can't be held across an await.
  __pop(): Dyn<AsyncGenerator<T>> | null {
    return this.state.source.update((s) => s.pop());
  }

  // Where the stream's own failure is kept, for every reader of it to look at.
  __cell(): shared<{ failed: Lock<string[]> }> {
    return this.origin.failed.length > 0
      ? this.origin.failed[0]!.clone()
      : __streamCell();
  }

  __turn(): Ref<Semaphore> {
    return this.state.turn;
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
    const upstream = __streamBroken(this.origin);
    if (upstream !== null) throw new Error(upstream);
  }

  // Runs its source's cancel and drops the stream's generator unread, once; a stream that has
  // ended or failed has nothing left to cancel. The generator is dropped with no lock held, since
  // a piped stream's stops the pipe, which cancels the stream before it.
  __cancel(reason: string) {
    this.__controller().__cancel(reason);
  }

  // The generator has given its last value, so there is nothing left to cancel.
  __ended() {
    this.state.closed.compareExchange(0, 3);
  }

  __onCancel(cancel: (reason: string) => void) {
    this.state.cancel.update((c) => c.push(cancel));
  }

  __unlock() {
    this.state.locked.store(0);
  }

  // A controller of the stream, which a read puts its generator back through, and a transform
  // stream's writable side feeds one made from an underlying source through, whose generator reads
  // what is queued.
  __controller(): ReadableStreamDefaultController<T> {
    return new ReadableStreamDefaultController<T>(this.state.clone());
  }

  // What 'for await' over the stream reads. A loop can't catch, so one over a stream that fails
  // panics with its error, where JavaScript throws; a reader's read() throws it.
  __looped(): Dyn<AsyncGenerator<T>> {
    return __streamLooped<T>(this.__take(), this.__handle());
  }

  // The stream's generator, which locks it for good. It ends quietly where the stream fails, so
  // whoever takes it looks at the origin then. Reading a locked stream this way panics.
  __values(): Dyn<AsyncGenerator<T>> {
    const values = this.__take();
    if (this.readers.length === 0) return values;
    return __streamKept<T>(values, this.__handle());
  }

  private __take(): Dyn<AsyncGenerator<T>> {
    assert(
      this.state.locked.load() === 0,
      "this ReadableStream is locked to a reader, so 'for await' can't read it; release the reader's lock first",
    );
    this.state.locked.store(1);
    const g = this.state.source.update((s) => s.pop());
    if (g === null) return __streamRest<T>(this.__handle());
    return g;
  }

  // Writes each value into the destination, closing it at the end. A failure of this stream aborts
  // the destination, a destination that gives up cancels this stream, and either is thrown here.
  // Into a transform's writable side it goes no faster than the readable side is read.
  async pipeTo(
    dest: Ref<WritableStream<T>>,
  ): Promise<void> throws Error | TypeError {
    this.__lock();
    await __streamPipe<T>(this, dest);
  }

  // Two streams that each give every value this one gives, so one can be hashed, logged or cached
  // while the other is forwarded. This stream is locked to them. A value read through one branch
  // is cloned into the other's queue until that branch reads it, so a branch read slowly, or not
  // at all, holds what the other has read past; an error this stream fails with reaches both, and
  // whoever holds this stream's own origin, as a cloned Response does.
  tee(): [ReadableStream<T>, ReadableStream<T>] throws TypeError {
    this.__lock();
    const tee = shared<{ left: Lock<T[]>; right: Lock<T[]>; gate: Semaphore }>({
      left: new Lock<T[]>([]),
      right: new Lock<T[]>([]),
      gate: new Semaphore(1),
    });
    const failure = this.__cell();
    // Held by both branches, as a stream's own readers hold it: this stream may still be in scope
    // once they are gone, but it is locked, so nothing else can read it.
    const source = this.__handle();
    const readers = shared({
      of: new __StreamReaders(move (reason: string) => source.__cancel(reason)),
    });
    const a = ReadableStream.__of<T>(
      __streamBranch<T>(
        this.__handle(),
        readers.clone(),
        tee.clone(),
        failure.clone(),
        0,
      ),
      { failed: [failure.clone()], ready: this.origin.ready },
    );
    const b = ReadableStream.__of<T>(
      __streamBranch<T>(this.__handle(), readers, tee, failure.clone(), 1),
      { failed: [failure], ready: this.origin.ready },
    );
    // This stream goes on for the branch still read, and is cancelled with the last one.
    const cancelled = shared({ count: new Atomic(0) });
    a.__onCancel(__streamCancelsLast(this.__handle(), cancelled.clone()));
    b.__onCancel(__streamCancelsLast(this.__handle(), cancelled));
    return [a, b];
  }

  // The pair's readable side, with this stream piped into its writable side once it is read. When
  // what this gives is cancelled, fails or is dropped before its end, the pipe stops, cancelling
  // this stream and aborting the writable side.
  pipeThrough<U>(pair: {
    writable: WritableStream<T>;
    readable: ReadableStream<U>;
  }): ReadableStream<U> {
    const pipe = new __StreamThrough<T, U>(
      this.__handle(),
      pair.writable,
      pair.readable,
      this.state.locked.compareExchange(0, 1) === 0,
    );
    const stopping = pipe.__stopping();
    const failure = __streamCell();
    const through = ReadableStream.__of<U>(
      __streamThrough<T, U>(pipe, failure.clone()),
      { failed: [failure], ready: this.origin.ready },
    );
    through.__onCancel(stopping);
    return through;
  }
}

// A stream's values with the stream itself, for whoever reads them without it.
async function* __streamKept<T>(
  values: Dyn<AsyncGenerator<T>>,
  _stream: ReadableStream<T>,
): AsyncGenerator<T> {
  let source = values;
  for await (const value of source) yield value;
}

// Cancels a stream whose loop is left before its end.
class __StreamLoop<T> {
  private stream: ReadableStream<T>;
  constructor(stream: ReadableStream<T>) {
    this.stream = stream;
  }
  [Symbol.dispose]() {
    this.stream.__cancel("the loop over the stream ended before it did");
  }
}

// A stream's values for a loop, which panics where the stream fails.
async function* __streamLooped<T>(
  values: Dyn<AsyncGenerator<T>>,
  stream: ReadableStream<T>,
): AsyncGenerator<T> {
  using _loop = new __StreamLoop<T>(stream.__handle());
  let source = values;
  for await (const value of source) yield value;
  stream.__ended();
  try {
    stream.__failed();
  } catch (e) {
    panic(
      "the ReadableStream this 'for await' reads failed: " +
        e.message +
        "; catch it with 'getReader().read()', which throws it",
    );
  }
}

// The values of a stream whose generator a read still has, once that read lets it go; none when
// it was cancelled.
async function* __streamRest<T>(stream: ReadableStream<T>): AsyncGenerator<T> {
  const _turn = await stream.__turn().acquire();
  const taken = stream.__pop();
  if (taken === null) return;
  let source = taken;
  for await (const value of source) yield value;
}

// A stream's generator while a read runs it, put back when the read ends or is dropped where it
// waits, so the next one goes on from there. A stream cancelled meanwhile lets it go.
class __StreamTaken<T> {
  source: Dyn<AsyncGenerator<T>>[];
  private controller: ReadableStreamDefaultController<T>;

  constructor(
    source: Dyn<AsyncGenerator<T>>,
    controller: ReadableStreamDefaultController<T>,
  ) {
    this.source = [source];
    this.controller = controller;
  }

  [Symbol.dispose](this: Mut<this>) {
    const source = this.source.pop();
    if (source !== null) this.controller.__putBack(source);
  }
}

// A stream piped through a pair, stopped when dropped before the readable side has ended.
class __StreamThrough<T, U> {
  from: ReadableStream<T>;
  to: WritableStream<T>;
  out: ReadableStream<U>;
  // Whether this pipe holds the source's lock, taken as pipeThrough was called.
  locks: boolean;
  piping: JoinHandle<void>[] = [];
  over: boolean = false;

  constructor(
    from: ReadableStream<T>,
    to: WritableStream<T>,
    out: ReadableStream<U>,
    locks: boolean,
  ) {
    this.from = from;
    this.to = to;
    this.out = out;
    this.locks = locks;
  }

  // What stops the pipe from outside. The writable side is told first, so a pipe that finds its
  // source cancelled doesn't take that for the end and close it. A source someone else had locked
  // is left to them.
  __stopping(): (reason: string) => void {
    const locks = this.locks;
    const from = this.from.__handle();
    const to = this.to.__handle();
    const out = this.out.__handle();
    return move (reason: string) => {
      to.__flowing().end(reason.clone());
      out.__cancel(reason.clone());
      if (locks) from.__cancel(reason);
    };
  }

  [Symbol.dispose](this: Mut<this>) {
    if (this.over) return;
    const dropped =
      "the stream this one was piped through was dropped before its end";
    const stop = this.__stopping();
    stop(dropped);
    const piping = this.piping.pop();
    if (piping !== null) {
      piping.abort();
      return;
    }
    this.to.__abort(this.to.__flowing().why() ?? dropped);
    if (this.locks) this.from.__unlock();
  }
}

// The readable side of a pair, with the pipe into its writable side started on the first read,
// where a task can be spawned. A generator a stream holds can't throw, so the error the readable
// side fails with is kept where a read of the stream pipeThrough gave looks for it.
async function* __streamThrough<T, U>(
  through: __StreamThrough<T, U>,
  failure: shared<{ failed: Lock<string[]> }>,
): AsyncGenerator<U> {
  let pipe = through;
  pipe.piping.push(
    spawn(
      __streamPiped<T>(pipe.from.__handle(), pipe.to.__handle(), pipe.locks),
    ),
  );
  while (true) {
    try {
      const r = await __streamRead<U>(pipe.out);
      if (r.done === true) {
        // A writable side with its own destination goes on to its end, as in JavaScript.
        pipe.over = true;
        return;
      }
      yield r.value;
    } catch (e) {
      __streamFail(failure, e.message.clone());
      const stop = pipe.__stopping();
      stop(e.message);
      return;
    }
  }
}

// Aborts the destination of a pipe stopped where it waits.
class __StreamPiped<T> {
  private to: WritableStream<T>;
  over: boolean = false;
  constructor(to: WritableStream<T>) {
    this.to = to;
  }
  [Symbol.dispose](this: Mut<this>) {
    const reason = this.to.__flowing().why();
    if (!this.over && reason !== null) this.to.__abort(reason);
  }
}

// A pipe run for its effect. Its failure aborts the destination, one that couldn't start for a lock
// included, whose reader would wait for ever.
async function __streamPiped<T>(
  from: ReadableStream<T>,
  to: WritableStream<T>,
  locked: boolean,
): Promise<void> {
  using piped = new __StreamPiped<T>(to.__handle());
  try {
    if (!locked) from.__lock();
    await __streamPipe<T>(from, to);
  } catch (e) {
    to.__abort(e.message);
  }
  piped.over = true;
}

// What cancelling a tee's branch does: the second one cancelled cancels their stream.
function __streamCancelsLast<T>(
  source: ReadableStream<T>,
  cancelled: shared<{ count: Atomic<i64> }>,
): (reason: string) => void {
  return move (reason: string) => {
    if (cancelled.count.add(1) === 1) source.__cancel(reason);
  };
}

// The value a tee's branch has queued for it, if any.
function __streamTaken<T>(
  tee: Ref<shared<{ left: Lock<T[]>; right: Lock<T[]>; gate: Semaphore }>>,
  side: i64,
): { value: T } | null {
  const next = (q: Mut<T[]>): { value: T } | null =>
    q.length === 0 ? null : { value: q.shift() as T };
  if (side === 0) return tee.left.update((q) => next(q));
  return tee.right.update((q) => next(q));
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
  if (queued !== null) return { done: false, value: queued.value };
  const r = await __streamRead<T>(source);
  if (r.done === true) return r;
  const copy = r.value.clone();
  if (side === 0) tee.right.update((q) => q.push(copy));
  else tee.left.update((q) => q.push(copy));
  return r;
}

// Closes its channel when a tee's branch ends or is dropped, so the read it started ends too.
class __StreamTeeEnd {
  private gone: Channel<boolean>;
  constructor(gone: Channel<boolean>) {
    this.gone = gone;
  }
  [Symbol.dispose]() {
    this.gone.close();
  }
}

async function __streamTeeGone<T>(
  gone: Channel<boolean>,
): Promise<ReadableStreamReadResult<T>> throws Error {
  await gone.receive();
  return { done: true };
}

// __streamTeeRead in a task of its own: a branch whose reader stopped waiting is paused, and one
// paused with the turn would hold up the other branch.
async function __streamTeeTurn<T>(
  source: ReadableStream<T>,
  tee: shared<{ left: Lock<T[]>; right: Lock<T[]>; gate: Semaphore }>,
  side: i64,
  gone: Channel<boolean>,
): Promise<ReadableStreamReadResult<T>> throws Error {
  return await Promise.race([
    __streamTeeRead<T>(source, tee, side),
    __streamTeeGone<T>(gone),
  ]);
}

// One of a tee's branches. A generator a stream holds can't throw, so the source's error is kept
// where both branches' reads look for it, and the branch ends.
async function* __streamBranch<T>(
  source: ReadableStream<T>,
  _readers: shared<{ of: __StreamReaders }>,
  tee: shared<{ left: Lock<T[]>; right: Lock<T[]>; gate: Semaphore }>,
  failure: shared<{ failed: Lock<string[]> }>,
  side: i64,
): AsyncGenerator<T> {
  const gone = new Channel<boolean>(1);
  using _end = new __StreamTeeEnd(gone.clone());
  while (true) {
    const queued = __streamTaken<T>(tee, side);
    if (queued !== null) {
      yield queued.value;
      continue;
    }
    try {
      // Joined, so a source that panics fails both branches rather than ending the one not reading.
      const r = await spawn(
        __streamTeeTurn<T>(source.__handle(), tee.clone(), side, gone.clone()),
      ).join();
      if (r.done === true) return;
      yield r.value;
    } catch (e) {
      __streamFail(failure, e.message.clone());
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
  const controller = s.__controller();
  // A cancelled stream has ended, though a read from before may still wait. The generator of one
  // that closed is let go, as it holds the stream that holds it.
  if (controller.__closed() >= 3) {
    s.__pop();
    s.__failed();
    return { done: true };
  }
  const _turn = await s.__turn().acquire();
  const source = s.__pop();
  if (source === null) {
    s.__failed();
    return { done: true };
  }
  using taken = new __StreamTaken<T>(source, controller);
  const step = await taken.source[0].next();
  if (step.done === false) return { done: false, value: step.value };
  s.__failed();
  s.__ended();
  return { done: true };
}

// A pipe's locks on its streams, let go when the pipe ends or is dropped where it waits, and the
// chunk it has read and not yet written, which a dropped pipe still writes. A panic, the source's or
// the sink's, aborts the destination, whose reader would wait for ever.
class __StreamPiping<T> {
  private from: Ref<ReadableStream<T>>;
  private to: Ref<WritableStream<T>>;
  chunk: T[] = [];
  done: boolean = false;
  constructor(from: Ref<ReadableStream<T>>, to: Ref<WritableStream<T>>) {
    this.from = from;
    this.to = to;
  }
  [Symbol.dispose](this: Mut<this>) {
    this.to.__flowing().unpiped();
    const reason = __streamPanic();
    if (reason !== null) this.to.__abort(reason);
    else if (!this.done) {
      if (this.chunk.length > 0 && this.to.__flowing().why() === null)
        this.to.__write(this.chunk.pop() as T);
      this.to.__abort(this.to.__flowing().why() ?? "the pipe was aborted");
    }
    this.to.__unlock();
    this.from.__unlock();
  }
}

// Writes each of a locked stream's values into the destination and closes it. A failure of the stream
// aborts the destination, one of the destination cancels the stream, and either is thrown. One chunk
// is read ahead of what the destination asks for, as WHATWG's writable queue holds.
async function __streamPipe<T>(
  from: Ref<ReadableStream<T>>,
  to: Ref<WritableStream<T>>,
): Promise<void> throws Error | TypeError {
  try {
    to.__lock();
  } catch (e) {
    from.__unlock();
    throw e;
  }
  using pipe = new __StreamPiping<T>(from, to);
  const source = from.__handle();
  const flow = to.__flowing();
  flow.piped(move (reason: string) => source.__cancel(reason));
  try {
    while (true) {
      to.__open();
      const r = await __streamRead<T>(from);
      if (r.done === true) break;
      pipe.chunk.push(r.value);
      while (true) {
        const waiter = flow.held();
        if (waiter === null) break;
        await waiter.receive();
      }
      to.__open();
      to.__write(pipe.chunk.pop() as T);
    }
    to.__open();
    flow.unpiped();
    to.__close();
    to.__sound();
    pipe.done = true;
  } catch (e) {
    flow.unpiped();
    from.__cancel(e.message.clone());
    to.__abort(e.message.clone());
    pipe.done = true;
    throw e;
  }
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
  private flow: __StreamFlow = new __StreamFlow(false);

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

  __handle(): WritableStream<T> {
    let stream = new WritableStream<T>();
    stream.sink = this.sink.clone();
    stream.flow = this.flow.__copy();
    return stream;
  }

  __flowing(): Ref<__StreamFlow> {
    return this.flow;
  }

  // Ties the stream to the readable side of its transform.
  __pace(this: Mut<this>, flow: __StreamFlow) {
    this.flow = flow;
  }

  // Throws why the stream was given up, if it was.
  __sound(): void throws Error {
    const reason = this.flow.why();
    if (reason !== null) throw new Error(reason);
  }

  // Throws unless a chunk can still be written.
  __open(): void throws Error {
    this.__sound();
    if (this.sink.closed.load() === 1)
      throw new Error(
        "this WritableStream is closed, so nothing more can be written",
      );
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
    this.flow.end(reason.clone());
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
    return new WritableStreamDefaultWriter<T>(
      this.sink.clone(),
      this.flow.__copy(),
    );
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
  private flow: __StreamFlow;
  private released: boolean = false;

  constructor(
    sink: shared<{
      write: Lock<((chunk: T) => void)[]>;
      close: Lock<(() => void)[]>;
      abort: Lock<((reason: string) => void)[]>;
      locked: Atomic<i64>;
      closed: Atomic<i64>;
    }>,
    flow: __StreamFlow,
  ) {
    this.sink = sink;
    this.flow = flow;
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
    // The readable side of a transform is gone, or has failed.
    const reason = this.flow.why();
    if (reason !== null) throw new TypeError(reason);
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
    this.flow.end(reason ?? "");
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
    queue: Lock<{ items: T[]; wake: Channel<T[]>[] }>;
    closed: Atomic<i64>;
    failure: Lock<Error[]>;
    cancel: Lock<((reason: string) => void)[]>;
    unread: Atomic<i64>;
    turn: Semaphore;
  }>;

  constructor(
    state: shared<{
      source: Lock<Dyn<AsyncGenerator<T>>[]>;
      locked: Atomic<i64>;
      queue: Lock<{ items: T[]; wake: Channel<T[]>[] }>;
      closed: Atomic<i64>;
      failure: Lock<Error[]>;
      cancel: Lock<((reason: string) => void)[]>;
      unread: Atomic<i64>;
      turn: Semaphore;
    }>,
  ) {
    this.state = state;
  }

  // Queuing into a closed stream panics, where JavaScript throws, so a source's callbacks
  // needn't declare a throw. A value for a cancelled stream is dropped, since its reader may
  // cancel on another task while the source runs.
  enqueue(chunk: T) {
    assert(
      this.__offer(chunk) || this.__closed() === 4,
      "this ReadableStream is closed, so nothing more can be enqueued",
    );
  }

  // enqueue for a transform, whose reader may cancel at any time: false when the stream is closed.
  __offer(chunk: T): boolean {
    // The queue's lock is held from the check to the handoff or push, and by close, so a value
    // either goes directly to a waiting read, is queued, or is refused.
    const state = this.state.clone();
    const sent = this.state.queue.update((q): { ok: boolean; wake: Channel<T[]> | null; direct: T[] } => {
      if (state.closed.load() !== 0) return { ok: false, wake: null, direct: [] };
      const woken = q.wake.pop();
      if (woken !== null) return { ok: true, wake: woken, direct: [chunk] };
      state.unread.add(1);
      q.items.push(chunk);
      return { ok: true, wake: null, direct: [] };
    });
    // Settle outside the queue's lock so no two locks are held together.
    if (sent.wake !== null) sent.wake.settle(sent.direct);
    return sent.ok;
  }

  // Asks the stream to close once what is queued has been read, as WHATWG's close does: until
  // then an error still wins. A stream already closing, closed or errored stays as it is.
  close() {
    const state = this.state.clone();
    const woken = this.state.queue.update((q) => {
      if (state.closed.compareExchange(0, 1) === 0 && state.unread.load() === 0)
        state.closed.compareExchange(1, 3);
      return q.wake.pop();
    });
    if (woken !== null) woken.close();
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
    if (errored) this.__wakeClose();
  }

  // ReadableStream's __cancel, for what must not hold the stream.
  __cancel(reason: string) {
    const open =
      this.state.closed.compareExchange(0, 4) === 0 ||
      this.state.closed.compareExchange(1, 4) === 1;
    // Left to whoever cancelled it, when another did at the same moment: taken here it would never
    // run, and a pipe that feeds this stream would wait for ever.
    const mine = open || this.state.closed.load() !== 4;
    const cancel = mine ? this.state.cancel.update((c) => c.pop()) : null;
    if (open && cancel !== null) cancel(reason);
    const _source = this.state.source.update((s) => s.pop());
    this.__wakeClose();
  }

  // The generator a read took out, unless the stream was cancelled since: __cancel says so before
  // it empties the source, so one of the two sees the other.
  __putBack(g: Dyn<AsyncGenerator<T>>) {
    const state = this.state.clone();
    this.state.source.update((s) => {
      if (state.closed.load() < 3) s.push(g);
    });
  }

  // Tells the stream's origin of the error it ended with, if it did.
  __tell(cell: Ref<shared<{ failed: Lock<string[]> }>>) {
    const failed = this.state.failure.update((f) =>
      f.length > 0 ? f[0]!.message.clone() : null,
    );
    if (failed !== null) __streamFail(cell, failed);
  }

  __copy(): ReadableStreamDefaultController<T> {
    return new ReadableStreamDefaultController<T>(this.state.clone());
  }

  // Atomically takes queued items, stops on close/error, or registers a waiter channel before
  // pull runs so an enqueue followed immediately by error hands the value directly to this read.
  __takeOrWait(): { items: T[]; waiter: Channel<T[]> | null } {
    const state = this.state.clone();
    return this.state.queue.update((q): { items: T[]; waiter: Channel<T[]> | null } => {
      const closed = state.closed.load();
      if (closed === 2) return { items: [], waiter: null };
      if (q.items.length > 0) {
        let out: T[] = [];
        while (q.items.length > 0) out.push(q.items.pop() as T);
        return { items: out, waiter: null };
      }
      if (closed !== 0) return { items: [], waiter: null };
      const waiter = new Channel<T[]>(1);
      while (q.wake.length > 0) q.wake.pop();
      q.wake.push(waiter.clone());
      return { items: [], waiter };
    });
  }

  // 0 while open, 1 once close is requested, 2 once errored, 3 once closed, 4 once cancelled.
  __closed(): i64 {
    return this.state.closed.load();
  }

  // A value handed to a read: the last one left after a close request closes the stream.
  // Under the queue's lock, as an enqueue and a close are, so neither comes between the two.
  __took() {
    const state = this.state.clone();
    this.state.queue.update((_q) => {
      if (state.unread.sub(1) === 1) state.closed.compareExchange(1, 3);
    });
  }

  __wakeClose() {
    const woken = this.state.queue.update((q) => q.wake.pop());
    if (woken !== null) woken.close();
  }
}

// A source's values as a generator: start first, then each queued value, pulling for more when
// none is queued, until the source closes or errors. The queue is drained a batch at a time into
// a local stack, so a value is taken in constant time.
async function* __streamPulled<T>(
  start: ((controller: ReadableStreamDefaultController<T>) => void) | null,
  pull: ((controller: ReadableStreamDefaultController<T>) => void) | null,
  controller: ReadableStreamDefaultController<T>,
  failure: shared<{ failed: Lock<string[]> }>,
): AsyncGenerator<T> {
  if (start !== null) start(controller.__copy());
  let queued: T[] = [];
  while (true) {
    if (queued.length > 0) {
      // An error drops what was queued, the batch taken out included.
      if (controller.__closed() === 2) {
        controller.__tell(failure);
        return;
      }
      controller.__took();
      yield queued.pop() as T;
      continue;
    }
    const step = controller.__takeOrWait();
    if (step.items.length > 0) {
      queued = step.items;
      continue;
    }
    if (step.waiter === null) {
      controller.__tell(failure);
      return;
    }
    // The waiter is already registered before pull runs, so an enqueue inside pull (or from a
    // spawned task) hands its value straight to this read even if error() follows immediately.
    if (pull !== null) pull(controller.__copy());
    let got = await step.waiter.receive();
    if (got === null || got.length === 0) {
      controller.__tell(failure);
      return;
    }
    yield got.pop() as T;
  }
}
