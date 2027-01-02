// Pure-Fish work-stealing executor and synchronization runtime core.
//
// Provides:
// - ChaseLevDeque: lock-free single-owner LIFO / multi-thief FIFO work-stealing deque
//   using Atomic<i64> with acquire/release/seq_cst ordering and monotonic 64-bit indices.
// - FishMutex, FishRwLock, FishSemaphore, FishCondvar: pure-Fish synchronization primitives
//   with lock-free atomic fast paths and channel-based parking on contention.
// - FishExecutor: multi-worker work-stealing executor with per-worker Chase-Lev local queues,
//   a shared global injection queue, nested/fan-out local spawning, and clean shutdown.

// Sentinel return code for empty deque operations in flat integer helpers.
export const DEQUE_EMPTY: i64 = -1;

// Sentinel return code for a contended steal attempt in flat integer helpers.
export const DEQUE_ABORT: i64 = -2;

// Minimum, default, and maximum ring/worker capacities for C-ABI bounds.
const MIN_DEQUE_CAP: i64 = 16;
const DEFAULT_DEQUE_CAP: i64 = 1024;
const MAX_RT_DEQUE_CAP: i64 = 1048576;
const MAX_RT_WORKERS: i64 = 1024;

// Number of local pops before checking the global queue for fairness.
const GLOBAL_CHECK_INTERVAL: i64 = 31;

// Maximum spin iterations in synchronous lock/semaphore acquire loops before yielding.
const SYNC_SPIN_LIMIT: i64 = 64;

// Thread-local executor identity so tasks spawned inside a worker push to that worker's
// local Chase-Lev deque rather than the global injection queue.
const gNextExecId = new Atomic<i64>(1);

@threadLocal
let tlsExecId: i64 = 0;

@threadLocal
let tlsExecWorkerId: i64 = -1;

function nextPowerOfTwo(n: i64): i64 {
  let cap = MIN_DEQUE_CAP;
  while (cap < n && cap < 1073741824) {
    cap = cap * 2;
  }
  return cap;
}

// ============================================================================
// Chase-Lev Lock-Free Work-Stealing Deque
// ============================================================================

export type StealResult =
  | { kind: "item"; value: i64 }
  | { kind: "empty" }
  | { kind: "abort" };

type DequeInner = {
  top: Atomic<i64>;
  bottom: Atomic<i64>;
  cap: i64;
  mask: i64;
  slots: Atomic<i64>[];
};

// Bounded lock-free Chase-Lev work-stealing deque (Le, Pop, Cohen, Zappa Nardelli 2013).
// The owner calls push() and pop() from one thread (LIFO); any number of thief threads
// call steal() / stealOnce() concurrently (FIFO). Monotonic 64-bit indices eliminate ABA.
export class ChaseLevDeque {
  #inner: shared<DequeInner>;

  constructor(capacity: i64 = DEFAULT_DEQUE_CAP) {
    const cap = nextPowerOfTwo(capacity);
    let slots: Atomic<i64>[] = [];
    for (let i: i64 = 0; i < cap; i += 1) {
      slots.push(new Atomic<i64>(0));
    }
    this.#inner = shared<DequeInner>({
      top: new Atomic<i64>(0),
      bottom: new Atomic<i64>(0),
      cap,
      mask: cap - 1,
      slots,
    });
  }

  static fromShared(inner: shared<DequeInner>): ChaseLevDeque {
    let dq = new ChaseLevDeque(MIN_DEQUE_CAP);
    dq.#inner = inner;
    return dq;
  }

  clone(this: Ref<this>): ChaseLevDeque {
    return ChaseLevDeque.fromShared(this.#inner.clone());
  }

  capacity(this: Ref<this>): i64 {
    return this.#inner.cap;
  }

  // Approximate number of queued elements.
  len(this: Ref<this>): i64 {
    const b = this.#inner.bottom.load("relaxed");
    const t = this.#inner.top.load("acquire");
    const n = b - t;
    return n > 0 ? n : 0;
  }

  isEmpty(this: Ref<this>): boolean {
    return this.len() === 0;
  }

  // Owner-only LIFO push. Returns false if the ring buffer is full so callers can spill
  // to a global queue without dropping work.
  push(this: Ref<this>, item: i64): boolean {
    const b = this.#inner.bottom.load("relaxed");
    const t = this.#inner.top.load("acquire");
    if (b - t >= this.#inner.cap) {
      return false;
    }
    const idx = (b & this.#inner.mask) as usize;
    this.#inner.slots[idx].store(item, "relaxed");
    this.#inner.bottom.store(b + 1, "release");
    return true;
  }

  // Owner-only LIFO pop. Returns undefined when the deque is empty.
  pop(this: Ref<this>): i64 | undefined {
    const b = this.#inner.bottom.load("relaxed") - 1;
    this.#inner.bottom.store(b, "relaxed");
    unsafe {
      atomicFence("seq_cst");
    }
    const t = this.#inner.top.load("relaxed");
    if (t <= b) {
      const idx = (b & this.#inner.mask) as usize;
      const item = this.#inner.slots[idx].load("relaxed");
      if (t === b) {
        // Last element: race against concurrent thieves using CAS on top.
        const prev = this.#inner.top.compareExchange(
          t,
          t + 1,
          "seq_cst",
          "relaxed",
        );
        this.#inner.bottom.store(b + 1, "relaxed");
        if (prev !== t) {
          return undefined;
        }
        return item;
      }
      return item;
    }
    // Empty deque: restore bottom.
    this.#inner.bottom.store(b + 1, "relaxed");
    return undefined;
  }

  // Single non-blocking thief FIFO steal attempt.
  stealOnce(this: Ref<this>): StealResult {
    const t = this.#inner.top.load("acquire");
    unsafe {
      atomicFence("seq_cst");
    }
    const b = this.#inner.bottom.load("acquire");
    if (t < b) {
      const idx = (t & this.#inner.mask) as usize;
      const item = this.#inner.slots[idx].load("relaxed");
      const prev = this.#inner.top.compareExchange(
        t,
        t + 1,
        "seq_cst",
        "relaxed",
      );
      if (prev !== t) {
        return { kind: "abort" };
      }
      return { kind: "item", value: item };
    }
    return { kind: "empty" };
  }

  // Multi-thief FIFO steal, retrying on CAS contention until an item is stolen or empty.
  steal(this: Ref<this>): i64 | undefined {
    while (true) {
      const res = this.stealOnce();
      if (res.kind === "item") return res.value;
      if (res.kind === "empty") return undefined;
    }
  }

  // Steals up to half of this deque's elements (capped by maxItems when > 0 and dst's
  // remaining capacity) into dst without ever dropping an item when dst is full.
  stealBatch(this: Ref<this>, dst: Ref<ChaseLevDeque>, maxItems: i64 = 0): i64 {
    const avail = this.len();
    if (avail <= 0) return 0;
    const space = dst.capacity() - dst.len();
    if (space <= 0) return 0;
    let target = (avail + 1) / 2;
    if (maxItems > 0 && target > maxItems) target = maxItems;
    if (target > space) target = space;
    let stolen: i64 = 0;
    while (stolen < target) {
      if (dst.len() >= dst.capacity()) break;
      const item = this.steal();
      if (item === undefined) break;
      if (!dst.push(item!)) {
        break;
      }
      stolen += 1;
    }
    return stolen;
  }
}

// ============================================================================
// Pure-Fish Synchronization Primitives
// ============================================================================

const MUTEX_UNLOCKED: i64 = 0;
const MUTEX_LOCKED: i64 = 1;
const MUTEX_CONTENDED: i64 = 2;

type MutexInner = {
  state: Atomic<i64>;
  waiters: Lock<Channel<boolean>[]>;
};

// Pure-Fish mutual exclusion lock with an atomic uncontended fast path and channel parking.
export class FishMutex {
  #inner: shared<MutexInner>;

  constructor() {
    this.#inner = shared<MutexInner>({
      state: new Atomic<i64>(MUTEX_UNLOCKED),
      waiters: new Lock<Channel<boolean>[]>([]),
    });
  }

  static fromShared(inner: shared<MutexInner>): FishMutex {
    let m = new FishMutex();
    m.#inner = inner;
    return m;
  }

  clone(this: Ref<this>): FishMutex {
    return FishMutex.fromShared(this.#inner.clone());
  }

  isLocked(this: Ref<this>): boolean {
    return this.#inner.state.load("acquire") !== MUTEX_UNLOCKED;
  }

  tryLock(this: Ref<this>): boolean {
    return (
      this.#inner.state.compareExchange(
        MUTEX_UNLOCKED,
        MUTEX_LOCKED,
        "acquire",
        "relaxed",
      ) === MUTEX_UNLOCKED
    );
  }

  // Synchronous spin-acquire for C-ABI callers where async parking is unavailable.
  lockSync(this: Ref<this>): void {
    while (
      this.#inner.state.compareExchange(
        MUTEX_UNLOCKED,
        MUTEX_LOCKED,
        "acquire",
        "relaxed",
      ) !== MUTEX_UNLOCKED
    ) {
      while (this.#inner.state.load("relaxed") !== MUTEX_UNLOCKED) {}
    }
  }

  async lock(this: Ref<this>): Promise<void> {
    if (this.tryLock()) return;
    while (true) {
      const ch = new Channel<boolean>(1);
      const chForWaiter = ch.clone();
      const acquired = this.#inner.waiters.update((q) => {
        // Attempt acquisition while holding waiter lock to prevent lost wakeups.
        const prev = this.#inner.state.compareExchange(
          MUTEX_UNLOCKED,
          q.length > 0 ? MUTEX_CONTENDED : MUTEX_LOCKED,
          "acquire",
          "relaxed",
        );
        if (prev === MUTEX_UNLOCKED) {
          return true;
        }
        if (prev === MUTEX_LOCKED) {
          this.#inner.state.compareExchange(
            MUTEX_LOCKED,
            MUTEX_CONTENDED,
            "acq_rel",
            "relaxed",
          );
        }
        // Re-check once after marking contended in case unlock raced before CAS.
        if (
          this.#inner.state.compareExchange(
            MUTEX_UNLOCKED,
            MUTEX_CONTENDED,
            "acquire",
            "relaxed",
          ) === MUTEX_UNLOCKED
        ) {
          return true;
        }
        q.push(chForWaiter);
        return false;
      });
      if (acquired) {
        ch.close();
        return;
      }
      await ch.receive();
    }
  }

  unlock(this: Ref<this>): void {
    // Uncontended fast path: single atomic CAS 1 -> 0.
    if (
      this.#inner.state.compareExchange(
        MUTEX_LOCKED,
        MUTEX_UNLOCKED,
        "release",
        "relaxed",
      ) === MUTEX_LOCKED
    ) {
      return;
    }
    let toWake: Channel<boolean>[] = [];
    this.#inner.waiters.update((q) => {
      this.#inner.state.store(MUTEX_UNLOCKED, "release");
      if (q.length > 0) {
        toWake.push(q.shift()!);
      }
    });
    for (let i: usize = 0; i < toWake.length; i += 1) {
      toWake[i].trySend(true);
      toWake[i].close();
    }
  }

  async withLock<T>(this: Ref<this>, fn: () => Promise<T>): Promise<T> {
    await this.lock();
    try {
      return await fn();
    } finally {
      this.unlock();
    }
  }
}

type CondvarInner = {
  waiters: Lock<Channel<boolean>[]>;
};

// Pure-Fish Mesa-style condition variable paired with FishMutex.
export class FishCondvar {
  #inner: shared<CondvarInner>;

  constructor() {
    this.#inner = shared<CondvarInner>({
      waiters: new Lock<Channel<boolean>[]>([]),
    });
  }

  static fromShared(inner: shared<CondvarInner>): FishCondvar {
    let cv = new FishCondvar();
    cv.#inner = inner;
    return cv;
  }

  clone(this: Ref<this>): FishCondvar {
    return FishCondvar.fromShared(this.#inner.clone());
  }

  // Atomically registers as a waiter, releases mutex, parks until notified, and re-acquires mutex.
  async wait(this: Ref<this>, mutex: Ref<FishMutex>): Promise<void> {
    const ch = new Channel<boolean>(1);
    const chForQueue = ch.clone();
    this.#inner.waiters.update((q) => {
      q.push(chForQueue);
    });
    mutex.unlock();
    await ch.receive();
    await mutex.lock();
  }

  notifyOne(this: Ref<this>): void {
    let toWake: Channel<boolean>[] = [];
    this.#inner.waiters.update((q) => {
      if (q.length > 0) {
        toWake.push(q.shift()!);
      }
    });
    for (let i: usize = 0; i < toWake.length; i += 1) {
      toWake[i].trySend(true);
      toWake[i].close();
    }
  }

  notifyAll(this: Ref<this>): void {
    let toWake: Channel<boolean>[] = [];
    this.#inner.waiters.update((q) => {
      while (q.length > 0) {
        toWake.push(q.shift()!);
      }
    });
    for (let i: usize = 0; i < toWake.length; i += 1) {
      toWake[i].trySend(true);
      toWake[i].close();
    }
  }
}

type SemWaiter = {
  needed: i64;
  wake: Channel<boolean>;
};

type SemInner = {
  permits: Atomic<i64>;
  waiterCount: Atomic<i64>;
  waiters: Lock<SemWaiter[]>;
};

// Pure-Fish FIFO counting semaphore with lock-free atomic fast path.
export class FishSemaphore {
  #inner: shared<SemInner>;

  constructor(initialPermits: i64) {
    const init = initialPermits < 0 ? 0 : initialPermits;
    this.#inner = shared<SemInner>({
      permits: new Atomic<i64>(init),
      waiterCount: new Atomic<i64>(0),
      waiters: new Lock<SemWaiter[]>([]),
    });
  }

  static fromShared(inner: shared<SemInner>): FishSemaphore {
    let s = new FishSemaphore(0);
    s.#inner = inner;
    return s;
  }

  clone(this: Ref<this>): FishSemaphore {
    return FishSemaphore.fromShared(this.#inner.clone());
  }

  available(this: Ref<this>): i64 {
    return this.#inner.permits.load("acquire");
  }

  #trySubPermits(this: Ref<this>, n: i64): boolean {
    if (n <= 0) return true;
    let cur = this.#inner.permits.load("acquire");
    while (cur >= n) {
      const prev = this.#inner.permits.compareExchange(
        cur,
        cur - n,
        "acq_rel",
        "acquire",
      );
      if (prev === cur) return true;
      cur = prev;
    }
    return false;
  }

  tryAcquire(this: Ref<this>, n: i64 = 1): boolean {
    if (n <= 0) return true;
    if (this.#inner.waiterCount.load("acquire") > 0) return false;
    return this.#trySubPermits(n);
  }

  // Synchronous spin-acquire for C-ABI callers.
  acquireSync(this: Ref<this>, n: i64 = 1): void {
    if (n <= 0) return;
    while (!this.#trySubPermits(n)) {
      let spins: i64 = 0;
      while (
        spins < SYNC_SPIN_LIMIT &&
        this.#inner.permits.load("relaxed") < n
      ) {
        spins += 1;
      }
    }
  }

  async acquire(this: Ref<this>, n: i64 = 1): Promise<void> {
    if (n <= 0) return;
    if (this.tryAcquire(n)) return;
    const ch = new Channel<boolean>(1);
    const chForQueue = ch.clone();
    const acquired = this.#inner.waiters.update((q) => {
      // Publish waiter presence with seq_cst before checking permits (Dekker pairing
      // with release's seq_cst permits.add + waiterCount.load) so no wakeup is lost.
      this.#inner.waiterCount.add(1, "seq_cst");
      if (q.length === 0 && this.#trySubPermits(n)) {
        this.#inner.waiterCount.sub(1, "seq_cst");
        return true;
      }
      q.push({ needed: n, wake: chForQueue });
      return false;
    });
    if (acquired) {
      ch.close();
      return;
    }
    await ch.receive();
  }

  release(this: Ref<this>, n: i64 = 1): void {
    if (n <= 0) return;
    this.#inner.permits.add(n, "seq_cst");
    if (this.#inner.waiterCount.load("seq_cst") === 0) return;
    let toWake: Channel<boolean>[] = [];
    this.#inner.waiters.update((q) => {
      while (q.length > 0) {
        const needed = q[0].needed;
        if (!this.#trySubPermits(needed)) {
          break;
        }
        const waiter = q.shift()!;
        this.#inner.waiterCount.sub(1, "seq_cst");
        toWake.push(waiter.wake);
      }
    });
    for (let i: usize = 0; i < toWake.length; i += 1) {
      toWake[i].trySend(true);
      toWake[i].close();
    }
  }
}

type RwWaiter = {
  isWriter: boolean;
  wake: Channel<boolean>;
};

type RwLockInner = {
  // 0 = unlocked, > 0 = active readers, -1 = active writer.
  state: Atomic<i64>;
  waitingWriters: Atomic<i64>;
  waiters: Lock<RwWaiter[]>;
};

// Pure-Fish reader-writer lock with writer-preference to prevent writer starvation.
export class FishRwLock {
  #inner: shared<RwLockInner>;

  constructor() {
    this.#inner = shared<RwLockInner>({
      state: new Atomic<i64>(0),
      waitingWriters: new Atomic<i64>(0),
      waiters: new Lock<RwWaiter[]>([]),
    });
  }

  static fromShared(inner: shared<RwLockInner>): FishRwLock {
    let rw = new FishRwLock();
    rw.#inner = inner;
    return rw;
  }

  clone(this: Ref<this>): FishRwLock {
    return FishRwLock.fromShared(this.#inner.clone());
  }

  readerCount(this: Ref<this>): i64 {
    const s = this.#inner.state.load("acquire");
    return s > 0 ? s : 0;
  }

  isWriteLocked(this: Ref<this>): boolean {
    return this.#inner.state.load("acquire") === -1;
  }

  tryReadLock(this: Ref<this>): boolean {
    if (this.#inner.waitingWriters.load("acquire") > 0) return false;
    let cur = this.#inner.state.load("acquire");
    while (cur >= 0) {
      const prev = this.#inner.state.compareExchange(
        cur,
        cur + 1,
        "acq_rel",
        "acquire",
      );
      if (prev === cur) return true;
      cur = prev;
    }
    return false;
  }

  tryWriteLock(this: Ref<this>): boolean {
    return (
      this.#inner.state.compareExchange(0, -1, "acq_rel", "relaxed") === 0
    );
  }

  async readLock(this: Ref<this>): Promise<void> {
    if (this.tryReadLock()) return;
    const ch = new Channel<boolean>(1);
    const chForQueue = ch.clone();
    const acquired = this.#inner.waiters.update((q) => {
      if (q.length === 0 && this.tryReadLock()) return true;
      q.push({ isWriter: false, wake: chForQueue });
      return false;
    });
    if (acquired) {
      ch.close();
      return;
    }
    // Ownership is handed off directly by readUnlock/writeUnlock before sending on ch.
    await ch.receive();
  }

  async writeLock(this: Ref<this>): Promise<void> {
    if (this.tryWriteLock()) return;
    this.#inner.waitingWriters.add(1, "seq_cst");
    try {
      const ch = new Channel<boolean>(1);
      const chForQueue = ch.clone();
      const acquired = this.#inner.waiters.update((q) => {
        if (this.tryWriteLock()) return true;
        q.push({ isWriter: true, wake: chForQueue });
        return false;
      });
      if (acquired) {
        ch.close();
        return;
      }
      // Ownership (state = -1) is handed off directly before sending on ch.
      await ch.receive();
    } finally {
      this.#inner.waitingWriters.sub(1, "seq_cst");
    }
  }

  readUnlock(this: Ref<this>): void {
    const prev = this.#inner.state.sub(1, "acq_rel");
    if (prev !== 1) return;
    // Last active reader released: hand off ownership directly to the front waiter(s).
    let toWake: Channel<boolean>[] = [];
    this.#inner.waiters.update((q) => {
      if (q.length === 0) return;
      if (q[0].isWriter) {
        if (
          this.#inner.state.compareExchange(0, -1, "acq_rel", "acquire") === 0
        ) {
          toWake.push(q.shift()!.wake);
        }
      } else {
        let readerBatch: i64 = 0;
        while (
          (readerBatch as usize) < q.length &&
          !q[readerBatch as usize].isWriter
        ) {
          readerBatch += 1;
        }
        let cur = this.#inner.state.load("acquire");
        while (cur >= 0) {
          const observed = this.#inner.state.compareExchange(
            cur,
            cur + readerBatch,
            "acq_rel",
            "acquire",
          );
          if (observed === cur) {
            for (let i: i64 = 0; i < readerBatch; i += 1) {
              toWake.push(q.shift()!.wake);
            }
            break;
          }
          cur = observed;
        }
      }
    });
    for (let i: usize = 0; i < toWake.length; i += 1) {
      toWake[i].trySend(true);
      toWake[i].close();
    }
  }

  writeUnlock(this: Ref<this>): void {
    // Perform direct ownership handoff under waiters lock before clearing state so
    // queued readers or writers never deadlock behind waitingWriters.
    let toWake: Channel<boolean>[] = [];
    this.#inner.waiters.update((q) => {
      if (q.length === 0) {
        this.#inner.state.store(0, "release");
        return;
      }
      if (q[0].isWriter) {
        // Keep state === -1 and hand exclusive write ownership directly to the next writer.
        toWake.push(q.shift()!.wake);
      } else {
        let readerBatch: i64 = 0;
        while (q.length > 0 && !q[0].isWriter) {
          toWake.push(q.shift()!.wake);
          readerBatch += 1;
        }
        this.#inner.state.store(readerBatch, "release");
      }
    });
    for (let i: usize = 0; i < toWake.length; i += 1) {
      toWake[i].trySend(true);
      toWake[i].close();
    }
  }

  async withRead<T>(this: Ref<this>, fn: () => Promise<T>): Promise<T> {
    await this.readLock();
    try {
      return await fn();
    } finally {
      this.readUnlock();
    }
  }

  async withWrite<T>(this: Ref<this>, fn: () => Promise<T>): Promise<T> {
    await this.writeLock();
    try {
      return await fn();
    } finally {
      this.writeUnlock();
    }
  }
}

// ============================================================================
// Multi-Worker Work-Stealing Executor
// ============================================================================

export type FishTaskFn = () => void;

export type FishExecutorStats = {
  numWorkers: i64;
  tasksSpawned: i64;
  tasksCompleted: i64;
  steals: i64;
  localPops: i64;
  globalPops: i64;
  pendingTasks: i64;
};

type TaskFinishedFlag = {
  done: Atomic<boolean>;
};

type TaskRecord = {
  fn: () => void;
  done: Channel<boolean>;
  finished: shared<TaskFinishedFlag>;
};

type ExecutorInner = {
  execId: i64;
  numWorkers: i64;
  localQueues: ChaseLevDeque[];
  globalQueue: Lock<i64[]>;
  tasks: Lock<Map<i64, TaskRecord>>;
  nextTaskId: Atomic<i64>;
  pendingTasks: Atomic<i64>;
  tasksSpawned: Atomic<i64>;
  tasksCompleted: Atomic<i64>;
  steals: Atomic<i64>;
  localPops: Atomic<i64>;
  globalPops: Atomic<i64>;
  idleWorkers: Atomic<i64>;
  started: Atomic<boolean>;
  shutdown: Atomic<boolean>;
  wake: Channel<boolean>;
};

// Handle returned by FishExecutor.spawn() for awaiting task completion.
export class FishTaskHandle {
  readonly id: i64;
  #done: Channel<boolean>;
  #finished: shared<TaskFinishedFlag>;

  constructor(
    id: i64,
    done: Channel<boolean>,
    finished: shared<TaskFinishedFlag>,
  ) {
    this.id = id;
    this.#done = done;
    this.#finished = finished;
  }

  isFinished(this: Ref<this>): boolean {
    return this.#finished.done.load("acquire");
  }

  async join(this: Ref<this>): Promise<void> {
    if (this.#finished.done.load("acquire")) return;
    await this.#done.receive();
  }
}

function popGlobalTask(state: shared<ExecutorInner>): i64 | undefined {
  let found = false;
  let id: i64 = 0;
  state.globalQueue.update((q) => {
    if (q.length > 0) {
      id = q.shift()!;
      found = true;
    }
  });
  return found ? id : undefined;
}

function stealFromPeers(
  state: shared<ExecutorInner>,
  selfWorker: i64,
  seed: i64,
): i64 | undefined {
  const n = state.numWorkers;
  if (n <= 1) return undefined;
  const start = (selfWorker + 1 + (seed & 0x7fffffff)) % n;
  for (let i: i64 = 0; i < n; i += 1) {
    const victim = (start + i) % n;
    if (victim === selfWorker) continue;
    const item = state.localQueues[victim as usize].steal();
    if (item !== undefined) {
      state.steals.add(1, "relaxed");
      return item!;
    }
  }
  return undefined;
}

async function workerLoop(
  state: shared<ExecutorInner>,
  workerId: i64,
): Promise<void> {
  let localTicks: i64 = 0;
  let rng: i64 = (workerId + 1) * 1103515245 + 12345;
  const myQueue = state.localQueues[workerId as usize].clone();

  while (true) {
    let taskId: i64 | undefined = undefined;

    // Periodically poll the global queue for fairness so injected tasks never starve.
    if (localTicks >= GLOBAL_CHECK_INTERVAL) {
      localTicks = 0;
      const g = popGlobalTask(state.clone());
      if (g !== undefined) {
        state.globalPops.add(1, "relaxed");
        taskId = g!;
      }
    }

    if (taskId === undefined) {
      const local = myQueue.pop();
      if (local !== undefined) {
        localTicks += 1;
        state.localPops.add(1, "relaxed");
        taskId = local!;
      }
    }

    if (taskId === undefined) {
      const g = popGlobalTask(state.clone());
      if (g !== undefined) {
        state.globalPops.add(1, "relaxed");
        taskId = g!;
      }
    }

    if (taskId === undefined) {
      rng = (rng * 1664525 + 1013904223) & 0x7fffffff;
      const stolen = stealFromPeers(state.clone(), workerId, rng);
      if (stolen !== undefined) {
        taskId = stolen!;
      }
    }

    if (taskId !== undefined) {
      const tid = taskId!;
      let box: TaskRecord[] = [];
      state.tasks.update((m) => {
        const rec = m.get(tid);
        if (rec !== undefined) {
          m.delete(tid);
          box.push(rec!);
        }
      });
      if (box.length > 0) {
        const rec = box.pop()!;
        const prevExec = unsafe { tlsExecId };
        const prevWorker = unsafe { tlsExecWorkerId };
        unsafe {
          tlsExecId = state.execId;
          tlsExecWorkerId = workerId;
        }
        try {
          rec.fn();
        } finally {
          unsafe {
            tlsExecId = prevExec;
            tlsExecWorkerId = prevWorker;
          }
          rec.finished.done.store(true, "release");
          rec.done.trySend(true);
          rec.done.close();
          state.tasksCompleted.add(1, "relaxed");
          state.pendingTasks.sub(1, "acq_rel");
        }
      }
      continue;
    }

    // No work found: exit if shutting down and no pending tasks remain.
    if (
      state.shutdown.load("acquire") &&
      state.pendingTasks.load("acquire") <= 0
    ) {
      return;
    }

    // Park until notified of new work or shutdown.
    state.idleWorkers.add(1, "seq_cst");
    // Re-check after incrementing idleWorkers so a concurrent spawn/shutdown cannot miss us.
    if (
      state.pendingTasks.load("seq_cst") > 0 ||
      state.shutdown.load("seq_cst")
    ) {
      state.idleWorkers.sub(1, "seq_cst");
      if (
        state.shutdown.load("acquire") &&
        state.pendingTasks.load("acquire") <= 0
      ) {
        return;
      }
      await yieldNow();
      continue;
    }
    const woke = await state.wake.receive();
    state.idleWorkers.sub(1, "seq_cst");
    if (
      woke === null &&
      state.shutdown.load("acquire") &&
      state.pendingTasks.load("acquire") <= 0
    ) {
      return;
    }
  }
}

// Multi-worker work-stealing executor with per-worker Chase-Lev deques and a global queue.
export class FishExecutor {
  #inner: shared<ExecutorInner>;
  #workers: Lock<JoinHandle<void>[]>;

  constructor(numWorkers: i64 = 4, queueCapacity: i64 = DEFAULT_DEQUE_CAP) {
    const count = numWorkers < 1 ? 1 : numWorkers;
    let queues: ChaseLevDeque[] = [];
    for (let i: i64 = 0; i < count; i += 1) {
      queues.push(new ChaseLevDeque(queueCapacity));
    }
    const execId = gNextExecId.add(1, "relaxed");
    const inner = shared<ExecutorInner>({
      execId,
      numWorkers: count,
      localQueues: queues,
      globalQueue: new Lock<i64[]>([]),
      tasks: new Lock<Map<i64, TaskRecord>>(new Map<i64, TaskRecord>()),
      nextTaskId: new Atomic<i64>(1),
      pendingTasks: new Atomic<i64>(0),
      tasksSpawned: new Atomic<i64>(0),
      tasksCompleted: new Atomic<i64>(0),
      steals: new Atomic<i64>(0),
      localPops: new Atomic<i64>(0),
      globalPops: new Atomic<i64>(0),
      idleWorkers: new Atomic<i64>(0),
      started: new Atomic<boolean>(false),
      shutdown: new Atomic<boolean>(false),
      wake: new Channel<boolean>(count * 4),
    });
    this.#inner = inner;
    this.#workers = new Lock<JoinHandle<void>[]>([]);
  }

  // Starts the worker pool tasks at most once. Rejects post-shutdown restarts.
  async start(this: Ref<this>): Promise<void> {
    if (this.#inner.shutdown.load("acquire")) return;
    if (
      this.#inner.started.compareExchange(false, true, "acq_rel", "relaxed") !==
      false
    ) {
      return;
    }
    const count = this.#inner.numWorkers;
    let handles: JoinHandle<void>[] = [];
    for (let w: i64 = 0; w < count; w += 1) {
      handles.push(spawn(workerLoop(this.#inner.clone(), w)));
    }
    this.#workers.update((ws) => {
      while (handles.length > 0) {
        ws.push(handles.pop()!);
      }
    });
  }

  // Convenience factory that creates and immediately starts a multi-worker executor.
  static async create(
    numWorkers: i64 = 4,
    queueCapacity: i64 = DEFAULT_DEQUE_CAP,
  ): Promise<FishExecutor> {
    const exec = new FishExecutor(numWorkers, queueCapacity);
    await exec.start();
    return exec;
  }

  // Returns a lightweight spawner handle that can be captured by tasks for nested/fan-out spawning.
  spawner(this: Ref<this>): FishSpawner {
    return new FishSpawner(this.#inner.clone());
  }

  spawn(this: Ref<this>, fn: () => void): FishTaskHandle {
    let fnBox: (() => void)[] = [fn];
    return enqueueTask(this.#inner.clone(), fnBox);
  }

  // Runs fn on the executor and awaits its completion, returning its value.
  async blockOn<T>(this: Ref<this>, fn: () => T): Promise<T> {
    if (this.#inner.shutdown.load("acquire")) {
      panic("FishExecutor.blockOn called after shutdown");
    }
    await this.start();
    const out = shared<{ slot: Lock<T[]> }>({ slot: new Lock<T[]>([]) });
    const outRef = out.clone();
    const fnLock = new Lock<(() => T)[]>([fn]);
    const handle = this.spawn(move () => {
      const f = fnLock.update((s) => s.pop()!);
      const val = f();
      outRef.slot.update((s) => {
        s.push(val);
      });
    });
    await handle.join();
    return out.slot.update((s) => s.pop()!);
  }

  stats(this: Ref<this>): FishExecutorStats {
    return {
      numWorkers: this.#inner.numWorkers,
      tasksSpawned: this.#inner.tasksSpawned.load("acquire"),
      tasksCompleted: this.#inner.tasksCompleted.load("acquire"),
      steals: this.#inner.steals.load("acquire"),
      localPops: this.#inner.localPops.load("acquire"),
      globalPops: this.#inner.globalPops.load("acquire"),
      pendingTasks: this.#inner.pendingTasks.load("acquire"),
    };
  }

  // Signals shutdown, waits for all queued work to finish, and joins all worker handles cleanly.
  async shutdown(this: Ref<this>): Promise<void> {
    this.#inner.shutdown.store(true, "seq_cst");
    this.#inner.wake.close();
    let handles: JoinHandle<void>[] = [];
    this.#workers.update((ws) => {
      while (ws.length > 0) {
        handles.push(ws.pop()!);
      }
    });
    while (handles.length > 0) {
      const h = handles.pop()!;
      try {
        await h.join();
      } catch (_e) {}
    }
    this.#inner.tasks.update((m) => {
      m.clear();
    });
    this.#inner.globalQueue.update((q) => {
      q.length = 0;
    });
  }
}

// Lightweight cloneable handle for spawning nested/fan-out tasks onto a FishExecutor.
export class FishSpawner {
  #inner: shared<ExecutorInner>;

  constructor(inner: shared<ExecutorInner>) {
    this.#inner = inner;
  }

  clone(this: Ref<this>): FishSpawner {
    return new FishSpawner(this.#inner.clone());
  }

  spawn(this: Ref<this>, fn: () => void): FishTaskHandle {
    let fnBox: (() => void)[] = [fn];
    return enqueueTask(this.#inner.clone(), fnBox);
  }
}

function enqueueTask(
  state: shared<ExecutorInner>,
  fnBox: (() => void)[],
): FishTaskHandle {
  if (state.shutdown.load("acquire")) {
    const done = new Channel<boolean>(1);
    done.close();
    const finished = shared<TaskFinishedFlag>({
      done: new Atomic<boolean>(true),
    });
    return new FishTaskHandle(-1, done, finished);
  }
  const taskId = state.nextTaskId.add(1, "relaxed");
  const done = new Channel<boolean>(1);
  const doneForHandle = done.clone();
  const finished = shared<TaskFinishedFlag>({
    done: new Atomic<boolean>(false),
  });
  const finishedForHandle = finished.clone();

  let box = fnBox;
  state.tasks.update((m) => {
    m.set(taskId, { fn: box.pop()!, done, finished });
  });
  state.tasksSpawned.add(1, "relaxed");
  state.pendingTasks.add(1, "seq_cst");

  const curExec = unsafe { tlsExecId };
  const curWorker = unsafe { tlsExecWorkerId };
  let pushedLocal = false;
  if (
    curExec === state.execId &&
    curWorker >= 0 &&
    curWorker < state.numWorkers
  ) {
    pushedLocal = state.localQueues[curWorker as usize].push(taskId);
  }
  if (!pushedLocal) {
    state.globalQueue.update((q) => {
      q.push(taskId);
    });
  }

  if (state.idleWorkers.load("seq_cst") > 0) {
    state.wake.trySend(true);
  }

  return new FishTaskHandle(taskId, doneForHandle, finishedForHandle);
}

// ============================================================================
// Global Registry Backing Flat C-ABI Runtime Unit Entry Points
// ============================================================================

type GlobalExecPool = {
  numWorkers: i64;
  localQueues: ChaseLevDeque[];
  globalQueue: Lock<i64[]>;
  pendingTasks: Atomic<i64>;
  steals: Atomic<i64>;
  nextSeed: Atomic<i64>;
};

const gDequeNextId = new Atomic<i64>(1);
const gDeques = lazy(() => new Lock<Map<i64, ChaseLevDeque>>(new Map<i64, ChaseLevDeque>()));

const gMutexNextId = new Atomic<i64>(1);
const gMutexes = lazy(() => new Lock<Map<i64, FishMutex>>(new Map<i64, FishMutex>()));

const gSemNextId = new Atomic<i64>(1);
const gSems = lazy(() => new Lock<Map<i64, FishSemaphore>>(new Map<i64, FishSemaphore>()));

const gExecPool = lazy(() => new Lock<GlobalExecPool | undefined>(undefined));

export function rtDequeNew(capacity: i64): i64 {
  const id = gDequeNextId.add(1, "relaxed");
  let cap = capacity > 0 ? capacity : DEFAULT_DEQUE_CAP;
  if (cap > MAX_RT_DEQUE_CAP) cap = MAX_RT_DEQUE_CAP;
  const dq = new ChaseLevDeque(cap);
  gDeques.update((m) => {
    m.set(id, dq);
  });
  return id;
}

export function rtDequePush(handle: i64, item: i64): i32 {
  const dq = gDeques.update((m) => {
    const found = m.get(handle);
    return found === undefined ? undefined : found!.clone();
  });
  if (dq === undefined) return 0;
  return dq!.push(item) ? 1 : 0;
}

export function rtDequePop(handle: i64, outItem: MutPtr<i64>): i32 {
  const dq = gDeques.update((m) => {
    const found = m.get(handle);
    return found === undefined ? undefined : found!.clone();
  });
  if (dq === undefined) return 0;
  const v = dq!.pop();
  if (v === undefined) return 0;
  if (!unsafe { outItem.isNull() }) {
    unsafe {
      outItem.write(v!);
    }
  }
  return 1;
}

export function rtDequeSteal(handle: i64, outItem: MutPtr<i64>): i32 {
  const dq = gDeques.update((m) => {
    const found = m.get(handle);
    return found === undefined ? undefined : found!.clone();
  });
  if (dq === undefined) return 0;
  const v = dq!.steal();
  if (v === undefined) return 0;
  if (!unsafe { outItem.isNull() }) {
    unsafe {
      outItem.write(v!);
    }
  }
  return 1;
}

export function rtDequeLen(handle: i64): i64 {
  const dq = gDeques.update((m) => {
    const found = m.get(handle);
    return found === undefined ? undefined : found!.clone();
  });
  if (dq === undefined) return -1;
  return dq!.len();
}

export function rtDequeFree(handle: i64): void {
  gDeques.update((m) => {
    m.delete(handle);
  });
}

export function rtExecInit(numWorkers: i64, queueCap: i64): i32 {
  if (numWorkers < 1 || numWorkers > MAX_RT_WORKERS) return -1;
  let cap = queueCap > 0 ? queueCap : DEFAULT_DEQUE_CAP;
  if (cap > MAX_RT_DEQUE_CAP) cap = MAX_RT_DEQUE_CAP;
  let queues: ChaseLevDeque[] = [];
  for (let i: i64 = 0; i < numWorkers; i += 1) {
    queues.push(new ChaseLevDeque(cap));
  }
  const pool: GlobalExecPool = {
    numWorkers,
    localQueues: queues,
    globalQueue: new Lock<i64[]>([]),
    pendingTasks: new Atomic<i64>(0),
    steals: new Atomic<i64>(0),
    nextSeed: new Atomic<i64>(1),
  };
  gExecPool.update((slot) => {
    slot = pool;
  });
  return 0;
}

export function rtExecSpawn(taskId: i64, workerHint: i64): i32 {
  return gExecPool.update((slot): i32 => {
    if (slot === undefined) return 0;
    const pool = slot!;
    let pushed = false;
    if (workerHint >= 0 && workerHint < pool.numWorkers) {
      pushed = pool.localQueues[workerHint as usize].push(taskId);
    }
    if (!pushed) {
      pool.globalQueue.update((q) => {
        q.push(taskId);
      });
    }
    pool.pendingTasks.add(1, "acq_rel");
    return 1;
  });
}

export function rtExecNext(workerId: i64, outTaskId: MutPtr<i64>): i32 {
  let found = false;
  let tid: i64 = 0;
  gExecPool.update((slot) => {
    if (slot === undefined) return;
    const pool = slot!;
    if (workerId >= 0 && workerId < pool.numWorkers) {
      const local = pool.localQueues[workerId as usize].pop();
      if (local !== undefined) {
        tid = local!;
        found = true;
        return;
      }
    }
    let fromGlobal = false;
    pool.globalQueue.update((q) => {
      if (q.length > 0) {
        tid = q.shift()!;
        fromGlobal = true;
      }
    });
    if (fromGlobal) {
      found = true;
      return;
    }
    const n = pool.numWorkers;
    if (n > 1) {
      const seed = pool.nextSeed.add(1, "relaxed");
      const start = ((workerId >= 0 ? workerId : 0) + 1 + (seed & 0x7fffffff)) % n;
      for (let i: i64 = 0; i < n; i += 1) {
        const victim = (start + i) % n;
        if (victim === workerId) continue;
        const stolen = pool.localQueues[victim as usize].steal();
        if (stolen !== undefined) {
          pool.steals.add(1, "relaxed");
          tid = stolen!;
          found = true;
          return;
        }
      }
    }
  });
  if (!found) return 0;
  if (!unsafe { outTaskId.isNull() }) {
    unsafe {
      outTaskId.write(tid);
    }
  }
  return 1;
}

export function rtExecComplete(): void {
  gExecPool.update((slot) => {
    if (slot !== undefined) {
      let cur = slot!.pendingTasks.load("acquire");
      while (cur > 0) {
        const prev = slot!.pendingTasks.compareExchange(
          cur,
          cur - 1,
          "acq_rel",
          "acquire",
        );
        if (prev === cur) break;
        cur = prev;
      }
    }
  });
}

export function rtExecPending(): i64 {
  return gExecPool.update((slot) =>
    slot === undefined ? 0 : slot!.pendingTasks.load("acquire"),
  );
}

export function rtExecSteals(): i64 {
  return gExecPool.update((slot) =>
    slot === undefined ? 0 : slot!.steals.load("acquire"),
  );
}

export function rtExecShutdown(): void {
  gExecPool.update((slot) => {
    slot = undefined;
  });
}

export function rtMutexNew(): i64 {
  const id = gMutexNextId.add(1, "relaxed");
  const m = new FishMutex();
  gMutexes.update((tbl) => {
    tbl.set(id, m);
  });
  return id;
}

export function rtMutexTryLock(handle: i64): i32 {
  const m = gMutexes.update((tbl) => {
    const found = tbl.get(handle);
    return found === undefined ? undefined : found!.clone();
  });
  if (m === undefined) return 0;
  return m!.tryLock() ? 1 : 0;
}

export function rtMutexLock(handle: i64): i32 {
  const m = gMutexes.update((tbl) => {
    const found = tbl.get(handle);
    return found === undefined ? undefined : found!.clone();
  });
  if (m === undefined) return 0;
  m!.lockSync();
  return 1;
}

export function rtMutexUnlock(handle: i64): i32 {
  const m = gMutexes.update((tbl) => {
    const found = tbl.get(handle);
    return found === undefined ? undefined : found!.clone();
  });
  if (m === undefined) return 0;
  m!.unlock();
  return 1;
}

export function rtMutexFree(handle: i64): void {
  gMutexes.update((tbl) => {
    tbl.delete(handle);
  });
}

export function rtSemNew(initialPermits: i64): i64 {
  const id = gSemNextId.add(1, "relaxed");
  const s = new FishSemaphore(initialPermits);
  gSems.update((tbl) => {
    tbl.set(id, s);
  });
  return id;
}

export function rtSemTryAcquire(handle: i64, count: i64): i32 {
  const s = gSems.update((tbl) => {
    const found = tbl.get(handle);
    return found === undefined ? undefined : found!.clone();
  });
  if (s === undefined) return 0;
  return s!.tryAcquire(count) ? 1 : 0;
}

export function rtSemAcquire(handle: i64, count: i64): i32 {
  const s = gSems.update((tbl) => {
    const found = tbl.get(handle);
    return found === undefined ? undefined : found!.clone();
  });
  if (s === undefined) return 0;
  s!.acquireSync(count);
  return 1;
}

export function rtSemRelease(handle: i64, count: i64): i32 {
  const s = gSems.update((tbl) => {
    const found = tbl.get(handle);
    return found === undefined ? undefined : found!.clone();
  });
  if (s === undefined) return 0;
  s!.release(count);
  return 1;
}

export function rtSemAvailable(handle: i64): i64 {
  const s = gSems.update((tbl) => {
    const found = tbl.get(handle);
    return found === undefined ? undefined : found!.clone();
  });
  if (s === undefined) return -1;
  return s!.available();
}

export function rtSemFree(handle: i64): void {
  gSems.update((tbl) => {
    tbl.delete(handle);
  });
}
