// Pure-Fish bounded exhaustive interleaving model checker.
//
// Runs a concurrent test body across every bounded interleaving of model-checked
// atomics, locks, and channels using a deterministic cooperative baton-passing
// scheduler with preemption bounding, deadlock detection, optional sound state
// deduplication, and exact schedule replay + trace formatting.

const ABORT_SENTINEL = "__fish_interleave_abort__";

const FNV_OFFSET: u64 = 14695981039346656037;

function mixHash(h: u64, v: u64): u64 {
  let x: u64 = h ^ v ^ 0x9e3779b97f4a7c15;
  x = x ^ (x << 13);
  x = x ^ (x >> 7);
  x = x ^ (x << 17);
  return x;
}

function mixI64(h: u64, v: i64): u64 {
  return mixHash(h, v as u64);
}

export type CompareExchangeResult = {
  exchanged: boolean;
  previous: i64;
};

export type FailureKind = "assertion" | "deadlock" | "max_steps" | "panic";

export type TraceStep = {
  step: i64;
  taskId: i64;
  taskName: string;
  op: string;
  detail: string;
  preempted: boolean;
};

export type ScheduleFailure = {
  kind: FailureKind;
  message: string;
  schedule: i64[];
  trace: TraceStep[];
  preemptions: i64;
};

export type ExploreOptions = {
  // Maximum preemptive context switches per schedule. Negative or omitted means unbounded.
  maxPreemptions?: i64;
  // Maximum scheduling steps per execution before reporting livelock. Defaults to 1000.
  maxSteps?: i64;
  // Maximum schedules to explore. Defaults to 10000.
  maxSchedules?: i64;
  // When true, deduplicate equivalent scheduler states using a deterministic
  // primitive-state plus per-task-observation hash. Defaults to false.
  deduplicateStates?: boolean;
  // When true (default), stop on the first failing schedule. When false, keep
  // exploring and retain the minimal failing schedule (fewest preemptions, then steps).
  stopOnFirstFailure?: boolean;
};

export type ExploreResult = {
  ok: boolean;
  schedulesExplored: i64;
  prunedBranches: i64;
  maxPreemptionsSeen: i64;
  failuresFound: i64;
  failure: ScheduleFailure | undefined;
};

export type ReplayOptions = {
  maxSteps?: i64;
};

export type ReplayResult = {
  ok: boolean;
  steps: i64;
  preemptions: i64;
  trace: TraceStep[];
  failure: ScheduleFailure | undefined;
};

type TaskState = "runnable" | "blocked" | "finished";

type TaskSignal = {
  kind: "yield" | "blocked" | "done" | "failed";
  taskId: i64;
  message: string;
};

type TaskRecord = {
  id: i64;
  name: string;
  state: TaskState;
  waitReason: string;
  ranOpThisTurn: boolean;
  opCount: i64;
  obsHash: u64;
  go: Channel<boolean>;
};

type AtomicRecord = {
  id: i64;
  name: string;
  value: i64;
};

type LockRecord = {
  id: i64;
  name: string;
  owner: i64;
  waiters: i64[];
};

type ChannelMetaRecord = {
  id: i64;
  name: string;
  capacity: i64;
  len: i64;
  closed: boolean;
  sendSeq: u64;
  recvSeq: u64;
  sendWaiters: i64[];
  recvWaiters: i64[];
};

type SearchNode = {
  choices: i64[];
  index: usize;
};

type DriverConfig = {
  mode: "explore" | "replay";
  maxPreemptions: i64;
  maxSteps: i64;
  deduplicateStates: boolean;
  replaySchedule: i64[];
};

type PendingSpawn = {
  taskId: i64;
  go: Channel<boolean>;
  body: () => Promise<void>;
};

type SchedulerInner = {
  tasks: TaskRecord[];
  pendingSpawns: PendingSpawn[];
  atomics: AtomicRecord[];
  locks: LockRecord[];
  channels: ChannelMetaRecord[];
  trace: TraceStep[];
  schedule: i64[];
  lastPreempted: boolean;
  preemptionsUsed: i64;
  stepsExecuted: i64;
  spawnedCount: i64;
  joinedCount: i64;
  failureKind: string;
  failureMessage: string;
  hasRun: boolean;
  pruned: boolean;
};

type SchedulerState = {
  currentTask: Atomic<i64>;
  aborted: Atomic<boolean>;
  yielded: Channel<TaskSignal>;
  taskDone: Channel<i64>;
  inner: Lock<SchedulerInner>;
};

type DriverInner = {
  stack: SearchNode[];
  visited: Map<string, i64>;
  prunedBranches: i64;
};

type DriverState = {
  config: DriverConfig;
  inner: Lock<DriverInner>;
};

type ChannelBuf<T> = {
  items: Lock<T[]>;
};

function newSchedulerState(): shared<SchedulerState> {
  return shared({
    currentTask: new Atomic<i64>(-1),
    aborted: new Atomic<boolean>(false),
    yielded: new Channel<TaskSignal>(1),
    taskDone: new Channel<i64>(256),
    inner: new Lock<SchedulerInner>({
      tasks: [],
      pendingSpawns: [],
      atomics: [],
      locks: [],
      channels: [],
      trace: [],
      schedule: [],
      lastPreempted: false,
      preemptionsUsed: 0,
      stepsExecuted: 0,
      spawnedCount: 0,
      joinedCount: 0,
      failureKind: "",
      failureMessage: "",
      hasRun: false,
      pruned: false,
    }),
  });
}

function wakeTaskList(tasks: Mut<TaskRecord[]>, waiters: Mut<i64[]>): void {
  for (let i: usize = 0; i < waiters.length; i++) {
    const wid = waiters[i] as usize;
    if (wid < tasks.length && tasks[wid].state === "blocked") {
      tasks[wid].state = "runnable";
      tasks[wid].waitReason = "";
    }
  }
  waiters.length = 0;
}

function pushUnique(list: Mut<i64[]>, value: i64): void {
  for (let i: usize = 0; i < list.length; i++) {
    if (list[i] === value) return;
  }
  list.push(value);
}

function recordTraceStep(
  st: Mut<SchedulerInner>,
  tid: i64,
  op: string,
  detail: string,
): void {
  const step = st.trace.length as i64;
  const taskName =
    tid >= 0 && (tid as usize) < st.tasks.length
      ? st.tasks[tid as usize].name.clone()
      : "main";
  const preempted = st.lastPreempted;
  st.lastPreempted = false;
  st.trace.push({
    step,
    taskId: tid,
    taskName,
    op,
    detail,
    preempted,
  });
}

function computeStateSignature(
  st: Ref<SchedulerInner>,
  lastTaskId: i64,
): string {
  let h = FNV_OFFSET;
  h = mixI64(h, lastTaskId);
  h = mixI64(h, st.tasks.length as i64);
  for (let i: usize = 0; i < st.tasks.length; i++) {
    const stateCode: i64 =
      st.tasks[i].state === "runnable"
        ? 1
        : st.tasks[i].state === "blocked"
          ? 2
          : 3;
    h = mixI64(h, st.tasks[i].id);
    h = mixI64(h, stateCode);
    h = mixI64(h, st.tasks[i].opCount);
    h = mixHash(h, st.tasks[i].obsHash);
  }
  h = mixI64(h, st.atomics.length as i64);
  for (let i: usize = 0; i < st.atomics.length; i++) {
    h = mixI64(h, st.atomics[i].value);
  }
  h = mixI64(h, st.locks.length as i64);
  for (let i: usize = 0; i < st.locks.length; i++) {
    h = mixI64(h, st.locks[i].owner);
  }
  h = mixI64(h, st.channels.length as i64);
  for (let i: usize = 0; i < st.channels.length; i++) {
    h = mixI64(h, st.channels[i].len);
    h = mixI64(h, st.channels[i].closed ? 1 : 0);
    h = mixHash(h, st.channels[i].sendSeq);
    h = mixHash(h, st.channels[i].recvSeq);
  }
  return String(h);
}

// Yields to the cooperative scheduler if the active task has already executed an
// operation during its current turn. When resumed, marks the task as having used
// its turn for the operation about to execute.
async function beforeOp(sched: shared<SchedulerState>): Promise<i64> {
  if (sched.aborted.load()) panic(ABORT_SENTINEL);
  const tid = sched.currentTask.load();
  if (tid < 0) return -1;

  const needYield = sched.inner.update((st) => {
    if (st.tasks[tid as usize].ranOpThisTurn) {
      st.tasks[tid as usize].ranOpThisTurn = false;
      return true;
    }
    st.tasks[tid as usize].ranOpThisTurn = true;
    return false;
  });

  if (needYield) {
    const go = sched.inner.update((st) => st.tasks[tid as usize].go.clone());
    await sched.yielded.send({ kind: "yield", taskId: tid, message: "" });
    const cont = await go.receive();
    if (cont !== true || sched.aborted.load()) panic(ABORT_SENTINEL);
    sched.inner.update((st) => {
      st.tasks[tid as usize].ranOpThisTurn = true;
    });
  }
  return tid;
}

// Parks the active task in the blocked state and notifies the scheduler.
async function parkBlocked(
  sched: shared<SchedulerState>,
  tid: i64,
): Promise<void> {
  const go = sched.inner.update((st) => st.tasks[tid as usize].go.clone());
  await sched.yielded.send({ kind: "blocked", taskId: tid, message: "" });
  const cont = await go.receive();
  if (cont !== true || sched.aborted.load()) panic(ABORT_SENTINEL);
}

// Model-checked 64-bit integer atomic yielding at every operation.
export class ModelAtomic {
  readonly id: i64;
  readonly name: string;
  #sched: shared<SchedulerState>;

  constructor(sched: shared<SchedulerState>, id: i64, name: string) {
    this.#sched = sched;
    this.id = id;
    this.name = name;
  }

  clone(this: Ref<this>): ModelAtomic {
    return new ModelAtomic(this.#sched.clone(), this.id, this.name.clone());
  }

  // Non-yielding read for post-run assertions outside scheduled tasks.
  peek(this: Ref<this>): i64 {
    const id = this.id as usize;
    return this.#sched.inner.update((st) => st.atomics[id].value);
  }

  async load(this: Ref<this>, label: string = ""): Promise<i64> {
    const tid = await beforeOp(this.#sched.clone());
    const id = this.id as usize;
    const atomName = this.name.clone();
    const opName = label.length > 0 ? label : "atomic.load";
    return this.#sched.inner.update((st) => {
      const val = st.atomics[id].value;
      if (tid >= 0) {
        st.tasks[tid as usize].opCount += 1;
        st.tasks[tid as usize].obsHash = mixI64(
          st.tasks[tid as usize].obsHash,
          val,
        );
      }
      recordTraceStep(st, tid, opName, `${atomName} -> ${String(val)}`);
      return val;
    });
  }

  async store(this: Ref<this>, value: i64, label: string = ""): Promise<void> {
    const tid = await beforeOp(this.#sched.clone());
    const id = this.id as usize;
    const atomName = this.name.clone();
    const opName = label.length > 0 ? label : "atomic.store";
    this.#sched.inner.update((st) => {
      st.atomics[id].value = value;
      if (tid >= 0) {
        st.tasks[tid as usize].opCount += 1;
      }
      recordTraceStep(st, tid, opName, `${atomName} = ${String(value)}`);
    });
  }

  async fetchAdd(
    this: Ref<this>,
    delta: i64,
    label: string = "",
  ): Promise<i64> {
    const tid = await beforeOp(this.#sched.clone());
    const id = this.id as usize;
    const atomName = this.name.clone();
    const opName = label.length > 0 ? label : "atomic.fetchAdd";
    return this.#sched.inner.update((st) => {
      const prev = st.atomics[id].value;
      const next = prev + delta;
      st.atomics[id].value = next;
      if (tid >= 0) {
        st.tasks[tid as usize].opCount += 1;
        st.tasks[tid as usize].obsHash = mixI64(
          st.tasks[tid as usize].obsHash,
          prev,
        );
      }
      recordTraceStep(
        st,
        tid,
        opName,
        `${atomName} (${String(prev)} -> ${String(next)})`,
      );
      return prev;
    });
  }

  async fetchSub(
    this: Ref<this>,
    delta: i64,
    label: string = "",
  ): Promise<i64> {
    const tid = await beforeOp(this.#sched.clone());
    const id = this.id as usize;
    const atomName = this.name.clone();
    const opName = label.length > 0 ? label : "atomic.fetchSub";
    return this.#sched.inner.update((st) => {
      const prev = st.atomics[id].value;
      const next = prev - delta;
      st.atomics[id].value = next;
      if (tid >= 0) {
        st.tasks[tid as usize].opCount += 1;
        st.tasks[tid as usize].obsHash = mixI64(
          st.tasks[tid as usize].obsHash,
          prev,
        );
      }
      recordTraceStep(
        st,
        tid,
        opName,
        `${atomName} (${String(prev)} -> ${String(next)})`,
      );
      return prev;
    });
  }

  async compareExchange(
    this: Ref<this>,
    expected: i64,
    desired: i64,
    label: string = "",
  ): Promise<CompareExchangeResult> {
    const tid = await beforeOp(this.#sched.clone());
    const id = this.id as usize;
    const atomName = this.name.clone();
    const opName = label.length > 0 ? label : "atomic.cas";
    return this.#sched.inner.update((st) => {
      const prev = st.atomics[id].value;
      const exchanged = prev === expected;
      if (exchanged) {
        st.atomics[id].value = desired;
      }
      if (tid >= 0) {
        st.tasks[tid as usize].opCount += 1;
        let h = mixI64(st.tasks[tid as usize].obsHash, prev);
        h = mixI64(h, exchanged ? 1 : 0);
        st.tasks[tid as usize].obsHash = h;
      }
      const detail = exchanged
        ? `${atomName} ok (${String(prev)} -> ${String(desired)})`
        : `${atomName} fail (actual ${String(prev)} != ${String(expected)})`;
      recordTraceStep(st, tid, opName, detail);
      return { exchanged, previous: prev };
    });
  }
}

// Model-checked non-reentrant mutual exclusion lock yielding at acquire and release.
export class ModelLock {
  readonly id: i64;
  readonly name: string;
  #sched: shared<SchedulerState>;

  constructor(sched: shared<SchedulerState>, id: i64, name: string) {
    this.#sched = sched;
    this.id = id;
    this.name = name;
  }

  clone(this: Ref<this>): ModelLock {
    return new ModelLock(this.#sched.clone(), this.id, this.name.clone());
  }

  isLocked(this: Ref<this>): boolean {
    const id = this.id as usize;
    return this.#sched.inner.update((st) => st.locks[id].owner >= 0);
  }

  owner(this: Ref<this>): i64 {
    const id = this.id as usize;
    return this.#sched.inner.update((st) => st.locks[id].owner);
  }

  async lock(this: Ref<this>, label: string = ""): Promise<void> {
    const id = this.id as usize;
    const lockName = this.name.clone();
    while (true) {
      const tid = await beforeOp(this.#sched.clone());
      const acquired = this.#sched.inner.update((st) => {
        if (st.locks[id].owner < 0) {
          st.locks[id].owner = tid;
          if (tid >= 0) {
            st.tasks[tid as usize].opCount += 1;
            st.tasks[tid as usize].obsHash = mixI64(
              st.tasks[tid as usize].obsHash,
              1,
            );
          }
          const opName = label.length > 0 ? label : "lock.acquire";
          recordTraceStep(st, tid, opName, lockName.clone());
          return true;
        }
        const holder = st.locks[id].owner;
        const holderName =
          holder >= 0 && (holder as usize) < st.tasks.length
            ? st.tasks[holder as usize].name.clone()
            : "unknown";
        const reason = `lock:${lockName} (held by T${String(holder)}:${holderName})`;
        const opName = label.length > 0 ? `${label}.wait` : "lock.wait";
        recordTraceStep(st, tid, opName, reason.clone());
        if (tid >= 0) {
          st.tasks[tid as usize].state = "blocked";
          st.tasks[tid as usize].waitReason = reason;
          st.tasks[tid as usize].ranOpThisTurn = false;
          pushUnique(st.locks[id].waiters, tid);
        }
        return false;
      });
      if (acquired) return;
      if (tid < 0) return;
      await parkBlocked(this.#sched.clone(), tid);
    }
  }

  async unlock(this: Ref<this>, label: string = ""): Promise<void> {
    if (this.#sched.aborted.load()) return;
    const tid = await beforeOp(this.#sched.clone());
    const id = this.id as usize;
    const lockName = this.name.clone();
    const opName = label.length > 0 ? label : "lock.unlock";
    const errMsg: string = this.#sched.inner.update((st) => {
      if (st.locks[id].owner !== tid) {
        return `task T${String(tid)} attempted to unlock ${lockName} owned by T${String(st.locks[id].owner)}`;
      }
      st.locks[id].owner = -1;
      wakeTaskList(st.tasks, st.locks[id].waiters);
      if (tid >= 0) {
        st.tasks[tid as usize].opCount += 1;
      }
      recordTraceStep(st, tid, opName, lockName.clone());
      return "";
    });
    if (errMsg.length > 0) {
      panic(errMsg);
    }
  }

  async withLock<T>(
    this: Ref<this>,
    fn: () => Promise<T>,
    label: string = "",
  ): Promise<T> {
    await this.lock(label);
    try {
      return await fn();
    } finally {
      await this.unlock(label);
    }
  }
}

// Model-checked bounded FIFO channel yielding at every send, recv, trySend, tryRecv, and close.
export class ModelChannel<T> {
  readonly id: i64;
  readonly name: string;
  readonly capacity: i64;
  #sched: shared<SchedulerState>;
  #buf: shared<ChannelBuf<T>>;

  constructor(
    sched: shared<SchedulerState>,
    id: i64,
    name: string,
    capacity: i64,
    buf: shared<ChannelBuf<T>>,
  ) {
    this.#sched = sched;
    this.id = id;
    this.name = name;
    this.capacity = capacity;
    this.#buf = buf;
  }

  clone(this: Ref<this>): ModelChannel<T> {
    return new ModelChannel<T>(
      this.#sched.clone(),
      this.id,
      this.name.clone(),
      this.capacity,
      this.#buf.clone(),
    );
  }

  isClosed(this: Ref<this>): boolean {
    const id = this.id as usize;
    return this.#sched.inner.update((st) => st.channels[id].closed);
  }

  len(this: Ref<this>): i64 {
    const id = this.id as usize;
    return this.#sched.inner.update((st) => st.channels[id].len);
  }

  async send(this: Ref<this>, value: T, label: string = ""): Promise<boolean> {
    const id = this.id as usize;
    const chName = this.name.clone();
    let pending: T[] = [value];
    while (true) {
      const tid = await beforeOp(this.#sched.clone());
      // Outcome: 1 = sent, 0 = closed, -1 = blocked (full)
      const outcome = this.#sched.inner.update((st) => {
        if (st.channels[id].closed) {
          if (tid >= 0) {
            st.tasks[tid as usize].opCount += 1;
            st.tasks[tid as usize].obsHash = mixI64(
              st.tasks[tid as usize].obsHash,
              0,
            );
          }
          const opName = label.length > 0 ? label : "chan.send.closed";
          recordTraceStep(st, tid, opName, chName.clone());
          return 0;
        }
        if (st.channels[id].len < st.channels[id].capacity) {
          const v = pending.pop()!;
          this.#buf.items.update((items) => {
            items.push(v);
          });
          st.channels[id].len += 1;
          st.channels[id].sendSeq += 1 as u64;
          const seq = st.channels[id].sendSeq;
          const curLen = st.channels[id].len;
          const cap = st.channels[id].capacity;
          wakeTaskList(st.tasks, st.channels[id].recvWaiters);
          if (tid >= 0) {
            st.tasks[tid as usize].opCount += 1;
            st.tasks[tid as usize].obsHash = mixHash(
              st.tasks[tid as usize].obsHash,
              seq,
            );
          }
          const opName = label.length > 0 ? label : "chan.send";
          recordTraceStep(
            st,
            tid,
            opName,
            `${chName} (len=${String(curLen)}/${String(cap)})`,
          );
          return 1;
        }
        const curLen = st.channels[id].len;
        const cap = st.channels[id].capacity;
        const reason = `chan.send:${chName} (full ${String(curLen)}/${String(cap)})`;
        const opName = label.length > 0 ? `${label}.wait` : "chan.send.wait";
        recordTraceStep(st, tid, opName, reason.clone());
        if (tid >= 0) {
          st.tasks[tid as usize].state = "blocked";
          st.tasks[tid as usize].waitReason = reason;
          st.tasks[tid as usize].ranOpThisTurn = false;
          pushUnique(st.channels[id].sendWaiters, tid);
        }
        return -1;
      });
      if (outcome === 1) return true;
      if (outcome === 0) return false;
      if (tid < 0) return false;
      await parkBlocked(this.#sched.clone(), tid);
    }
  }

  async recv(this: Ref<this>, label: string = ""): Promise<T | undefined> {
    const id = this.id as usize;
    const chName = this.name.clone();
    while (true) {
      const tid = await beforeOp(this.#sched.clone());
      // Outcome: 1 = received, 0 = closed+empty, -1 = blocked (empty)
      let received: T[] = [];
      const outcome = this.#sched.inner.update((st) => {
        if (st.channels[id].len > 0) {
          this.#buf.items.update((items) => {
            const v = items.shift()!;
            received.push(v);
          });
          st.channels[id].len -= 1;
          st.channels[id].recvSeq += 1 as u64;
          const seq = st.channels[id].recvSeq;
          const curLen = st.channels[id].len;
          const cap = st.channels[id].capacity;
          wakeTaskList(st.tasks, st.channels[id].sendWaiters);
          if (tid >= 0) {
            st.tasks[tid as usize].opCount += 1;
            st.tasks[tid as usize].obsHash = mixHash(
              st.tasks[tid as usize].obsHash,
              seq,
            );
          }
          const opName = label.length > 0 ? label : "chan.recv";
          recordTraceStep(
            st,
            tid,
            opName,
            `${chName} (len=${String(curLen)}/${String(cap)})`,
          );
          return 1;
        }
        if (st.channels[id].closed) {
          if (tid >= 0) {
            st.tasks[tid as usize].opCount += 1;
            st.tasks[tid as usize].obsHash = mixI64(
              st.tasks[tid as usize].obsHash,
              -1,
            );
          }
          const opName = label.length > 0 ? label : "chan.recv.closed";
          recordTraceStep(st, tid, opName, chName.clone());
          return 0;
        }
        const reason = `chan.recv:${chName} (empty)`;
        const opName = label.length > 0 ? `${label}.wait` : "chan.recv.wait";
        recordTraceStep(st, tid, opName, reason.clone());
        if (tid >= 0) {
          st.tasks[tid as usize].state = "blocked";
          st.tasks[tid as usize].waitReason = reason;
          st.tasks[tid as usize].ranOpThisTurn = false;
          pushUnique(st.channels[id].recvWaiters, tid);
        }
        return -1;
      });
      if (outcome === 1) return received.pop()!;
      if (outcome === 0) return undefined;
      if (tid < 0) return undefined;
      await parkBlocked(this.#sched.clone(), tid);
    }
  }

  async trySend(
    this: Ref<this>,
    value: T,
    label: string = "",
  ): Promise<boolean> {
    const tid = await beforeOp(this.#sched.clone());
    const id = this.id as usize;
    const chName = this.name.clone();
    const opName = label.length > 0 ? label : "chan.trySend";
    let pending: T[] = [value];
    return this.#sched.inner.update((st) => {
      if (!st.channels[id].closed && st.channels[id].len < st.channels[id].capacity) {
        const v = pending.pop()!;
        this.#buf.items.update((items) => {
          items.push(v);
        });
        st.channels[id].len += 1;
        st.channels[id].sendSeq += 1 as u64;
        const seq = st.channels[id].sendSeq;
        const curLen = st.channels[id].len;
        const cap = st.channels[id].capacity;
        wakeTaskList(st.tasks, st.channels[id].recvWaiters);
        if (tid >= 0) {
          st.tasks[tid as usize].opCount += 1;
          st.tasks[tid as usize].obsHash = mixHash(
            st.tasks[tid as usize].obsHash,
            seq,
          );
        }
        recordTraceStep(
          st,
          tid,
          opName,
          `${chName} ok (len=${String(curLen)}/${String(cap)})`,
        );
        return true;
      }
      if (tid >= 0) {
        st.tasks[tid as usize].opCount += 1;
        st.tasks[tid as usize].obsHash = mixI64(
          st.tasks[tid as usize].obsHash,
          0,
        );
      }
      const status = st.channels[id].closed ? "closed" : "full";
      recordTraceStep(st, tid, opName, `${chName} ${status}`);
      return false;
    });
  }

  async tryRecv(this: Ref<this>, label: string = ""): Promise<T | undefined> {
    const tid = await beforeOp(this.#sched.clone());
    const id = this.id as usize;
    const chName = this.name.clone();
    const opName = label.length > 0 ? label : "chan.tryRecv";
    let received: T[] = [];
    const ok = this.#sched.inner.update((st) => {
      if (st.channels[id].len > 0) {
        this.#buf.items.update((items) => {
          const v = items.shift()!;
          received.push(v);
        });
        st.channels[id].len -= 1;
        st.channels[id].recvSeq += 1 as u64;
        const seq = st.channels[id].recvSeq;
        const curLen = st.channels[id].len;
        const cap = st.channels[id].capacity;
        wakeTaskList(st.tasks, st.channels[id].sendWaiters);
        if (tid >= 0) {
          st.tasks[tid as usize].opCount += 1;
          st.tasks[tid as usize].obsHash = mixHash(
            st.tasks[tid as usize].obsHash,
            seq,
          );
        }
        recordTraceStep(
          st,
          tid,
          opName,
          `${chName} ok (len=${String(curLen)}/${String(cap)})`,
        );
        return true;
      }
      if (tid >= 0) {
        st.tasks[tid as usize].opCount += 1;
        st.tasks[tid as usize].obsHash = mixI64(
          st.tasks[tid as usize].obsHash,
          -2,
        );
      }
      recordTraceStep(st, tid, opName, `${chName} empty`);
      return false;
    });
    return ok ? received.pop()! : undefined;
  }

  async close(this: Ref<this>, label: string = ""): Promise<void> {
    if (this.#sched.aborted.load()) return;
    const tid = await beforeOp(this.#sched.clone());
    const id = this.id as usize;
    const chName = this.name.clone();
    const opName = label.length > 0 ? label : "chan.close";
    this.#sched.inner.update((st) => {
      st.channels[id].closed = true;
      wakeTaskList(st.tasks, st.channels[id].sendWaiters);
      wakeTaskList(st.tasks, st.channels[id].recvWaiters);
      if (tid >= 0) {
        st.tasks[tid as usize].opCount += 1;
      }
      recordTraceStep(st, tid, opName, chName.clone());
    });
  }
}

async function invokeTaskBody(body: () => Promise<void>): Promise<void> {
  await body();
}

async function runModelTask(
  sched: shared<SchedulerState>,
  taskId: i64,
  go: Channel<boolean>,
  body: () => Promise<void>,
): Promise<void> {
  try {
    const first = await go.receive();
    if (first !== true || sched.aborted.load()) return;

    let failed = false;
    let failMsg = "";
    try {
      await spawn(invokeTaskBody(body)).join();
    } catch (e) {
      const msg = e.message;
      if (!msg.includes(ABORT_SENTINEL)) {
        failed = true;
        failMsg = msg;
      }
    }
    if (sched.aborted.load()) return;

    if (failed) {
      const msgCopy = failMsg.clone();
      sched.inner.update((st) => {
        st.tasks[taskId as usize].state = "finished";
        if (st.failureKind.length === 0) {
          st.failureKind = "panic";
          st.failureMessage = msgCopy.clone();
        }
      });
      await sched.yielded.send({ kind: "failed", taskId, message: failMsg });
      return;
    }

    sched.inner.update((st) => {
      st.tasks[taskId as usize].state = "finished";
    });
    await sched.yielded.send({ kind: "done", taskId, message: "" });
  } finally {
    await sched.taskDone.send(taskId);
  }
}

async function abortAndJoinTasks(sched: shared<SchedulerState>): Promise<void> {
  sched.aborted.store(true);
  const info = sched.inner.update((st) => {
    st.pendingSpawns.length = 0;
    let out: Channel<boolean>[] = [];
    for (let i: usize = 0; i < st.tasks.length; i++) {
      out.push(st.tasks[i].go.clone());
    }
    const remaining = st.spawnedCount - st.joinedCount;
    st.joinedCount = st.spawnedCount;
    return { channels: out, remaining };
  });
  for (let i: usize = 0; i < info.channels.length; i++) {
    info.channels[i].close();
  }
  sched.yielded.close();

  for (let i: i64 = 0; i < info.remaining; i++) {
    await sched.taskDone.receive();
  }
  sched.taskDone.close();
}

function buildDeadlockMessage(st: Ref<SchedulerInner>): string {
  let parts: string[] = [];
  for (let i: usize = 0; i < st.tasks.length; i++) {
    if (st.tasks[i].state === "blocked") {
      parts.push(
        `T${String(st.tasks[i].id)}:${st.tasks[i].name} waiting on ${st.tasks[i].waitReason}`,
      );
    }
  }
  return `deadlock detected: ${parts.join("; ")}`;
}

// Execution context passed to each interleaving run.
export class Model {
  #sched: shared<SchedulerState>;
  #driver: shared<DriverState>;

  constructor(sched: shared<SchedulerState>, driver: shared<DriverState>) {
    this.#sched = sched;
    this.#driver = driver;
  }

  clone(this: Ref<this>): Model {
    return new Model(this.#sched.clone(), this.#driver.clone());
  }

  atomic(this: Ref<this>, initial: i64 = 0, name: string = ""): ModelAtomic {
    const id = this.#sched.inner.update((st) => {
      const nextId = st.atomics.length as i64;
      const actualName =
        name.length > 0 ? name.clone() : `atomic_${String(nextId)}`;
      st.atomics.push({ id: nextId, name: actualName, value: initial });
      return nextId;
    });
    const resolvedName =
      name.length > 0 ? name : `atomic_${String(id)}`;
    return new ModelAtomic(this.#sched.clone(), id, resolvedName);
  }

  lock(this: Ref<this>, name: string = ""): ModelLock {
    const id = this.#sched.inner.update((st) => {
      const nextId = st.locks.length as i64;
      const actualName =
        name.length > 0 ? name.clone() : `lock_${String(nextId)}`;
      st.locks.push({ id: nextId, name: actualName, owner: -1, waiters: [] });
      return nextId;
    });
    const resolvedName = name.length > 0 ? name : `lock_${String(id)}`;
    return new ModelLock(this.#sched.clone(), id, resolvedName);
  }

  channel<T>(
    this: Ref<this>,
    capacity: i64 = 1,
    name: string = "",
  ): ModelChannel<T> {
    const cap = capacity < 1 ? 1 : capacity;
    const id = this.#sched.inner.update((st) => {
      const nextId = st.channels.length as i64;
      const actualName =
        name.length > 0 ? name.clone() : `chan_${String(nextId)}`;
      st.channels.push({
        id: nextId,
        name: actualName,
        capacity: cap,
        len: 0,
        closed: false,
        sendSeq: 0 as u64,
        recvSeq: 0 as u64,
        sendWaiters: [],
        recvWaiters: [],
      });
      return nextId;
    });
    const resolvedName = name.length > 0 ? name : `chan_${String(id)}`;
    const buf = shared<ChannelBuf<T>>({ items: new Lock<T[]>([]) });
    return new ModelChannel<T>(this.#sched.clone(), id, resolvedName, cap, buf);
  }

  spawn(this: Ref<this>, name: string, body: () => Promise<void>): i64 {
    const go = new Channel<boolean>(1);
    const goForTask = go.clone();
    let box: (() => Promise<void>)[] = [body];
    return this.#sched.inner.update((st) => {
      const nextId = st.tasks.length as i64;
      const taskName = name.length > 0 ? name.clone() : `t${String(nextId)}`;
      st.tasks.push({
        id: nextId,
        name: taskName,
        state: "runnable",
        waitReason: "",
        ranOpThisTurn: false,
        opCount: 0,
        obsHash: FNV_OFFSET,
        go,
      });
      st.pendingSpawns.push({ taskId: nextId, go: goForTask, body: box.pop()! });
      return nextId;
    });
  }

  // Explicit scheduling yield point for tests that want a custom preemption boundary.
  async yieldNow(this: Ref<this>, label: string = "yield"): Promise<void> {
    const tid = await beforeOp(this.#sched.clone());
    this.#sched.inner.update((st) => {
      if (tid >= 0) {
        st.tasks[tid as usize].opCount += 1;
      }
      recordTraceStep(st, tid, label, "");
    });
  }

  // Records an assertion failure without panicking, preserving the full schedule and trace.
  check(this: Ref<this>, condition: boolean, message: string): void {
    if (condition) return;
    this.fail(message);
  }

  fail(this: Ref<this>, message: string): void {
    this.#sched.inner.update((st) => {
      if (st.pruned) return;
      if (st.failureKind.length === 0) {
        st.failureKind = "assertion";
        st.failureMessage = message.clone();
      }
    });
  }

  // Runs all spawned tasks to completion (or deadlock / failure) under the active schedule.
  async run(this: Ref<this>): Promise<void> {
    const alreadyRan = this.#sched.inner.update((st) => {
      if (st.hasRun) return true;
      st.hasRun = true;
      return false;
    });
    if (alreadyRan) return;

    const maxSteps = this.#driver.config.maxSteps;
    const maxPreemptions = this.#driver.config.maxPreemptions;
    const deduplicateStates = this.#driver.config.deduplicateStates;
    const isReplay = this.#driver.config.mode === "replay";

    let lastTaskId: i64 = -1;
    let preemptionsUsed: i64 = 0;
    let depth: usize = 0;

    while (true) {
      let pending = this.#sched.inner.update((st) => {
        let out: PendingSpawn[] = [];
        while (st.pendingSpawns.length > 0) {
          out.push(st.pendingSpawns.pop()!);
          st.spawnedCount += 1;
        }
        return out;
      });
      while (pending.length > 0) {
        const p = pending.pop()!;
        spawn(runModelTask(this.#sched.clone(), p.taskId, p.go, p.body));
      }

      const checkFailure = this.#sched.inner.update(
        (st) => st.failureKind.length > 0,
      );
      if (checkFailure) break;

      const stepCount = this.#sched.inner.update((st) => st.stepsExecuted);
      if (stepCount >= maxSteps) {
        this.#sched.inner.update((st) => {
          if (st.failureKind.length === 0) {
            st.failureKind = "max_steps";
            st.failureMessage = `exceeded maxSteps (${String(maxSteps)})`;
          }
        });
        break;
      }

      const snap = this.#sched.inner.update((st) => {
        let runnable: i64[] = [];
        let blockedCount: i64 = 0;
        let lastStillRunnable = false;
        for (let i: usize = 0; i < st.tasks.length; i++) {
          if (st.tasks[i].state === "runnable") {
            const taskId = st.tasks[i].id;
            runnable.push(taskId);
            if (taskId === lastTaskId) lastStillRunnable = true;
          } else if (st.tasks[i].state === "blocked") {
            blockedCount += 1;
          }
        }
        const sig =
          deduplicateStates && !isReplay
            ? computeStateSignature(st, maxPreemptions >= 0 ? lastTaskId : -1)
            : "";
        return { runnable, blockedCount, lastStillRunnable, sig };
      });

      if (snap.runnable.length === 0) {
        if (snap.blockedCount > 0) {
          this.#sched.inner.update((st) => {
            if (st.failureKind.length === 0) {
              st.failureKind = "deadlock";
              st.failureMessage = buildDeadlockMessage(st);
            }
          });
        }
        break;
      }

      // Build ordered allowed choices: non-preemptive continuation first (if runnable),
      // followed by remaining runnable tasks in ascending task ID order if preemption budget allows.
      let allowed: i64[] = [];
      if (snap.lastStillRunnable) {
        allowed.push(lastTaskId);
        const canPreempt =
          maxPreemptions < 0 || preemptionsUsed < maxPreemptions;
        if (canPreempt) {
          for (let i: usize = 0; i < snap.runnable.length; i++) {
            if (snap.runnable[i] !== lastTaskId) {
              allowed.push(snap.runnable[i]);
            }
          }
        }
      } else {
        for (let i: usize = 0; i < snap.runnable.length; i++) {
          allowed.push(snap.runnable[i]);
        }
      }

      let chosen: i64 = -1;
      let prunedNow = false;
      if (isReplay) {
        if (depth < this.#driver.config.replaySchedule.length) {
          const want = this.#driver.config.replaySchedule[depth];
          let isRunnable = false;
          for (let i: usize = 0; i < snap.runnable.length; i++) {
            if (snap.runnable[i] === want) {
              isRunnable = true;
              break;
            }
          }
          if (!isRunnable) {
            this.#sched.inner.update((st) => {
              if (st.failureKind.length === 0) {
                st.failureKind = "assertion";
                st.failureMessage = `replay mismatch at step ${String(depth)}: task T${String(want)} is not runnable`;
              }
            });
            break;
          }
          chosen = want;
        } else {
          chosen = allowed[0];
        }
      } else {
        const pick = this.#driver.inner.update((drv) => {
          if (depth < drv.stack.length) {
            return {
              chosen: drv.stack[depth].choices[drv.stack[depth].index],
              pruned: false,
            };
          }
          if (deduplicateStates && snap.sig.length > 0) {
            const prevPreempts = drv.visited.get(snap.sig);
            if (
              prevPreempts !== undefined &&
              prevPreempts <= preemptionsUsed
            ) {
              drv.prunedBranches += 1;
              return { chosen: -1 as i64, pruned: true };
            }
            drv.visited.set(snap.sig.clone(), preemptionsUsed);
          }
          drv.stack.push({ choices: allowed, index: 0 });
          return {
            chosen: drv.stack[depth].choices[0],
            pruned: false,
          };
        });
        if (pick.pruned) {
          prunedNow = true;
          this.#sched.inner.update((st) => {
            st.pruned = true;
          });
        } else {
          chosen = pick.chosen;
        }
      }

      if (prunedNow) break;

      const preempted = snap.lastStillRunnable && chosen !== lastTaskId;
      if (preempted) {
        preemptionsUsed += 1;
      }

      const go = this.#sched.inner.update((st) => {
        st.schedule.push(chosen);
        st.lastPreempted = preempted;
        st.preemptionsUsed = preemptionsUsed;
        st.stepsExecuted += 1;
        return st.tasks[chosen as usize].go.clone();
      });

      this.#sched.currentTask.store(chosen);
      await go.send(true);
      const sig = await this.#sched.yielded.receive();
      this.#sched.currentTask.store(-1);

      if (sig === undefined) break;
      if (sig.kind === "failed") break;

      lastTaskId = chosen;
      depth += 1;
    }

    await abortAndJoinTasks(this.#sched.clone());
  }
}

function toFailureKind(raw: string): FailureKind {
  if (raw === "deadlock") return "deadlock";
  if (raw === "max_steps") return "max_steps";
  if (raw === "panic") return "panic";
  return "assertion";
}

function cloneTrace(src: Ref<TraceStep[]>): TraceStep[] {
  let out: TraceStep[] = [];
  for (let i: usize = 0; i < src.length; i++) {
    out.push({
      step: src[i].step,
      taskId: src[i].taskId,
      taskName: src[i].taskName.clone(),
      op: src[i].op.clone(),
      detail: src[i].detail.clone(),
      preempted: src[i].preempted,
    });
  }
  return out;
}

function cloneSchedule(src: Ref<i64[]>): i64[] {
  let out: i64[] = [];
  for (let i: usize = 0; i < src.length; i++) {
    out.push(src[i]);
  }
  return out;
}

function isBetterFailure(
  candidate: Ref<ScheduleFailure>,
  current: Ref<ScheduleFailure>,
): boolean {
  if (candidate.preemptions < current.preemptions) return true;
  if (candidate.preemptions > current.preemptions) return false;
  return candidate.schedule.length < current.schedule.length;
}

function advanceStack(stack: Mut<SearchNode[]>): boolean {
  while (stack.length > 0) {
    const topIdx = stack.length - 1;
    if (stack[topIdx].index + 1 < stack[topIdx].choices.length) {
      stack[topIdx].index += 1;
      return true;
    }
    stack.pop();
  }
  return false;
}

// Formats a failing schedule and its step-by-step operation trace into a readable report.
export function formatTrace(failure: Ref<ScheduleFailure>): string {
  let schedParts: string[] = [];
  for (let i: usize = 0; i < failure.schedule.length; i++) {
    schedParts.push(String(failure.schedule[i]));
  }
  const preemptWord =
    failure.preemptions === 1 ? "preemption" : "preemptions";
  let lines: string[] = [
    `Interleaving failure (${failure.kind}): ${failure.message}`,
    `Schedule: [${schedParts.join(", ")}] (${String(failure.schedule.length)} steps, ${String(failure.preemptions)} ${preemptWord})`,
    "Trace:",
  ];
  for (let i: usize = 0; i < failure.trace.length; i++) {
    const tag = failure.trace[i].preempted ? " [PREEMPT]" : "";
    const detailPart =
      failure.trace[i].detail.length > 0 ? ` ${failure.trace[i].detail}` : "";
    lines.push(
      `  #${String(failure.trace[i].step)} [T${String(failure.trace[i].taskId)}:${failure.trace[i].taskName}] ${failure.trace[i].op}${detailPart}${tag}`,
    );
  }
  return lines.join("\n");
}

// Explores every bounded interleaving of `fn` via deterministic DFS with optional
// preemption bounding and state-hash deduplication.
export async function exploreInterleavings(
  fn: (model: Model) => Promise<void>,
  opts: ExploreOptions = {},
): Promise<ExploreResult> {
  const maxPreemptions =
    opts.maxPreemptions !== undefined ? opts.maxPreemptions : -1;
  const maxSteps = opts.maxSteps !== undefined ? opts.maxSteps : 1000;
  const maxSchedules =
    opts.maxSchedules !== undefined ? opts.maxSchedules : 10000;
  const deduplicateStates = opts.deduplicateStates === true;
  const stopOnFirstFailure = opts.stopOnFirstFailure !== false;

  const driver = shared<DriverState>({
    config: {
      mode: "explore",
      maxPreemptions,
      maxSteps,
      deduplicateStates,
      replaySchedule: [],
    },
    inner: new Lock<DriverInner>({
      stack: [],
      visited: new Map<string, i64>(),
      prunedBranches: 0,
    }),
  });

  let schedulesExplored: i64 = 0;
  let maxPreemptionsSeen: i64 = 0;
  let failuresFound: i64 = 0;
  let bestFailure: ScheduleFailure | undefined = undefined;

  while (schedulesExplored < maxSchedules) {
    const sched = newSchedulerState();
    const model = new Model(sched.clone(), driver.clone());
    const modelForAutoRun = model.clone();

    await fn(model);
    if (!sched.inner.update((st) => st.hasRun)) {
      await modelForAutoRun.run();
    } else {
      await abortAndJoinTasks(sched.clone());
    }

    const outcome = sched.inner.update((st) => {
      const hasFail = st.failureKind.length > 0;
      return {
        pruned: st.pruned,
        preemptions: st.preemptionsUsed,
        hasFail,
        kind: st.failureKind.clone(),
        message: st.failureMessage.clone(),
        schedule: hasFail ? cloneSchedule(st.schedule) : [],
        trace: hasFail ? cloneTrace(st.trace) : [],
      };
    });

    if (!outcome.pruned) {
      schedulesExplored += 1;
      if (outcome.preemptions > maxPreemptionsSeen) {
        maxPreemptionsSeen = outcome.preemptions;
      }
    }

    if (!outcome.pruned && outcome.hasFail) {
      failuresFound += 1;
      const cand: ScheduleFailure = {
        kind: toFailureKind(outcome.kind),
        message: outcome.message,
        schedule: outcome.schedule,
        trace: outcome.trace,
        preemptions: outcome.preemptions,
      };
      if (bestFailure === undefined) {
        bestFailure = cand;
      } else if (isBetterFailure(cand, bestFailure!)) {
        bestFailure = cand;
      }
      if (stopOnFirstFailure) {
        const pruned = driver.inner.update((drv) => drv.prunedBranches);
        return {
          ok: false,
          schedulesExplored,
          prunedBranches: pruned,
          maxPreemptionsSeen,
          failuresFound,
          failure: bestFailure,
        };
      }
    }

    const hasMore = driver.inner.update((drv) => advanceStack(drv.stack));
    if (!hasMore) break;
  }

  const pruned = driver.inner.update((drv) => drv.prunedBranches);
  return {
    ok: bestFailure === undefined,
    schedulesExplored,
    prunedBranches: pruned,
    maxPreemptionsSeen,
    failuresFound,
    failure: bestFailure,
  };
}

// Deterministically replays a single schedule choice vector against `fn` and returns
// the resulting execution trace and failure (if any).
export async function replayInterleaving(
  fn: (model: Model) => Promise<void>,
  schedule: Ref<i64[]>,
  opts: ReplayOptions = {},
): Promise<ReplayResult> {
  const maxSteps = opts.maxSteps !== undefined ? opts.maxSteps : 1000;
  const sched = newSchedulerState();
  const driver = shared<DriverState>({
    config: {
      mode: "replay",
      maxPreemptions: -1,
      maxSteps,
      deduplicateStates: false,
      replaySchedule: cloneSchedule(schedule),
    },
    inner: new Lock<DriverInner>({
      stack: [],
      visited: new Map<string, i64>(),
      prunedBranches: 0,
    }),
  });
  const model = new Model(sched.clone(), driver.clone());
  const modelForAutoRun = model.clone();

  await fn(model);
  if (!sched.inner.update((st) => st.hasRun)) {
    await modelForAutoRun.run();
  } else {
    await abortAndJoinTasks(sched.clone());
  }

  const outcome = sched.inner.update((st) => {
    const hasFail = st.failureKind.length > 0;
    return {
      steps: st.stepsExecuted,
      preemptions: st.preemptionsUsed,
      hasFail,
      kind: st.failureKind.clone(),
      message: st.failureMessage.clone(),
      schedule: cloneSchedule(st.schedule),
      trace: cloneTrace(st.trace),
    };
  });

  if (outcome.hasFail) {
    const failure: ScheduleFailure = {
      kind: toFailureKind(outcome.kind),
      message: outcome.message,
      schedule: outcome.schedule,
      trace: cloneTrace(outcome.trace),
      preemptions: outcome.preemptions,
    };
    return {
      ok: false,
      steps: outcome.steps,
      preemptions: outcome.preemptions,
      trace: outcome.trace,
      failure,
    };
  }

  return {
    ok: true,
    steps: outcome.steps,
    preemptions: outcome.preemptions,
    trace: outcome.trace,
    failure: undefined,
  };
}
