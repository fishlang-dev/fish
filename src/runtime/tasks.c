// A queue holding fewer than least tasks is passed over without its lock.
static fsh_task *fsh_pop(fsh_queue *q, int64_t least) {
  if (__atomic_load_n(&q->count, __ATOMIC_RELAXED) < least) return NULL;
  fsh_queue_lock(q);
  fsh_task *t = NULL;
  if (q->count >= least) {
    t = q->ring[q->head];
    q->head = (q->head + 1) % q->capacity;
    __atomic_store_n(&q->count, q->count - 1, __ATOMIC_RELAXED);
  }
  fsh_queue_unlock(q);
  return t;
}

static void fsh_pool_task(fsh_task *t);

// Wakes a parked worker unless one is already looking for a task. The counts are sequentially
// consistent against a parking worker's, which counts itself idle before it reads fsh_queued:
// either this sees it idle, or it sees the task queued and doesn't wait.
static void fsh_notify(void) {
  if (__atomic_load_n(&fsh_searching, __ATOMIC_SEQ_CST) > 0 || __atomic_load_n(&fsh_idle, __ATOMIC_SEQ_CST) == 0) return;
  // Taking the lock waits out a worker between counting itself idle and waiting; the signal is
  // sent after, so the worker it wakes doesn't then wait for the lock.
  pthread_mutex_lock(&fsh_park);
  pthread_mutex_unlock(&fsh_park);
  pthread_cond_signal(&fsh_parked);
}

static fsh_task **fsh_sim_ready = NULL;
static int64_t fsh_sim_ready_count = 0, fsh_sim_ready_cap = 0;

static void fsh_sim_ready_push(fsh_task *t) {
  if (fsh_sim_ready_count == fsh_sim_ready_cap) {
    int64_t cap = fsh_sim_ready_cap ? fsh_sim_ready_cap * 2 : 64;
    fsh_sim_ready = fsh_xrealloc(fsh_sim_ready, (size_t)cap * sizeof(fsh_task *));
    fsh_sim_ready_cap = cap;
  }
  fsh_sim_ready[fsh_sim_ready_count++] = t;
}

// Per-worker event-loop delay instrumentation for node:perf_hooks' monitorEventLoopDelay.
// Unlike Node's single-threaded libuv loop, Fish runs N worker threads pulling tasks from
// per-worker queues and a shared queue. When at least one monitor is active, each worker
// measures per poll:
//   1. Queue wait: time between the task being scheduled and starting its poll.
//   2. Poll duration: time the worker spent executing the poll without yielding.
// Each worker aggregates the peak of max(queue_wait, poll_duration) over its sampling window
// (the minimum resolution across active monitors) and pushes that nanosecond delay into a
// shared ring buffer; it also flushes before parking so idle sleep is never counted as delay.
// Across workers, samples from all active workers share this ring buffer, so a monitor's
// histogram reflects the combined distribution of per-worker scheduler delays across the pool.
#define FSH_ELD_CAP 8192
typedef struct {
  int64_t seq;
  int64_t delay_ns;
} fsh_eld_sample;
static pthread_mutex_t fsh_eld_lock = PTHREAD_MUTEX_INITIALIZER;
static int32_t fsh_eld_active = 0;
static int64_t fsh_eld_min_res_ns = 10000000;
static int64_t fsh_eld_enabled_ns = 0;
static int64_t fsh_eld_seq = 0;
static fsh_eld_sample *fsh_eld_ring = NULL;

static void fsh_eld_record(int64_t delay_ns) {
  if (delay_ns < 0) delay_ns = 0;
  pthread_mutex_lock(&fsh_eld_lock);
  if (fsh_eld_active > 0) {
    if (!fsh_eld_ring) fsh_eld_ring = fsh_xcalloc(FSH_ELD_CAP, sizeof(fsh_eld_sample));
    int64_t seq = ++fsh_eld_seq;
    fsh_eld_ring[(uint64_t)(seq - 1) % FSH_ELD_CAP] = (fsh_eld_sample){ seq, delay_ns };
  }
  pthread_mutex_unlock(&fsh_eld_lock);
}

int64_t fsh_rt_eld_enable(int64_t resolution_ns) {
  if (resolution_ns < 1000000) resolution_ns = 1000000;
  pthread_mutex_lock(&fsh_eld_lock);
  if (!fsh_eld_ring) fsh_eld_ring = fsh_xcalloc(FSH_ELD_CAP, sizeof(fsh_eld_sample));
  int32_t prev = fsh_eld_active;
  if (prev == 0 || resolution_ns < fsh_eld_min_res_ns) {
    __atomic_store_n(&fsh_eld_min_res_ns, resolution_ns, __ATOMIC_RELAXED);
  }
  __atomic_store_n(&fsh_eld_enabled_ns, fsh_now(), __ATOMIC_RELAXED);
  __atomic_store_n(&fsh_eld_active, prev + 1, __ATOMIC_RELEASE);
  int64_t seq = fsh_eld_seq;
  pthread_mutex_unlock(&fsh_eld_lock);
  return seq;
}

void fsh_rt_eld_disable(void) {
  pthread_mutex_lock(&fsh_eld_lock);
  if (fsh_eld_active > 0) {
    __atomic_store_n(&fsh_eld_active, fsh_eld_active - 1, __ATOMIC_RELEASE);
  }
  pthread_mutex_unlock(&fsh_eld_lock);
}

int64_t fsh_rt_eld_seq(void) {
  pthread_mutex_lock(&fsh_eld_lock);
  int64_t seq = fsh_eld_seq;
  pthread_mutex_unlock(&fsh_eld_lock);
  return seq;
}

// Drains up to cap samples with seq > *cursor into out, updating *cursor to the last read seq.
int64_t fsh_rt_eld_drain(int64_t *cursor, int64_t *out, int64_t cap) {
  if (!cursor || !out || cap <= 0) return 0;
  pthread_mutex_lock(&fsh_eld_lock);
  int64_t latest = fsh_eld_seq;
  int64_t from = *cursor + 1;
  if (!fsh_eld_ring || latest < from) {
    pthread_mutex_unlock(&fsh_eld_lock);
    return 0;
  }
  if (latest - from + 1 > FSH_ELD_CAP) from = latest - FSH_ELD_CAP + 1;
  int64_t n = 0;
  while (from <= latest && n < cap) {
    fsh_eld_sample s = fsh_eld_ring[(uint64_t)(from - 1) % FSH_ELD_CAP];
    out[n++] = s.delay_ns;
    from++;
  }
  *cursor = from - 1;
  pthread_mutex_unlock(&fsh_eld_lock);
  return n;
}

int64_t fsh_rt_eld_now_ns(void) {
  return fsh_now();
}

// Queues a task: on the waking worker's own queue, or from any other thread on the shared
// one, then lets a parked worker know. A blocking task goes to the blocking pool instead.
static void fsh_schedule(fsh_task *t) {
  if (fsh_sim_active) {
    fsh_sim_ready_push(t);
    return;
  }
  if (t->blocking) return fsh_pool_task(t);
  if (__atomic_load_n(&fsh_eld_active, __ATOMIC_RELAXED) > 0)
    __atomic_store_n(&t->queued_ns, fsh_now(), __ATOMIC_RELAXED);
  // A kept task goes to its own worker, which every parked worker is woken to find, since the
  // park has one condition for all of them.
  // ponytail: a broadcast per wake of a kept task from another thread; give each worker its own
  // condition if many kept tasks are woken from off their workers.
  int64_t home = __atomic_load_n(&t->home, __ATOMIC_ACQUIRE);
  if (home >= 0) {
    if (!fsh_push_checked(&fsh_homes[home], t, 1) || fsh_worker == home) return;
    pthread_mutex_lock(&fsh_park);
    pthread_mutex_unlock(&fsh_park);
    pthread_cond_broadcast(&fsh_parked);
    return;
  }
  if (fsh_worker >= 0) fsh_push(&fsh_queues[fsh_worker], t);
  else if (!fsh_push_checked(&fsh_injected, t, 1)) return;
  __atomic_fetch_add(&fsh_queued, 1, __ATOMIC_SEQ_CST);
  fsh_notify();
}

// Queues a task that stopped at a loop's back-edge to let others run behind what waits on the
// shared queue: on its worker's own it would be the next run again, so Go likewise puts a
// preempted goroutine on its global queue. One kept on its worker goes back there, and the
// worker is told to run one of the others first.
static _Thread_local int32_t fsh_kept_stopped = 0;

static void fsh_schedule_behind(fsh_task *t) {
  int32_t kept = __atomic_load_n(&t->home, __ATOMIC_RELAXED) >= 0;
  if (kept) fsh_kept_stopped = 1;
  if (kept || fsh_sim_active || t->blocking || fsh_worker < 0) return fsh_schedule(t);
  if (__atomic_load_n(&fsh_eld_active, __ATOMIC_RELAXED) > 0)
    __atomic_store_n(&t->queued_ns, fsh_now(), __ATOMIC_RELAXED);
  if (!fsh_push_checked(&fsh_injected, t, 1)) return;
  __atomic_fetch_add(&fsh_queued, 1, __ATOMIC_SEQ_CST);
  fsh_notify();
}

// An async function's loops ask at each back-edge whether to stop there for other tasks. A poll
// that has run FSH_PREEMPT_SLICE since its first read of the clock is told to stop, as Go preempts
// a goroutine running 10 ms. The first read waits for FSH_PREEMPT_FIRST asks, so a poll of a few
// passes never reads it, unless the task's last poll was stopped too. The second comes one ask
// later, to time a pass, and the next are aimed FSH_PREEMPT_LOOK apart at the speed of the passes
// since the last read, up to FSH_PREEMPT_TICKS asks apart. So a loop with a slow body may run some
// FSH_PREEMPT_FIRST passes before it is first stopped, and one that turns slow is noticed only at
// the next read.
#define FSH_PREEMPT_FIRST 4
#define FSH_PREEMPT_GROWTH 8
#define FSH_PREEMPT_TICKS 1024
#define FSH_PREEMPT_SLICE 10000000
#define FSH_PREEMPT_LOOK 1000000
static _Thread_local int32_t fsh_preempt_ticks = FSH_PREEMPT_FIRST;
static _Thread_local int32_t fsh_preempt_batch = 1;
static _Thread_local int64_t fsh_preempt_read = 0;
static _Thread_local int64_t fsh_preempt_began = 0;
static _Thread_local int32_t fsh_preempted = 0;

static int64_t fsh_now(void);

// Whether a task stopped here might never be polled again, so what it runs before it first waits
// would be lost: in an exit listener or a panic hook, or in a disposer run off the workers once they
// are stopping. A worker's own poll still stops then, as the program's end waits for it.
static int fsh_polled_last(void) {
  return fsh_in_exit_hooks || fsh_in_panic_hook || (fsh_worker < 0 && __atomic_load_n(&fsh_stopping, __ATOMIC_ACQUIRE));
}

// Whether the task being polled should stop at this back-edge; one told to stop is woken by the
// caller and queued behind the others. A blocking-pool poll may run as long as it likes, and code
// polled outside any task has none to queue.
int32_t fsh_rt_preempt(void) {
  if (--fsh_preempt_ticks > 0) return 0;
  if (!fsh_current || fsh_current->blocking || fsh_polled_last()) {
    fsh_preempt_ticks = FSH_PREEMPT_TICKS;
    return 0;
  }
  int64_t now = fsh_now(), since = now - fsh_preempt_read;
  fsh_preempt_read = now;
  if (fsh_preempt_began == 0) {
    fsh_preempt_began = now;
    fsh_preempt_ticks = fsh_preempt_batch = 1;
    return 0;
  }
  int64_t next = fsh_preempt_batch * (int64_t)FSH_PREEMPT_GROWTH;
  if (next > FSH_PREEMPT_TICKS) next = FSH_PREEMPT_TICKS;
  if (since * next > fsh_preempt_batch * (int64_t)FSH_PREEMPT_LOOK) next = fsh_preempt_batch * (int64_t)FSH_PREEMPT_LOOK / since;
  fsh_preempt_ticks = fsh_preempt_batch = next > 1 ? (int32_t)next : 1;
  if (now - fsh_preempt_began < FSH_PREEMPT_SLICE) return 0;
  fsh_preempted = 1;
  return 1;
}

void fsh_rt_signal_abort(struct fsh_signal *s);
void fsh_rt_signal_release(struct fsh_signal *s);

static void fsh_budget_release(fsh_budget *b) {
  if (!b || __atomic_sub_fetch(&b->refs, 1, __ATOMIC_ACQ_REL) > 0) return;
  fsh_rt_signal_release(b->signal);
  fsh_rt_free(b);
}

static void fsh_budget_spawned(fsh_budget *b) {
  __atomic_add_fetch(&b->refs, 1, __ATOMIC_RELAXED);
  if (__atomic_add_fetch(&b->tasks, 1, __ATOMIC_RELAXED) > b->max_tasks && b->max_tasks > 0) fsh_budget_over(b, 2);
}

// A poll of a task holding the budget ended, having taken ns: charged as CPU, since a poll doesn't
// block, and the place a limit gone over is acted on, the signal aborted once.
static void fsh_budget_polled(fsh_budget *b, int64_t ns) {
  if (__atomic_add_fetch(&b->cpu_ns, ns, __ATOMIC_RELAXED) > b->max_cpu_ns && b->max_cpu_ns > 0) fsh_budget_over(b, 3);
  int32_t none = 0;
  if (__atomic_load_n(&b->over, __ATOMIC_ACQUIRE) && __atomic_compare_exchange_n(&b->aborted, &none, 1, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) fsh_rt_signal_abort(b->signal);
}

// AsyncLocalStorage's contexts. Each run makes one whose parent is the context it ran in, and a
// task holds the one it runs in, which a task it spawns inherits. std keeps each storage's values by
// context id and drops those of contexts nothing holds any more, which `fsh_rt_context_live` says.
// An id is its slot's index plus one in the low half and the slot's generation in the high, so an
// id of a context since freed never names the one reusing its slot.
typedef struct { int64_t refs; int64_t parent; uint32_t generation; } fsh_context_slot;
static pthread_mutex_t fsh_contexts_lock = PTHREAD_MUTEX_INITIALIZER;
static fsh_context_slot *fsh_contexts = NULL;
static int64_t fsh_context_count = 0, fsh_context_capacity = 0, fsh_context_free = -1;

static fsh_context_slot *fsh_context_of(int64_t id) {
  int64_t slot = (id & 0xffffffff) - 1;
  if (id == 0 || slot >= fsh_context_count) return NULL;
  fsh_context_slot *c = &fsh_contexts[slot];
  return c->refs > 0 && c->generation == (uint32_t)((uint64_t)id >> 32) ? c : NULL;
}

static void fsh_context_retain(int64_t id) {
  if (id == 0) return;
  pthread_mutex_lock(&fsh_contexts_lock);
  fsh_context_slot *c = fsh_context_of(id);
  if (c) c->refs++;
  pthread_mutex_unlock(&fsh_contexts_lock);
}

// A context whose count reaches zero frees its slot and lets go of its parent.
static void fsh_context_release(int64_t id) {
  if (id == 0) return;
  pthread_mutex_lock(&fsh_contexts_lock);
  fsh_context_slot *c;
  while ((c = fsh_context_of(id)) && --c->refs == 0) {
    int64_t slot = (id & 0xffffffff) - 1;
    id = c->parent;
    c->generation++;
    c->parent = fsh_context_free;
    fsh_context_free = slot;
  }
  pthread_mutex_unlock(&fsh_contexts_lock);
}

struct fsh_group;
static void fsh_group_done(struct fsh_group *g, fsh_task *t, int32_t result);
void fsh_rt_group_release(struct fsh_group *g);

void fsh_task_release(fsh_task *t) {
#ifdef __clang_analyzer__
  // The analyzer can't count through the atomic below, so a caller's FSH_ASSUME of another
  // reference has to stop it here.
  if (t->refs > 1) return;
#endif
  if (__atomic_sub_fetch(&t->refs, 1, __ATOMIC_ACQ_REL) > 0) return;
  if (t->outcome == 1 || t->outcome == 2) t->drop_output(fsh_output(t));
  fsh_rt_str_release(t->panic);
  fsh_rt_group_release(t->group);
  fsh_budget_release(t->budget);
  fsh_context_release(t->context);
  fsh_rt_free(t);
}

// A waker: runs the task again soon. Waking one being polled has it polled again after.
void fsh_rt_wake(fsh_task *t) {
  for (;;) {
    int32_t state = __atomic_load_n(&t->state, __ATOMIC_ACQUIRE);
    if (state == FSH_IDLE) {
      if (__atomic_compare_exchange_n(&t->state, &state, FSH_QUEUED, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) {
        fsh_tl_wake(t);
        return fsh_schedule(t);
      }
    } else if (state == FSH_RUNNING) {
      if (__atomic_compare_exchange_n(&t->state, &state, FSH_NOTIFIED, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) return fsh_tl_wake(t);
    } else return;
  }
}

static fsh_alive_shard *fsh_shard_of(fsh_task *t) {
  return &fsh_alive[(uint64_t)t->id % FSH_ALIVE_SHARDS];
}

// Takes a task off its list, under that list's lock.
static void fsh_unlink(fsh_task *t) {
  if (t->prev) t->prev->next = t->next;
  else fsh_shard_of(t)->head = t->next;
  if (t->next) t->next->prev = t->prev;
  t->prev = t->next = NULL;
  __atomic_fetch_sub(&fsh_tasks_live, 1, __ATOMIC_RELAXED);
}

static void fsh_soon_flush(void);

// Polls a task once. Pending, it waits for a wake, or goes round again if one came while it
// ran. Finished, its output is kept and whoever awaits it is woken. A panic in main, or in the
// timer task, ends the program; in a spawned task, it ends only that task, its frame dropped
// where it stopped and its reason kept for whoever awaits it, as tokio's tasks do.
// Drops a task's frame while catching any secondary panic from a disposer so it doesn't
// unwind out of the worker loop and terminate the whole process.
__attribute__((noinline)) static void fsh_drop_guarded(void (*drop)(void *), void *memory) {
#ifndef __wasi__
  jmp_buf saved;
  jmp_buf *volatile prev_catch = fsh_drop_catch;
  char *volatile prev_frame = fsh_drop_frame;
  volatile int32_t unwinding = fsh_unwinding;
  fsh_frame *volatile frames = fsh_rt_frames;
  fsh_alloc_budget *volatile alloc_budgets = fsh_alloc_budget_now;
  volatile int32_t in_ab_panic = fsh_in_alloc_budget_panic;
  fsh_drop_catch = &saved;
  fsh_drop_frame = __builtin_frame_address(0);
  fsh_alloc_budget_now = NULL;
  fsh_in_alloc_budget_panic = 0;
  if (setjmp(saved) == 0) {
    drop(memory);
  }
  fsh_drop_catch = prev_catch;
  fsh_drop_frame = prev_frame;
  fsh_unwinding = unwinding;
  fsh_rt_frames = frames;
  fsh_alloc_budget_now = alloc_budgets;
  fsh_in_alloc_budget_panic = in_ab_panic;
#else
  drop(memory);
#endif
}

static void fsh_run(fsh_task *t) {
  __atomic_store_n(&t->state, FSH_RUNNING, __ATOMIC_RELEASE);
  __atomic_fetch_add(&t->polls, 1, __ATOMIC_RELAXED);
  uint32_t seq = __atomic_load_n(&t->wait_seq, __ATOMIC_RELAXED);
  __atomic_store_n(&t->wait_seq, seq + 1, __ATOMIC_RELAXED);
  __atomic_thread_fence(__ATOMIC_RELEASE);
  __atomic_store_n(&t->await_site, NULL, __ATOMIC_RELAXED);
  __atomic_store_n(&t->await_target, 0, __ATOMIC_RELAXED);
  __atomic_store_n(&t->awaiting, NULL, __ATOMIC_RELAXED);
  __atomic_store_n(&t->wait_seq, seq + 2, __ATOMIC_RELEASE);
  // A task's stack starts at its own root, whoever polls it, and a panic it unwound with leaves
  // its frames behind for this reset to drop.
  fsh_frame *frames = fsh_rt_frames;
  fsh_alloc_budget *alloc_budgets = fsh_alloc_budget_now;
  int32_t in_ab_panic = fsh_in_alloc_budget_panic;
  const char *spawned = fsh_spawned_at;
  fsh_task *current = fsh_current;
  fsh_rt_frames = NULL;
  fsh_alloc_budget_now = NULL;
  fsh_in_alloc_budget_panic = 0;
  fsh_spawned_at = t->spawned;
  fsh_current = t;
  fsh_budget *budget = fsh_budget_now;
  fsh_budget_now = t->budget;
  // A blocking-pool poll may wait on I/O, so only a worker's polls are timed.
  int32_t timed = t->budget && !t->blocking;
  int64_t began = timed ? fsh_now() : 0;
  // A poll started inside another's, as `spawn_now` makes, has a slice of its own.
  int32_t ticks = fsh_preempt_ticks, batch = fsh_preempt_batch, preempted = fsh_preempted;
  int64_t slice = fsh_preempt_began, read = fsh_preempt_read;
  fsh_preempt_ticks = t->stopped ? 1 : FSH_PREEMPT_FIRST;
  fsh_preempt_batch = 1;
  fsh_preempt_began = t->stopped ? fsh_now() : 0;
  fsh_preempt_read = fsh_preempt_began;
  fsh_preempted = 0;
  int64_t traced = fsh_tl_now();
  // A drop an unwind runs may poll a task, which isn't unwinding itself; a panic ends with its poll.
  int32_t unwinding = fsh_unwinding;
  fsh_unwinding = 0;
  int32_t result = t->poll(t, t->memory, __atomic_load_n(&t->aborted, __ATOMIC_ACQUIRE));
  fsh_unwinding = unwinding;
  int32_t stopped = t->stopped = fsh_preempted;
  fsh_preempt_ticks = ticks;
  fsh_preempt_batch = batch;
  fsh_preempt_began = slice;
  fsh_preempt_read = read;
  fsh_preempted = preempted;
  fsh_budget_now = budget;
  fsh_rt_frames = frames;
  fsh_alloc_budget_now = alloc_budgets;
  fsh_in_alloc_budget_panic = in_ab_panic;
  fsh_spawned_at = spawned;
  fsh_current = current;
  // A poll run in place inside another leaves what it queued for the outer one to hand over.
  if (!current) fsh_soon_flush();
  fsh_tl_poll(t, traced, result, stopped);
  if (t->budget) fsh_budget_polled(t->budget, timed ? fsh_now() - began : 0);
  // The timer task registers itself in its own poll, so this sees it set by now.
  int32_t announced = t == fsh_main_task || t == __atomic_load_n(&fsh_timeouts_task, __ATOMIC_ACQUIRE);
  int32_t started = t->started;
  if (result == 3 && announced) {
    pthread_mutex_lock(&fsh_alive_lock);
    fsh_panic_began = 1;
    fsh_panicked = 1;
    pthread_cond_broadcast(&fsh_finished);
    pthread_mutex_unlock(&fsh_alive_lock);
    return;
  }
  if (result == 3) {
    t->panic = fsh_rt_str_from_cstring(fsh_reason);
    fsh_rt_alloc_budget_drop(t->memory);
    fsh_drop_guarded(t->drop, t->memory);
  }
  if (result == 4) {
    fsh_rt_alloc_budget_drop(t->memory);
    fsh_drop_guarded(t->drop, t->memory);
  }
  if (result == 0) {
    int32_t running = FSH_RUNNING;
    if (__atomic_compare_exchange_n(&t->state, &running, FSH_IDLE, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) return;
    __atomic_store_n(&t->state, FSH_QUEUED, __ATOMIC_RELEASE);
    return stopped ? fsh_schedule_behind(t) : fsh_schedule(t);
  }
  fsh_alive_shard *shard = fsh_shard_of(t);
  pthread_mutex_lock(&shard->lock);
  t->outcome = result;
  __atomic_store_n(&t->state, FSH_DONE, __ATOMIC_RELEASE);
  fsh_unlink(t);
  fsh_task *joiner = t->joiner;
  t->joiner = NULL;
  pthread_mutex_unlock(&shard->lock);
  // Announced after it is done, so a wait that saw it not done is already waiting.
  if (started) __atomic_sub_fetch(&fsh_started_tasks, 1, __ATOMIC_SEQ_CST);
  if (announced || started) {
    pthread_mutex_lock(&fsh_alive_lock);
    pthread_cond_broadcast(&fsh_finished);
    pthread_mutex_unlock(&fsh_alive_lock);
  }
  // Before the joiner wakes, so a main that ends once it is woken sees this one done.
  int32_t blocking = t->blocking;
  if (blocking) {
    __atomic_add_fetch(&fsh_blocking_ending, 1, __ATOMIC_RELEASE);
    __atomic_sub_fetch(&fsh_blocking_live, 1, __ATOMIC_RELEASE);
  }
  if (t->group) fsh_group_done(t->group, t, result);
  if (joiner) {
    fsh_rt_wake(joiner);
    fsh_task_release(joiner);
  }
  fsh_task_release(t);
  if (blocking) __atomic_sub_fetch(&fsh_blocking_ending, 1, __ATOMIC_RELEASE);
}

// Keeps the task being polled on this worker from now on, as Rust's LocalSet keeps a future
// that isn't Send: the shim calls it before a Rust call gives a value of a '@rust.local' type.
// Code outside any task, a blocking-pool task (polled once) and a simulated run need nothing;
// a task polled off the workers can't be kept, which gives 0.
int32_t fsh_rt_task_pin(void) {
  fsh_task *t = fsh_current;
  if (!t || t->blocking || fsh_sim_active || __atomic_load_n(&t->home, __ATOMIC_RELAXED) >= 0) return 1;
  if (fsh_worker < 0) return 0;
  __atomic_store_n(&t->home, fsh_worker, __ATOMIC_RELEASE);
  return 1;
}

// The next task for a worker: one kept on it, else its own queue's first, else the shared
// queue's, else one taken from another worker's queue holding at least least tasks. Tasks that
// keep waking each other never empty a worker's own queues, so once every FSH_FAIR_PICKS picks,
// which pick counts, as often as in Go, the shared queue comes first, where timers and sockets wake
// tasks, and halfway between its own queue does, both of them before the tasks kept on it.
#define FSH_FAIR_PICKS 61
#define FSH_FAIR_NS 1000000
static fsh_task *fsh_next_task(int64_t me, int64_t least, int32_t pick) {
  fsh_task *t = NULL;
  if (pick == 0) t = fsh_pop(&fsh_injected, 1);
  if (!t && (pick == 0 || pick == FSH_FAIR_PICKS / 2)) t = fsh_pop(&fsh_queues[me], 1);
  if (!t && pick == FSH_FAIR_PICKS / 2) t = fsh_pop(&fsh_injected, 1);
  if (!t) {
    fsh_task *kept = fsh_pop(&fsh_homes[me], 1);
    if (kept) return kept;
    t = fsh_pop(&fsh_queues[me], 1);
  }
  if (!t) t = fsh_pop(&fsh_injected, 1);
  for (int64_t i = 1; !t && i < fsh_workers; i++) t = fsh_pop(&fsh_queues[(me + i) % fsh_workers], least);
  if (t) __atomic_fetch_sub(&fsh_queued, 1, __ATOMIC_SEQ_CST);
  return t;
}

static void fsh_relax(void) {
#if defined(__x86_64__)
  __builtin_ia32_pause();
#elif defined(__aarch64__)
  __asm__ volatile("yield");
#endif
}

// A worker that ran out of tasks looks for one a while before it parks, since on a busy
// runtime another is likely queued within microseconds and parking and waking cost system
// calls. A worker's only task is left to it at first: it is likely queued by the task that
// worker is polling, which will soon end its poll and run it there, warm in its cache, as Go
// leaves a running worker's next goroutine.
static fsh_task *fsh_search(int64_t me) {
  int64_t start = fsh_now();
  for (int64_t spins = 0;; spins++) {
    int64_t waited = spins % 64 == 63 ? fsh_now() - start : 0;
    if (waited > 50000 || __atomic_load_n(&fsh_stopping, __ATOMIC_ACQUIRE)) return NULL;
    fsh_task *t = fsh_next_task(me, waited > 10000 ? 1 : 2, 1);
    if (t) return t;
    for (int i = 0; i < 8; i++) fsh_relax();
  }
}

static void *fsh_work(void *arg) {
  fsh_stack_guard("worker");
  fsh_worker = (int64_t)arg;
  int32_t searching = 0, pick = 0;
  int64_t last_shared = fsh_now();
  int64_t eld_win_start = 0, eld_win_max = 0;
  int32_t eld_win_has = 0;
#ifdef FSH_PROFILE
  int prof_slot = fsh_prof_register();
#endif
  // A stopping runtime runs nothing more, however much is queued.
  while (!__atomic_load_n(&fsh_stopping, __ATOMIC_ACQUIRE)) {
    // After a kept task's slice the next pick is one of the two that pass kept tasks over, in turn.
    if (fsh_kept_stopped) {
      fsh_kept_stopped = 0;
      pick = pick > FSH_FAIR_PICKS / 2 ? 0 : FSH_FAIR_PICKS / 2;
    }
    // Check the shared queue by elapsed time too, so busy tasks taking ~1 ms per poll do not
    // starve timers and sockets waiting on fsh_injected for 61 picks.
    if (pick != 0 && __atomic_load_n(&fsh_injected.count, __ATOMIC_RELAXED) > 0) {
      int64_t now = fsh_now();
      if (now - last_shared >= FSH_FAIR_NS) pick = 0;
    }
    int32_t shared_pick = (pick == 0);
    fsh_task *t = fsh_next_task(fsh_worker, 2, pick);
    if (++pick == FSH_FAIR_PICKS) pick = 0;
    // At most two workers look at once; the rest park.
    if (!t && (searching || __atomic_load_n(&fsh_searching, __ATOMIC_SEQ_CST) < 2)) {
      if (!searching) __atomic_fetch_add(&fsh_searching, 1, __ATOMIC_SEQ_CST);
      searching = 1;
      t = fsh_search(fsh_worker);
    }
    if (searching) {
      searching = 0;
      // The last looker to find a task hands the looking on, for whatever else is queued.
      if (__atomic_sub_fetch(&fsh_searching, 1, __ATOMIC_SEQ_CST) == 0 && t && __atomic_load_n(&fsh_queued, __ATOMIC_SEQ_CST) > 0) fsh_notify();
    }
    if (t) {
      int32_t eld = __atomic_load_n(&fsh_eld_active, __ATOMIC_ACQUIRE) > 0;
      int64_t eld_start = 0, eld_q = 0;
      if (eld) {
        eld_start = fsh_now();
        int64_t q = __atomic_exchange_n(&t->queued_ns, 0, __ATOMIC_RELAXED);
        if (q > 0 && eld_start > q) eld_q = eld_start - q;
      }
      __atomic_fetch_add(&fsh_workers_busy, 1, __ATOMIC_RELAXED);
      fsh_run(t);
      __atomic_fetch_sub(&fsh_workers_busy, 1, __ATOMIC_RELAXED);
      if (__atomic_load_n(&fsh_eld_active, __ATOMIC_ACQUIRE) > 0) {
        int64_t eld_end = fsh_now();
        int64_t ref_start = eld_start > 0 ? eld_start : __atomic_load_n(&fsh_eld_enabled_ns, __ATOMIC_RELAXED);
        int64_t poll_ns = ref_start > 0 && eld_end > ref_start ? eld_end - ref_start : 0;
        int64_t delay_ns = poll_ns > eld_q ? poll_ns : eld_q;
        if (!eld_win_has) {
          eld_win_start = ref_start > 0 ? ref_start : eld_end;
          eld_win_max = delay_ns;
          eld_win_has = 1;
        } else if (delay_ns > eld_win_max) {
          eld_win_max = delay_ns;
        }
        int64_t res = __atomic_load_n(&fsh_eld_min_res_ns, __ATOMIC_RELAXED);
        if (eld_end - eld_win_start >= res) {
          fsh_eld_record(eld_win_max);
          eld_win_start = eld_end;
          eld_win_max = 0;
          eld_win_has = 0;
        }
      } else if (eld_win_has) {
        eld_win_start = 0;
        eld_win_max = 0;
        eld_win_has = 0;
      }
      if (shared_pick) last_shared = fsh_now();
      continue;
    }
    if (eld_win_has) {
      if (__atomic_load_n(&fsh_eld_active, __ATOMIC_RELAXED) > 0)
        fsh_eld_record(eld_win_max);
      eld_win_start = 0;
      eld_win_max = 0;
      eld_win_has = 0;
    }
    pthread_mutex_lock(&fsh_park);
    __atomic_fetch_add(&fsh_idle, 1, __ATOMIC_SEQ_CST);
    while (__atomic_load_n(&fsh_queued, __ATOMIC_SEQ_CST) <= 0 && __atomic_load_n(&fsh_homes[fsh_worker].count, __ATOMIC_SEQ_CST) == 0 && !__atomic_load_n(&fsh_stopping, __ATOMIC_ACQUIRE)) pthread_cond_wait(&fsh_parked, &fsh_park);
    __atomic_fetch_sub(&fsh_idle, 1, __ATOMIC_SEQ_CST);
    pthread_mutex_unlock(&fsh_park);
    last_shared = fsh_now();
    // Woken, it looks for the task it was woken for.
    searching = 1;
    __atomic_fetch_add(&fsh_searching, 1, __ATOMIC_SEQ_CST);
  }
  // Under process.exit() nothing joins the workers, so none ends before the process does.
  fsh_exit_elsewhere();
  if (searching) __atomic_fetch_sub(&fsh_searching, 1, __ATOMIC_SEQ_CST);
#ifdef FSH_PROFILE
  fsh_prof_unregister(prof_slot);
#endif
  fsh_thread_leave();
  pthread_mutex_lock(&fsh_park);
  fsh_stopped++;
  pthread_cond_broadcast(&fsh_left);
  pthread_mutex_unlock(&fsh_park);
  return NULL;
}

// A new task for a future's frame, which it takes over: alive, and with one more reference for
// whoever made it. Not yet queued.
static fsh_task *fsh_task_new(fsh_poll_fn poll, fsh_drop_fn drop, fsh_drop_fn drop_output, void *frame, int64_t frame_size, int64_t output_size, const char *name, const char *site, int32_t blocking) {
  fsh_task *t = fsh_rt_alloc(sizeof(fsh_task) + frame_size + output_size);
  memcpy(t->memory, frame, frame_size);
  t->frame_size = frame_size;
  t->output_size = output_size;
  t->poll = poll;
  t->drop = drop;
  t->drop_output = drop_output;
  t->outcome = 0;
  t->blocking = blocking;
  t->started = 0;
  t->home = -1;
  t->queued_ns = 0;
  t->aborted = 0;
  t->refs = 2;
  t->joiner = NULL;
  t->panic = NULL;
  t->group = NULL;
  t->fail = NULL;
  t->state = FSH_QUEUED;
  t->spawned = fsh_rt_frames ? fsh_rt_frames->site : fsh_spawned_at;
  t->id = __atomic_add_fetch(&fsh_next_task_id, 1, __ATOMIC_RELAXED);
  t->name = name ? name : "";
  t->spawn_site = site ? site : t->spawned;
  t->created_ns = fsh_now();
  t->polls = 0;
  t->wait_seq = 0;
  t->stopped = 0;
  t->awaiting = NULL;
  t->await_site = NULL;
  t->await_target = 0;
  if (fsh_timeouts_starting) memset(t->trace, 0, sizeof t->trace);
  else memcpy(t->trace, fsh_current ? fsh_current->trace : fsh_trace_root, sizeof t->trace);
  t->log = fsh_timeouts_starting ? 0 : fsh_current ? fsh_current->log : fsh_log_root;
  t->context = fsh_timeouts_starting ? 0 : fsh_current ? fsh_current->context : fsh_context_root;
  fsh_context_retain(t->context);
  if (fsh_timeouts_starting) memset(t->sim_node_ip, 0, sizeof t->sim_node_ip);
  else memcpy(t->sim_node_ip, fsh_current ? fsh_current->sim_node_ip : fsh_sim_root_ip, sizeof t->sim_node_ip);
  t->budget = fsh_timeouts_starting ? NULL : fsh_budget_now;
  if (t->budget) fsh_budget_spawned(t->budget);
  if (!fsh_timeouts_starting && fsh_stats_on()) __atomic_add_fetch(&fsh_tasks_spawned, 1, __ATOMIC_RELAXED);
  fsh_timeouts_starting = 0;
  fsh_tl_spawn(t);
  fsh_alive_shard *shard = fsh_shard_of(t);
  pthread_mutex_lock(&shard->lock);
  t->prev = NULL;
  t->next = shard->head;
  if (shard->head) shard->head->prev = t;
  shard->head = t;
  __atomic_fetch_add(&fsh_tasks_live, 1, __ATOMIC_RELAXED);
  pthread_mutex_unlock(&shard->lock);
  return t;
}

static void fsh_rt_start_background(void);
static void fsh_timers_end(void);

int64_t fsh_rt_started(void) {
  return __atomic_load_n(&fsh_started_tasks, __ATOMIC_SEQ_CST);
}

int64_t fsh_rt_metrics_live_tasks(void) {
  int64_t n = __atomic_load_n(&fsh_tasks_live, __ATOMIC_RELAXED);
  return n > 0 ? n : 0;
}

int64_t fsh_rt_metrics_busy_workers(void) {
  int64_t n = __atomic_load_n(&fsh_workers_busy, __ATOMIC_RELAXED);
  return n > 0 ? n : 0;
}

int64_t fsh_rt_metrics_total_workers(void) {
  return __atomic_load_n(&fsh_workers, __ATOMIC_RELAXED);
}

// The same, queued. In a library nothing started the runtime, so its first spawn does.
fsh_task *fsh_rt_spawn(fsh_poll_fn poll, fsh_drop_fn drop, fsh_drop_fn drop_output, void *frame, int64_t frame_size, int64_t output_size, const char *name, const char *site) {
  if (!fsh_queues && !fsh_sim_active) fsh_rt_start_background();
  fsh_task *t = fsh_task_new(poll, drop, drop_output, frame, frame_size, output_size, name, site, 0);
  fsh_schedule(t);
  return t;
}

// The same, every poll run on the blocking pool, so it may block or compute for long without
// holding up a worker.
fsh_task *fsh_rt_spawn_blocking(fsh_poll_fn poll, fsh_drop_fn drop, fsh_drop_fn drop_output, void *frame, int64_t frame_size, int64_t output_size, const char *name, const char *site) {
  fsh_task *t = fsh_task_new(poll, drop, drop_output, frame, frame_size, output_size, name, site, 1);
  __atomic_add_fetch(&fsh_blocking_live, 1, __ATOMIC_RELAXED);
  fsh_schedule(t);
  return t;
}

// The same, its first poll run here and now, as a JS callback's first part runs where it is
// called; the task is queued only if that poll waits. Nothing awaits it, so the program stays
// until it is done. Once the runtime has stopped, as when an 'exit' listener runs, only that
// first part runs, as in Node.
fsh_task *fsh_rt_spawn_now(fsh_poll_fn poll, fsh_drop_fn drop, fsh_drop_fn drop_output, void *frame, int64_t frame_size, int64_t output_size, const char *name, const char *site) {
  if (!fsh_queues && !fsh_sim_active) fsh_rt_start_background();
  fsh_task *t = fsh_task_new(poll, drop, drop_output, frame, frame_size, output_size, name, site, 0);
  t->started = 1;
  __atomic_add_fetch(&fsh_started_tasks, 1, __ATOMIC_SEQ_CST);
  fsh_run(t);
  if (fsh_ended && __atomic_load_n(&t->state, __ATOMIC_ACQUIRE) != FSH_DONE) {
    fsh_timers_end();
    // Not done, so both references are still held.
    FSH_ANALYZER_MEANT fsh_unlink(t);
    __atomic_store_n(&t->state, FSH_DONE, __ATOMIC_RELEASE);
    fsh_rt_alloc_budget_drop(t->memory);
    t->drop(t->memory);
    fsh_task_release(t);
  }
  // The run dropped one of the two references the task was made with; the other is the caller's.
  FSH_ANALYZER_MEANT return t;
}

// The current trace context, read and replaced whole. It is the polled task's, so only the
// thread polling that task touches it.
void fsh_rt_trace_get(int64_t *out) {
  memcpy(out, fsh_current ? fsh_current->trace : fsh_trace_root, sizeof fsh_trace_root);
}

void fsh_rt_trace_set(const int64_t *words) {
  memcpy(fsh_current ? fsh_current->trace : fsh_trace_root, words, sizeof fsh_trace_root);
}

int64_t fsh_rt_log_get(void) {
  return fsh_current ? fsh_current->log : fsh_log_root;
}

void fsh_rt_log_set(int64_t request) {
  if (fsh_current) fsh_current->log = request;
  else fsh_log_root = request;
}

int64_t fsh_rt_context_get(void) {
  return fsh_current ? fsh_current->context : fsh_context_root;
}

// Makes a context under the current one and runs in it, giving its id. The current one's count
// stays, held for the `fsh_rt_context_leave` that returns to it.
int64_t fsh_rt_context_enter(void) {
  int64_t *now = fsh_current ? &fsh_current->context : &fsh_context_root;
  pthread_mutex_lock(&fsh_contexts_lock);
  int64_t slot = fsh_context_free;
  if (slot >= 0) fsh_context_free = fsh_contexts[slot].parent;
  else {
    if (fsh_context_count == fsh_context_capacity) {
      fsh_context_capacity = fsh_context_capacity ? fsh_context_capacity * 2 : 64;
      fsh_contexts = fsh_xrealloc(fsh_contexts, (size_t)fsh_context_capacity * sizeof(fsh_context_slot));
    }
    slot = fsh_context_count++;
    fsh_contexts[slot].generation = 0;
  }
  fsh_context_slot *c = &fsh_contexts[slot];
  c->refs = 1;
  c->parent = *now;
  fsh_context_slot *parent = fsh_context_of(*now);
  if (parent) parent->refs++;
  int64_t id = ((int64_t)c->generation << 32) | (slot + 1);
  pthread_mutex_unlock(&fsh_contexts_lock);
  *now = id;
  return id;
}

// Returns to the context `saved` that the matching enter left, letting go of the one entered.
void fsh_rt_context_leave(int64_t saved) {
  int64_t *now = fsh_current ? &fsh_current->context : &fsh_context_root;
  int64_t left = *now;
  *now = saved;
  fsh_context_release(left);
}

// The context a live one was made under, 0 for none or for an id no longer live.
int64_t fsh_rt_context_parent(int64_t id) {
  pthread_mutex_lock(&fsh_contexts_lock);
  fsh_context_slot *c = fsh_context_of(id);
  int64_t parent = c ? c->parent : 0;
  pthread_mutex_unlock(&fsh_contexts_lock);
  return parent;
}

int32_t fsh_rt_context_live(int64_t id) {
  pthread_mutex_lock(&fsh_contexts_lock);
  int32_t live = fsh_context_of(id) != NULL;
  pthread_mutex_unlock(&fsh_contexts_lock);
  return live;
}

// The environment and the random source under names only std's tracing declares: a std module
// declares the C functions it calls, and one name declared by both would be declared twice.
const char *fsh_rt_trace_env(const char *name) {
  return fsh_rt_getenv(name);
}

void fsh_rt_trace_ids(int64_t *out, int64_t count) {
  fsh_rt_random_fill((uint8_t *)out, count * 8);
}

// Awaits a spawned task: when it is done, its poll result is copied to out, which then owns
// it, and its outcome given; until then the awaiting task is woken when it finishes. A task that
// panicked gives 3 and its reason through why, for 'join()'; awaited plainly, with why null, its
// awaiter panics in turn at at, as Rust's 'join().unwrap()' does.
int32_t fsh_rt_join(fsh_task *t, fsh_task *waiter, void *out, const char *at, fsh_str **why) {
  fsh_alive_shard *shard = fsh_shard_of(t);
  pthread_mutex_lock(&shard->lock);
  if (__atomic_load_n(&t->state, __ATOMIC_ACQUIRE) == FSH_DONE) {
    pthread_mutex_unlock(&shard->lock);
    int32_t outcome = t->outcome;
    if (outcome == 3 && why) {
      fsh_rt_str_retain(t->panic);
      *why = t->panic;
      return 3;
    }
    // An aborted task fails its join() as a TaskPanic would, and a plain await panics.
    if (outcome == 4 && why) {
      *why = fsh_rt_str_from_cstring("the task was aborted");
      return 3;
    }
    if (outcome == 4) {
      const char reason[] = "a task this awaited was aborted";
      fsh_panic_at(at);
      fsh_panic_write(reason, strlen(reason));
      fsh_panic_reason(reason, sizeof reason - 1);
      fsh_rt_panic("\nawait 'handle.join()' to catch it as a TaskPanic instead\n");
    }
    if (outcome == 3) {
      char reason[1100];
      fsh_str *panic = t->panic;
      FSH_OPEN(panic);
      int n = snprintf(reason, sizeof reason, "a task this awaited panicked: %.*s", (int)panic->length, panic->bytes);
      fsh_panic_at(at);
      fsh_panic_write(reason, strlen(reason));
      fsh_panic_reason(reason, n < (int)sizeof reason ? (size_t)n : sizeof reason - 1);
      fsh_rt_panic("\nawait 'handle.join()' to catch it as a TaskPanic instead\n");
    }
    memcpy(out, fsh_output(t), t->output_size);
    t->outcome = 0;
    return outcome;
  }
  fsh_task *prev = NULL;
  if (t->joiner != waiter) {
    prev = t->joiner;
    __atomic_fetch_add(&waiter->refs, 1, __ATOMIC_RELAXED);
    t->joiner = waiter;
  }
  int64_t target_id = t->id;
  pthread_mutex_unlock(&shard->lock);
  if (prev) fsh_task_release(prev);
  fsh_task_wait(waiter, "join", target_id);
  return 0;
}

// An index from a pair of words to a pointer, open addressed with linear probing. A first word
// of 0 marks a free slot, and a removal shifts the run after it back rather than leaving a
// tombstone, so a long-lived index never fills with them.
typedef struct { uintptr_t a, b; void *value; } fsh_slot;
typedef struct { fsh_slot *slots; int64_t used, size; } fsh_index;

static uint64_t fsh_slot_hash(uintptr_t a, uintptr_t b) {
  uint64_t h = ((uint64_t)a ^ (uint64_t)b * 0x9E3779B97F4A7C15ull) * 0xBF58476D1CE4E5B9ull;
  return h ^ h >> 31;
}

static fsh_slot *fsh_index_find(fsh_index *ix, uintptr_t a, uintptr_t b) {
  if (ix->used == 0) return NULL;
  uint64_t mask = (uint64_t)ix->size - 1;
  for (uint64_t i = fsh_slot_hash(a, b) & mask;; i = (i + 1) & mask) {
    fsh_slot *s = &ix->slots[i];
    if (!s->a) return NULL;
    if (s->a == a && s->b == b) return s;
  }
}

static void fsh_index_put(fsh_index *ix, uintptr_t a, uintptr_t b, void *value) {
  if ((ix->used + 1) * 2 > ix->size) {
    fsh_index old = *ix;
    ix->size = old.size ? old.size * 2 : 8;
    ix->slots = fsh_rt_alloc(ix->size * (int64_t)sizeof(fsh_slot));
    memset(ix->slots, 0, (size_t)ix->size * sizeof(fsh_slot));
    ix->used = 0;
    for (int64_t i = 0; i < old.size; i++) if (old.slots[i].a) fsh_index_put(ix, old.slots[i].a, old.slots[i].b, old.slots[i].value);
    fsh_rt_free(old.slots);
  }
  uint64_t mask = (uint64_t)ix->size - 1, i = fsh_slot_hash(a, b) & mask;
  while (ix->slots[i].a) i = (i + 1) & mask;
  ix->slots[i] = (fsh_slot){ a, b, value };
  ix->used++;
}

static void fsh_index_remove(fsh_index *ix, fsh_slot *s) {
  uint64_t mask = (uint64_t)ix->size - 1, hole = (uint64_t)(s - ix->slots);
  for (uint64_t j = (hole + 1) & mask; ix->slots[j].a; j = (j + 1) & mask) {
    // An entry moves back into the hole when the hole lies between its home slot and it.
    uint64_t home = fsh_slot_hash(ix->slots[j].a, ix->slots[j].b) & mask;
    if (((j - home) & mask) >= ((j - hole) & mask)) {
      ix->slots[hole] = ix->slots[j];
      hole = j;
    }
  }
  ix->slots[hole].a = 0;
  ix->used--;
}

static void fsh_index_free(fsh_index *ix) {
  fsh_rt_free(ix->slots);
  *ix = (fsh_index){ NULL, 0, 0 };
}

// Timers: a heap of deadlines, earliest first, and a thread that wakes each task when its
// deadline passes. Each entry holds a reference to its task.
// A timer wakes a sleeping task, or with a signal, aborts it for 'AbortSignal.timeout'.
// A sleep's timer is tagged with the sleep's frame, so cancelling one leaves its task's others, and
// a signal's with where the signal keeps its timer's place in the heap, -1 once it is off it.
typedef struct { int64_t deadline; uint64_t seq; fsh_task *task; struct fsh_signal *signal; void *tag; } fsh_timer;
void fsh_rt_signal_abort(struct fsh_signal *s);
void fsh_rt_signal_abort_with(struct fsh_signal *s, fsh_str *reason);
void fsh_rt_signal_release(struct fsh_signal *s);
static pthread_mutex_t fsh_timer_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t fsh_timer_changed = PTHREAD_COND_INITIALIZER;
static fsh_timer *fsh_timers = NULL;
static int64_t fsh_timer_count = 0, fsh_timer_capacity = 0;
static uint64_t fsh_timer_seq = 0;
static int32_t fsh_timers_stopping = 0;
static pthread_t fsh_timer_thread;

static int64_t fsh_now(void) {
  fsh_sim_init();
  if (FSH_VIRTUAL) return fsh_sim_now_ns;
  struct timespec now;
  clock_gettime(CLOCK_MONOTONIC, &now);
  return (int64_t)now.tv_sec * 1000000000 + now.tv_nsec;
}

static int fsh_timer_before(fsh_timer a, fsh_timer b) {
  return a.deadline < b.deadline || (a.deadline == b.deadline && a.seq < b.seq);
}

// The timer task's wake for the next setTimeout, of which one is armed at a time: its tag, its
// seq and its place in the heap, kept as the heap moves it, so taking it out needs no search.
static char fsh_wake_tag;
static uint64_t fsh_wake_seq = 0;
static int64_t fsh_wake_at = -1;

static void fsh_timer_moved(int64_t at) {
  if (fsh_timers[at].tag == &fsh_wake_tag && fsh_timers[at].seq == fsh_wake_seq) fsh_wake_at = at;
  if (fsh_timers[at].signal) *(int64_t *)fsh_timers[at].tag = at;
}

static void fsh_timer_swap(int64_t a, int64_t b) {
  fsh_timer t = fsh_timers[a];
  fsh_timers[a] = fsh_timers[b];
  fsh_timers[b] = t;
  fsh_timer_moved(a);
  fsh_timer_moved(b);
}

// The timer at a place is leaving the heap, and the last one moves into it.
static void fsh_timer_vacate(int64_t at) {
  if (fsh_timers[at].tag == &fsh_wake_tag && fsh_timers[at].seq == fsh_wake_seq) fsh_wake_at = -1;
  if (fsh_timers[at].signal) *(int64_t *)fsh_timers[at].tag = -1;
  fsh_timers[at] = fsh_timers[--fsh_timer_count];
  if (at < fsh_timer_count) fsh_timer_moved(at);
}

static void fsh_timer_add(int64_t deadline, fsh_task *task, struct fsh_signal *signal, void *tag) {
  pthread_mutex_lock(&fsh_timer_lock);
  if (fsh_timer_count == fsh_timer_capacity) {
    fsh_timer_capacity = fsh_timer_capacity ? fsh_timer_capacity * 2 : 64;
    fsh_timers = fsh_xrealloc(fsh_timers, fsh_timer_capacity * sizeof(fsh_timer));
  }
  int64_t at = fsh_timer_count++;
  fsh_timers[at] = (fsh_timer){ deadline, ++fsh_timer_seq, task, signal, tag };
  if (tag == &fsh_wake_tag) {
    fsh_wake_seq = fsh_timer_seq;
    fsh_wake_at = at;
  }
  if (signal) *(int64_t *)tag = at;
  while (at > 0 && fsh_timer_before(fsh_timers[at], fsh_timers[(at - 1) / 2])) {
    fsh_timer_swap(at, (at - 1) / 2);
    at = (at - 1) / 2;
  }
  // The timer thread waits for the earliest deadline, so only a new earliest one changes its wait.
  if (at == 0 && !fsh_sim_active) pthread_cond_signal(&fsh_timer_changed);
  pthread_mutex_unlock(&fsh_timer_lock);
}

static fsh_timer fsh_timer_take(void) {
  fsh_timer taken = fsh_timers[0];
  fsh_timer_vacate(0);
  for (int64_t at = 0;;) {
    int64_t least = at, left = at * 2 + 1, right = left + 1;
    if (left < fsh_timer_count && fsh_timer_before(fsh_timers[left], fsh_timers[least])) least = left;
    if (right < fsh_timer_count && fsh_timer_before(fsh_timers[right], fsh_timers[least])) least = right;
    if (least == at) break;
    fsh_timer_swap(at, least);
    at = least;
  }
  return taken;
}

// Takes the timer at a place in the heap out of it, under the timers' lock.
static void fsh_timer_remove(int64_t at) {
  fsh_timer_vacate(at);
  if (at == fsh_timer_count) return;
  while (at > 0 && fsh_timer_before(fsh_timers[at], fsh_timers[(at - 1) / 2])) {
    fsh_timer_swap(at, (at - 1) / 2);
    at = (at - 1) / 2;
  }
  for (;;) {
    int64_t least = at, left = at * 2 + 1, right = left + 1;
    if (left < fsh_timer_count && fsh_timer_before(fsh_timers[left], fsh_timers[least])) least = left;
    if (right < fsh_timer_count && fsh_timer_before(fsh_timers[right], fsh_timers[least])) least = right;
    if (least == at) break;
    fsh_timer_swap(at, least);
    at = least;
  }
}

// Takes the timer task set with tag off the heap, if it is there, giving up its count on the task;
// a sleep's state, when given, is marked cancelled under the timers' lock. A tag that isn't a
// sleep's frame, as a connect attempt's socket, has no state to mark.
static void fsh_timer_cancel(fsh_task *task, void *tag, int32_t *state) {
  pthread_mutex_lock(&fsh_timer_lock);
  int64_t at = 0;
  while (at < fsh_timer_count && (fsh_timers[at].task != task || fsh_timers[at].tag != tag)) at++;
  if (at == fsh_timer_count) return (void)pthread_mutex_unlock(&fsh_timer_lock);
  fsh_timer_remove(at);
  if (state) *state = 2;
  pthread_mutex_unlock(&fsh_timer_lock);
  fsh_task_release(task);
}

// An aborted or cancelled sleep takes its timer off the heap, so it neither waits out its deadline
// holding the task nor wakes it later; one never polled has none. Its state marks it cancelled, so
// an async generator paused on it, polled again, re-arms its timer for the same deadline.
// ponytail: an O(n) search for the entry, a handle kept in the frame if timer heaps grow large
void fsh_rt_sleep_cancel(fsh_task *task, void *frame) {
  fsh_timer_cancel(task, frame, frame);
}

// Takes the timer task's armed wake off the heap, if it hasn't fired, giving up its count.
static void fsh_timer_unarm(void) {
  pthread_mutex_lock(&fsh_timer_lock);
  int64_t at = fsh_wake_at;
  fsh_task *task = at >= 0 ? fsh_timers[at].task : NULL;
  if (at >= 0) fsh_timer_remove(at);
  pthread_mutex_unlock(&fsh_timer_lock);
  if (task) fsh_task_release(task);
}

// What a timer does when it fires, or is dropped at shutdown: its count on the task or signal
// is given up either way.
static void fsh_timer_fire(fsh_timer t, int32_t fire) {
  if (t.signal) {
    if (fire) {
      // As JavaScript's TimeoutError words it.
      fsh_str *why = fsh_rt_str_from_cstring("The operation was aborted due to timeout");
      fsh_rt_signal_abort_with(t.signal, why);
      fsh_rt_str_release(why);
    }
    fsh_rt_signal_release(t.signal);
    return;
  }
  if (fire) fsh_rt_wake(t.task);
  fsh_task_release(t.task);
}

// Drops every timer left, once nothing is there to fire them.
static void fsh_timers_end(void) {
  while (fsh_timer_count > 0) fsh_timer_fire(fsh_timer_take(), 0);
  free(fsh_timers);
  fsh_timers = NULL;
  fsh_timer_capacity = 0;
}

static void *fsh_timing(void *arg) {
  FSH_TL_ROLE("timers");
  pthread_mutex_lock(&fsh_timer_lock);
  while (!fsh_timers_stopping) {
    if (fsh_timer_count > 0 && fsh_timers[0].deadline <= fsh_now()) {
      fsh_timer due = fsh_timer_take();
      pthread_mutex_unlock(&fsh_timer_lock);
      fsh_timer_fire(due, 1);
      pthread_mutex_lock(&fsh_timer_lock);
      continue;
    }
    if (fsh_timer_count == 0) {
      pthread_cond_wait(&fsh_timer_changed, &fsh_timer_lock);
      continue;
    }
    // Condition waits take a wall-clock time, so the wait is the monotonic gap from now.
    int64_t gap = fsh_timers[0].deadline - fsh_now();
    struct timespec until;
    clock_gettime(CLOCK_REALTIME, &until);
    int64_t nanos = until.tv_nsec + gap % 1000000000;
    until.tv_sec += gap / 1000000000 + nanos / 1000000000;
    until.tv_nsec = nanos % 1000000000;
    pthread_cond_timedwait(&fsh_timer_changed, &fsh_timer_lock, &until);
  }
  pthread_mutex_unlock(&fsh_timer_lock);
  return arg;
}

// The callbacks setTimeout and setInterval set, a heap earliest first and ties in the order set
// (seq), which the prelude's one timer task runs in turn, with each timer's place in it by id and
// a count of the strong ones. Each holds its callable's block and vtable.
// weak: a timer that runs while the program does but doesn't keep it running, as an unref'd one.
typedef struct { int64_t deadline, id, every; uint64_t seq; void *block; void **vtable; int32_t weak; } fsh_timeout;
static pthread_mutex_t fsh_timeouts_lock = PTHREAD_MUTEX_INITIALIZER;
static fsh_timeout *fsh_timeouts = NULL;
static int64_t fsh_timeout_count = 0, fsh_timeout_capacity = 0, fsh_timeout_ids = 0, fsh_timeout_strong = 0;
static uint64_t fsh_timeout_seq = 0;
static fsh_index fsh_timeout_places = { NULL, 0, 0 };
// The timer task's wait for the next timer, and the deadline it has a wake set for.
static fsh_task *fsh_timeouts_waiter = NULL;
static int64_t fsh_timeouts_armed = INT64_MAX;
static int32_t fsh_timeouts_claimed = 0, fsh_main_returned = 0;
// process.nextTick, queueMicrotask and setImmediate: a timer of each kind is due at once, ticks
// before microtasks before immediates and timers, as Node drains its queues. One set while a task
// is polled waits here until that poll ends, so it runs after the code that set it, as JavaScript's
// run once the stack empties; a poll stays on its thread, so the queue is the thread's.
enum { FSH_TIMEOUT, FSH_INTERVAL, FSH_TICK, FSH_MICROTASK, FSH_IMMEDIATE };
static __thread fsh_timeout *fsh_soon = NULL;
static __thread int64_t fsh_soon_count = 0, fsh_soon_capacity = 0;

static int fsh_timeout_before(int64_t a, int64_t b) {
  return fsh_timeouts[a].deadline < fsh_timeouts[b].deadline || (fsh_timeouts[a].deadline == fsh_timeouts[b].deadline && fsh_timeouts[a].seq < fsh_timeouts[b].seq);
}

static void fsh_timeout_place(int64_t at) {
  fsh_index_find(&fsh_timeout_places, (uintptr_t)fsh_timeouts[at].id, 0)->value = (void *)(intptr_t)at;
}

static void fsh_timeout_swap(int64_t a, int64_t b) {
  fsh_timeout t = fsh_timeouts[a];
  fsh_timeouts[a] = fsh_timeouts[b];
  fsh_timeouts[b] = t;
  fsh_timeout_place(a);
  fsh_timeout_place(b);
}

// Moves the timer at a place up or down the heap to where it belongs.
static void fsh_timeout_settle(int64_t at) {
  while (at > 0 && fsh_timeout_before(at, (at - 1) / 2)) {
    fsh_timeout_swap(at, (at - 1) / 2);
    at = (at - 1) / 2;
  }
  for (;;) {
    int64_t least = at, left = at * 2 + 1, right = left + 1;
    if (left < fsh_timeout_count && fsh_timeout_before(left, least)) least = left;
    if (right < fsh_timeout_count && fsh_timeout_before(right, least)) least = right;
    if (least == at) return;
    fsh_timeout_swap(at, least);
    at = least;
  }
}

static void fsh_timeout_insert(fsh_timeout t) {
  if (fsh_timeout_count == fsh_timeout_capacity) {
    fsh_timeout_capacity = fsh_timeout_capacity ? fsh_timeout_capacity * 2 : 16;
    fsh_timeouts = fsh_xrealloc(fsh_timeouts, fsh_timeout_capacity * sizeof(fsh_timeout));
  }
  t.seq = ++fsh_timeout_seq;
  int64_t at = fsh_timeout_count++;
  fsh_timeouts[at] = t;
  fsh_index_put(&fsh_timeout_places, (uintptr_t)t.id, 0, (void *)(intptr_t)at);
  if (!t.weak) fsh_timeout_strong++;
  fsh_timeout_settle(at);
}

// The place in the heap of the timer with an id, or -1 once it has run or been cleared.
static int64_t fsh_timeout_find(int64_t id) {
  fsh_slot *slot = fsh_index_find(&fsh_timeout_places, (uintptr_t)id, 0);
  return slot ? (int64_t)(intptr_t)slot->value : -1;
}

static fsh_timeout fsh_timeout_take(int64_t at) {
  fsh_timeout t = fsh_timeouts[at];
  fsh_slot *slot = fsh_index_find(&fsh_timeout_places, (uintptr_t)t.id, 0);
  if (slot) fsh_index_remove(&fsh_timeout_places, slot);
  if (!t.weak) fsh_timeout_strong--;
  if (at != --fsh_timeout_count) {
    fsh_timeouts[at] = fsh_timeouts[fsh_timeout_count];
    fsh_timeout_place(at);
    fsh_timeout_settle(at);
  }
  return t;
}

// Wakes the timer task waiting for the next timer, once something it waits on changed. Called
// with the timers' lock held; the wake happens after it is let go.
static fsh_task *fsh_timeouts_changed(void) {
  fsh_task *waiter = fsh_timeouts_waiter;
  fsh_timeouts_waiter = NULL;
  return waiter;
}

static void fsh_timeouts_wake(fsh_task *waiter) {
  if (!waiter) return;
  fsh_rt_wake(waiter);
  fsh_task_release(waiter);
}

// Whether this call is the one to start the timer task, which then registers it.
int32_t fsh_rt_timeouts_claim(void) {
  fsh_timeouts_starting = __atomic_exchange_n(&fsh_timeouts_claimed, 1, __ATOMIC_ACQ_REL) == 0;
  return fsh_timeouts_starting;
}

// Registered under the tasks' lock, where its end is announced, and announced itself, for a
// main that returned between the claim and now.
void fsh_rt_timeouts_task(fsh_task *task) {
  pthread_mutex_lock(&fsh_alive_lock);
  __atomic_store_n(&fsh_timeouts_task, task, __ATOMIC_RELEASE);
  pthread_cond_broadcast(&fsh_finished);
  pthread_mutex_unlock(&fsh_alive_lock);
}

// Hands the timers this thread holds to the heap, in the order set, under the timers' lock.
// An immediate is due from now, so one set by an immediate waits for the timers already due.
static void fsh_soon_insert(int64_t now) {
  for (int64_t i = 0; i < fsh_soon_count; i++) {
    fsh_timeout t = fsh_soon[i];
    if (t.deadline == INT64_MAX) t.deadline = now;
    fsh_timeout_insert(t);
  }
  fsh_soon_count = 0;
}

static void fsh_soon_flush(void) {
  if (!fsh_soon_count) return;
  pthread_mutex_lock(&fsh_timeouts_lock);
  fsh_soon_insert(fsh_now());
  fsh_task *waiter = fsh_timeouts_changed();
  pthread_mutex_unlock(&fsh_timeouts_lock);
  fsh_timeouts_wake(waiter);
}

// Sets a timer of a kind for a callable, giving its id: a timeout or interval's delay at least
// 1 ms, the other kinds due at once.
int64_t fsh_rt_timeout_set(void *block, void **vtable, int64_t ms, int32_t kind) {
  if (ms < 1 || ms > 2147483647) ms = 1;
  int64_t id = __atomic_add_fetch(&fsh_timeout_ids, 1, __ATOMIC_RELAXED);
  if (kind >= FSH_TICK) {
    // Below any clock reading, ticks first; an immediate's time is taken when it is handed over.
    int64_t at = kind == FSH_TICK ? INT64_MIN : kind == FSH_MICROTASK ? INT64_MIN + 1 : INT64_MAX;
    fsh_timeout t = { at, id, 0, 0, block, vtable, 0 };
    if (fsh_current) {
      if (fsh_soon_count == fsh_soon_capacity) {
        fsh_soon_capacity = fsh_soon_capacity ? fsh_soon_capacity * 2 : 8;
        fsh_soon = fsh_xrealloc(fsh_soon, fsh_soon_capacity * sizeof(fsh_timeout));
      }
      fsh_soon[fsh_soon_count++] = t;
      return id;
    }
    pthread_mutex_lock(&fsh_timeouts_lock);
    if (t.deadline == INT64_MAX) t.deadline = fsh_now();
    fsh_timeout_insert(t);
    fsh_task *waiter = fsh_timeouts_changed();
    pthread_mutex_unlock(&fsh_timeouts_lock);
    fsh_timeouts_wake(waiter);
    return id;
  }
  pthread_mutex_lock(&fsh_timeouts_lock);
  int64_t now = fsh_now();
  int64_t dl = ms > (INT64_MAX - now) / 1000000 ? INT64_MAX : now + ms * 1000000;
  fsh_timeout_insert((fsh_timeout){ dl, id, kind == FSH_INTERVAL ? ms : 0, 0, block, vtable, 0 });
  // A timer due no sooner than the wake the timer task has set changes nothing it waits for.
  fsh_task *waiter = dl < fsh_timeouts_armed ? fsh_timeouts_changed() : NULL;
  pthread_mutex_unlock(&fsh_timeouts_lock);
  fsh_timeouts_wake(waiter);
  return id;
}

// Marks a timer as one the program doesn't wait for.
void fsh_rt_timeout_unref(int64_t id) {
  pthread_mutex_lock(&fsh_timeouts_lock);
  int64_t at = fsh_timeout_find(id);
  if (at >= 0 && !fsh_timeouts[at].weak) {
    fsh_timeouts[at].weak = 1;
    fsh_timeout_strong--;
  }
  fsh_task *waiter = fsh_timeouts_changed();
  pthread_mutex_unlock(&fsh_timeouts_lock);
  fsh_timeouts_wake(waiter);
}

// Marks a timer unref'd before as one the program waits for again.
void fsh_rt_timeout_ref(int64_t id) {
  pthread_mutex_lock(&fsh_timeouts_lock);
  int64_t at = fsh_timeout_find(id);
  if (at >= 0 && fsh_timeouts[at].weak) {
    fsh_timeouts[at].weak = 0;
    fsh_timeout_strong++;
  }
  pthread_mutex_unlock(&fsh_timeouts_lock);
}

// Whether a timer is pending and keeps the program running, as Node's hasRef() answers; one run
// or cleared answers 0.
int32_t fsh_rt_timeout_has_ref(int64_t id) {
  pthread_mutex_lock(&fsh_timeouts_lock);
  int64_t at = fsh_timeout_find(id);
  int32_t strong = at >= 0 && !fsh_timeouts[at].weak;
  pthread_mutex_unlock(&fsh_timeouts_lock);
  return strong;
}

// Whether any timer left keeps the program running.
static int32_t fsh_timeouts_strong(void) {
  return fsh_timeout_strong > 0;
}

// Clears a timer, dropping its callable; one already run or cleared is left alone.
void fsh_rt_timeout_clear(int64_t id) {
  // One this thread still holds is dropped from its queue.
  for (int64_t i = 0; i < fsh_soon_count; i++) {
    if (fsh_soon[i].id != id) continue;
    fsh_timeout t = fsh_soon[i];
    memmove(&fsh_soon[i], &fsh_soon[i + 1], (fsh_soon_count - i - 1) * sizeof(fsh_timeout));
    fsh_soon_count--;
    ((void (*)(void *))t.vtable[0])(t.block);
    return;
  }
  pthread_mutex_lock(&fsh_timeouts_lock);
  int64_t at = fsh_timeout_find(id);
  if (at < 0) return (void)pthread_mutex_unlock(&fsh_timeouts_lock);
  fsh_timeout t = fsh_timeout_take(at);
  fsh_task *waiter = fsh_timeouts_changed();
  pthread_mutex_unlock(&fsh_timeouts_lock);
  ((void (*)(void *))t.vtable[0])(t.block);
  fsh_timeouts_wake(waiter);
}

// Polls for the next timer due, giving its callable's block and vtable in out: 1 with one, an
// interval's own kept and set again its delay from now; 2 once main has returned and no timer
// is left; 0 to wait, woken when one is due or the timers change.
int32_t fsh_rt_timeout_next(fsh_task *task, void **out) {
  pthread_mutex_lock(&fsh_timeouts_lock);
  // Polled again, it is no longer waiting: its count as the waiter is given up, and taken anew
  // if it waits on.
  fsh_task *polled = fsh_timeouts_changed();
  int32_t result = 0;
  int64_t now = fsh_now();
  // What the callback just run queued comes before the next timer due, as Node drains its
  // microtasks between two timers' callbacks.
  fsh_soon_insert(now);
  if (now >= fsh_timeouts_armed) fsh_timeouts_armed = INT64_MAX;
  if (fsh_timeout_count > 0 && fsh_timeouts[0].deadline <= now) {
    fsh_timeout t = fsh_timeout_take(0);
    out[0] = t.block;
    out[1] = t.vtable;
    if (t.every) {
      out[0] = ((void *(*)(void *))t.vtable[1])(t.block);
      t.deadline = t.every > (INT64_MAX - now) / 1000000 ? INT64_MAX : now + t.every * 1000000;
      fsh_timeout_insert(t);
    }
    result = 1;
  } else if (!fsh_timeouts_strong() && fsh_main_returned) result = 2;
  int64_t arm = 0, armed = INT64_MAX;
  if (result == 0) {
    __atomic_fetch_add(&task->refs, 1, __ATOMIC_RELAXED);
    fsh_timeouts_waiter = task;
    arm = fsh_timeout_count > 0 && fsh_timeouts[0].deadline < fsh_timeouts_armed ? fsh_timeouts[0].deadline : 0;
    if (arm) {
      armed = fsh_timeouts_armed;
      fsh_timeouts_armed = arm;
    }
  }
  pthread_mutex_unlock(&fsh_timeouts_lock);
  if (polled) fsh_task_release(polled);
  if (arm) {
    // The later wake set before is taken out, so each earlier deadline doesn't leave one behind.
    if (armed != INT64_MAX) fsh_timer_unarm();
    __atomic_fetch_add(&task->refs, 1, __ATOMIC_RELAXED);
    fsh_timer_add(arm, task, NULL, &fsh_wake_tag);
  }
  if (result == 0) fsh_task_wait(task, "timer_loop", 0);
  return result;
}

// Main has returned: the timer task ends once no timer is left.
static void fsh_timeouts_main_returned(void) {
  pthread_mutex_lock(&fsh_timeouts_lock);
  fsh_main_returned = 1;
  fsh_task *waiter = fsh_timeouts_changed();
  pthread_mutex_unlock(&fsh_timeouts_lock);
  fsh_timeouts_wake(waiter);
}

// Polls a sleep, whose frame holds its state and first the delay in milliseconds, then its
// deadline: done once the deadline has passed, and until then its one timer, added at its first
// poll and never firing early, wakes the task; a poll before then from another wake waits on.
// One whose timer was cancelled (state 2) adds it again, for what is left of its delay.
int32_t fsh_rt_sleep(int64_t *frame, fsh_task *task) {
  int32_t *state = (int32_t *)frame;
  int64_t *deadline = frame + 1;
  if (*state == 2) {
    if (fsh_now() >= *deadline) return 1;
    *state = 1;
    __atomic_fetch_add(&task->refs, 1, __ATOMIC_RELAXED);
    fsh_timer_add(*deadline, task, NULL, frame);
    fsh_task_wait(task, "sleep", 0);
    return 0;
  }
  if (*state != 0) {
    if (fsh_now() >= *deadline) return 1;
    fsh_task_wait(task, "sleep", 0);
    return 0;
  }
  *state = 1;
  int64_t ms = *deadline > 0 ? *deadline : 0, now = fsh_now();
  *deadline = ms > (INT64_MAX - now) / 1000000 ? INT64_MAX : now + ms * 1000000;
  __atomic_fetch_add(&task->refs, 1, __ATOMIC_RELAXED);
  fsh_timer_add(*deadline, task, NULL, frame);
  fsh_task_wait(task, "sleep", 0);
  return 0;
}

// One printed line is several writes; holding the stream's lock across them keeps lines from
// tasks on other threads whole.
// A line for stderr waits for what stdout holds and keeps stdout's lock while it writes, so the
// two streams keep their order and their lines whole in one pipe or file. Stdout's lock is always
// taken first.
// console.group's depth, one for the whole program as Node has one console; each line printed
// while it is above zero is held until it ends, then written indented two spaces a level.
static int64_t fsh_group_depth = 0;
static _Thread_local struct { char *at; size_t n, cap; int on; } fsh_held;

static void fsh_hold(const char *bytes, size_t n) {
  if (fsh_held.n + n > fsh_held.cap) {
    fsh_held.cap = (fsh_held.n + n) * 2;
    fsh_held.at = fsh_xrealloc(fsh_held.at, fsh_held.cap);
  }
  memcpy(fsh_held.at + fsh_held.n, bytes, n);
  fsh_held.n += n;
}

// Printed bytes: held while a line is, else written.
static void fsh_print_bytes(FILE *out, const char *bytes, size_t n) {
  if (fsh_held.on) fsh_hold(bytes, n);
  else fwrite(bytes, 1, n, out);
}


// std:cli's progress line: the line last drawn on stderr by a bar or spinner, held while stdout's
// lock is. Printing takes it away first and draws it again after, so lines printed meanwhile
// scroll above it rather than through it.
static char *fsh_status_text = NULL;
static size_t fsh_status_n = 0;

static void fsh_status_erase(void) {
  if (fsh_status_n) fputs("\r\x1b[2K", stderr);
}

static void fsh_status_draw(void) {
  if (!fsh_status_n) return;
  fflush(stdout);
  fwrite(fsh_status_text, 1, fsh_status_n, stderr);
  fflush(stderr);
}

// Replaces the progress line with `length` bytes, or takes it away with none.
void fsh_rt_status_set(const char *bytes, int64_t length) {
  flockfile(stdout);
  flockfile(stderr);
  fsh_status_erase();
  free(fsh_status_text);
  fsh_status_text = NULL;
  fsh_status_n = 0;
  if (length > 0) {
    fsh_status_text = fsh_xmalloc((size_t)length);
    memcpy(fsh_status_text, bytes, (size_t)length);
    fsh_status_n = (size_t)length;
  }
  fsh_status_draw();
  fflush(stderr);
  funlockfile(stderr);
  funlockfile(stdout);
}

void fsh_rt_print_begin(int32_t stream) {
  flockfile(stdout);
  if (stream == 2) {
    fflush(stdout);
    flockfile(stderr);
  }
  if (fsh_status_n) {
    flockfile(stderr);
    fsh_status_erase();
    funlockfile(stderr);
  }
  if (__atomic_load_n(&fsh_group_depth, __ATOMIC_RELAXED) > 0) {
    fsh_held.on = 1;
    fsh_held.n = 0;
  }
}

void fsh_rt_print_end(int32_t stream) {
  if (fsh_held.on) {
    fsh_held.on = 0;
    FILE *out = stream == 2 ? stderr : stdout;
    int64_t indent = 2 * __atomic_load_n(&fsh_group_depth, __ATOMIC_RELAXED);
    // Every line is indented, the newline ending the last one aside.
    for (size_t i = 0; i < fsh_held.n; i++) {
      if (i == 0 || (fsh_held.at[i - 1] == '\n')) for (int64_t k = 0; k < indent; k++) fputc(' ', out);
      fputc(fsh_held.at[i], out);
    }
  }
  if (fsh_status_n) {
    flockfile(stderr);
    fsh_status_draw();
    funlockfile(stderr);
  }
  if (stream == 2) funlockfile(stderr);
  funlockfile(stdout);
}

// A print's formatted part in a program that groups its output: printf's, held while a line is.
int32_t fsh_rt_print_f(int32_t stream, const char *format, ...) {
  va_list args;
  va_start(args, format);
  int32_t n;
  if (fsh_held.on) {
    va_list again;
    va_copy(again, args);
    n = vsnprintf(NULL, 0, format, args);
    char small[256];
    char *text = n < (int32_t)sizeof small ? small : fsh_xmalloc((size_t)n + 1);
    vsnprintf(text, (size_t)n + 1, format, again);
    va_end(again);
    fsh_hold(text, (size_t)n);
    if (text != small) free(text);
  } else n = vfprintf(stream == 2 ? stderr : stdout, format, args);
  va_end(args);
  return n;
}

// console.group (1) and console.groupEnd (-1), which past the outermost group does nothing.
void fsh_rt_console_group(int32_t by) {
  int64_t depth = __atomic_load_n(&fsh_group_depth, __ATOMIC_RELAXED);
  while (depth + by >= 0 && !__atomic_compare_exchange_n(&fsh_group_depth, &depth, depth + by, 0, __ATOMIC_RELAXED, __ATOMIC_RELAXED)) {}
}

// A line console.time, timeEnd or count writes, through the print path so a group indents it.
static void fsh_console_line(int32_t stream, const char *text) {
  fsh_rt_print_begin(stream);
  fsh_print_bytes(stream == 2 ? stderr : stdout, text, strlen(text));
  fsh_print_bytes(stream == 2 ? stderr : stdout, "\n", 1);
  fsh_rt_print_end(stream);
}

// console.time's start times and console.count's counts, by label.
typedef struct { char *label; int64_t value; } fsh_console_entry;
typedef struct { fsh_console_entry *at; int64_t n, cap; } fsh_console_table;
static fsh_console_table fsh_console_timers, fsh_console_counts;
static pthread_mutex_t fsh_console_lock = PTHREAD_MUTEX_INITIALIZER;

static fsh_console_entry *fsh_console_find(fsh_console_table *t, const char *label) {
  for (int64_t i = 0; i < t->n; i++) if (strcmp(t->at[i].label, label) == 0) return &t->at[i];
  return NULL;
}

static fsh_console_entry *fsh_console_add(fsh_console_table *t, const char *label) {
  if (t->n == t->cap) {
    t->cap = t->cap ? t->cap * 2 : 8;
    t->at = fsh_xrealloc(t->at, (size_t)t->cap * sizeof(fsh_console_entry));
  }
  t->at[t->n].label = strdup(label);
  t->at[t->n].value = 0;
  return &t->at[t->n++];
}

// A label as C text: its bytes up to any NUL, which a label printed would show no further.
static char *fsh_console_label(fsh_str *s) {
  FSH_OPEN(s);
  return strndup(s->bytes, (size_t)s->length);
}

void fsh_rt_console_time(fsh_str *s) {
  char *label = fsh_console_label(s);
  pthread_mutex_lock(&fsh_console_lock);
  int fresh = fsh_console_find(&fsh_console_timers, label) == NULL;
  if (fresh) fsh_console_add(&fsh_console_timers, label)->value = fsh_now();
  pthread_mutex_unlock(&fsh_console_lock);
  if (!fresh) {
    char *line = fsh_xmalloc(strlen(label) + 64);
    sprintf(line, "Warning: Label '%s' already exists for console.time()", label);
    fsh_console_line(2, line);
    free(line);
  }
  free(label);
}

// A time as Node's console.timeEnd writes it: milliseconds below a second, to three places with
// trailing zeros dropped; seconds to three places below a minute; else minutes and seconds.
static void fsh_console_duration(char *out, size_t size, double ms) {
  if (ms >= 60000) {
    int64_t hours = (int64_t)(ms / 3600000), minutes = (int64_t)(ms / 60000) % 60;
    double seconds = ms / 1000 - (double)(hours * 3600 + minutes * 60);
    if (hours) snprintf(out, size, "%lld:%02lld:%06.3f (h:mm:ss.mmm)", (long long)hours, (long long)minutes, seconds);
    else snprintf(out, size, "%lld:%06.3f (m:ss.mmm)", (long long)minutes, seconds);
  } else if (ms >= 1000) snprintf(out, size, "%.3fs", ms / 1000);
  else {
    snprintf(out, size, "%.3f", ms);
    char *end = out + strlen(out);
    while (end[-1] == '0') *--end = 0;
    if (end[-1] == '.') *--end = 0;
    strcat(out, "ms");
  }
}

void fsh_rt_console_time_end(fsh_str *s) {
  char *label = fsh_console_label(s);
  pthread_mutex_lock(&fsh_console_lock);
  fsh_console_entry *e = fsh_console_find(&fsh_console_timers, label);
  int64_t start = e ? e->value : 0;
  if (e) {
    free(e->label);
    *e = fsh_console_timers.at[--fsh_console_timers.n];
  }
  pthread_mutex_unlock(&fsh_console_lock);
  char *line = fsh_xmalloc(strlen(label) + 96);
  if (e) {
    char took[64];
    fsh_console_duration(took, sizeof took, (double)(fsh_now() - start) / 1e6);
    sprintf(line, "%s: %s", label, took);
    fsh_console_line(1, line);
  } else {
    sprintf(line, "Warning: No such label '%s' for console.timeEnd()", label);
    fsh_console_line(2, line);
  }
  free(line);
  free(label);
}

void fsh_rt_console_count(fsh_str *s) {
  char *label = fsh_console_label(s);
  pthread_mutex_lock(&fsh_console_lock);
  fsh_console_entry *e = fsh_console_find(&fsh_console_counts, label);
  if (!e) e = fsh_console_add(&fsh_console_counts, label);
  int64_t n = ++e->value;
  pthread_mutex_unlock(&fsh_console_lock);
  char *line = fsh_xmalloc(strlen(label) + 32);
  sprintf(line, "%s: %lld", label, (long long)n);
  fsh_console_line(1, line);
  free(line);
  free(label);
}

// process.stdout.write and process.stderr.write go through console.log's buffers and locks, so
// what they write keeps its place among printed lines. What they write is flushed at once,
// since a pipe is fully buffered, and a program answering a reader through one, as a language
// server does, would otherwise say nothing until it exits.
void fsh_rt_stream_write(int32_t stream, const char *bytes, int64_t length) {
  fsh_rt_print_begin(stream);
  FILE *to = stream == 2 ? stderr : stdout;
  fwrite(bytes, 1, length, to);
  fflush(to);
  fsh_rt_print_end(stream);
}

// prompt's message, on stdout as process.stdout.write puts it, declared apart from it because std's
// sections and modules share one set of names.
void fsh_rt_prompt_write(const char *bytes, int64_t length) {
  fsh_rt_stream_write(1, bytes, length);
}

