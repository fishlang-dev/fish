
// A code point found in a sorted table of pairs, by its first column.
static const uint32_t *fsh_lookup(const uint32_t (*table)[2], int64_t n, uint32_t cp) {
  int64_t lo = 0, hi = n - 1;
  while (lo <= hi) {
    int64_t mid = (lo + hi) / 2;
    if (table[mid][0] == cp) return table[mid];
    if (table[mid][0] < cp) lo = mid + 1;
    else hi = mid - 1;
  }
  return NULL;
}

static int fsh_in(const uint32_t (*ranges)[2], int64_t n, uint32_t cp) {
  int64_t lo = 0, hi = n - 1;
  while (lo <= hi) {
    int64_t mid = (lo + hi) / 2;
    if (cp < ranges[mid][0]) hi = mid - 1;
    else if (cp > ranges[mid][1]) lo = mid + 1;
    else return 1;
  }
  return 0;
}

#define FSH_COUNT(t) ((int64_t)(sizeof(t) / sizeof(t[0])))

// The code points of WTF-8 text, a lone surrogate as itself, in a buffer the caller frees.
static uint32_t *fsh_code_points(fsh_str *s, int64_t *n) {
  FSH_OPEN(s);
  uint32_t *cps = fsh_rt_alloc((s->length + 1) * sizeof(uint32_t));
  const unsigned char *p = (const unsigned char *)s->bytes;
  *n = 0;
  for (int64_t at = 0; at < s->length;) {
    uint32_t c = p[at];
    if (c < 0x80) at += 1;
    else if (c < 0xE0) c = (c & 0x1F) << 6 | (p[at + 1] & 0x3F), at += 2;
    else if (c < 0xF0) c = fsh_three(p + at), at += 3;
    else c = (c & 0x07) << 18 | (p[at + 1] & 0x3F) << 12 | (p[at + 2] & 0x3F) << 6 | (p[at + 3] & 0x3F), at += 4;
    cps[(*n)++] = c;
  }
  return cps;
}

static char *fsh_put_cp(char *out, uint32_t c) {
  if (c < 0x10000) return out + fsh_put(out, c);
  *out++ = 0xF0 | c >> 18;
  *out++ = 0x80 | (c >> 12 & 0x3F);
  *out++ = 0x80 | (c >> 6 & 0x3F);
  *out++ = 0x80 | (c & 0x3F);
  return out;
}

// Whether a capital sigma at i ends a word, so it lowers to a final sigma: a cased letter
// comes before it and none after, skipping case-ignorable ones, as JavaScript's rule says.
static int fsh_final_sigma(const uint32_t *cps, int64_t n, int64_t i) {
  int64_t j = i - 1;
  while (j >= 0 && fsh_in(fsh_case_ignorable, FSH_COUNT(fsh_case_ignorable), cps[j])) j--;
  if (j < 0 || !fsh_in(fsh_cased, FSH_COUNT(fsh_cased), cps[j])) return 0;
  j = i + 1;
  while (j < n && fsh_in(fsh_case_ignorable, FSH_COUNT(fsh_case_ignorable), cps[j])) j++;
  return j >= n || !fsh_in(fsh_cased, FSH_COUNT(fsh_cased), cps[j]);
}

// JavaScript's toUpperCase (upper) or toLowerCase, code point by code point. ASCII text is
// mapped in one byte loop, or given back when no byte changes. Otherwise a code point may become
// up to three, each at most three times its bytes, so the work is done in three times the length
// and the result copied out at its own size.
fsh_str *fsh_rt_str_case(fsh_str *s, int32_t upper) {
  fsh_str *given = s;
  FSH_OPEN(s);
  const unsigned char *p = (const unsigned char *)s->bytes;
  unsigned char from = upper ? 'a' : 'A';
  int changes = 0;
  int64_t ascii = 0;
  for (; ascii < s->length && p[ascii] < 0x80; ascii++) changes |= (unsigned char)(p[ascii] - from) < 26;
  if (ascii == s->length) {
    if (!changes) {
      fsh_rt_str_retain(given);
      return given;
    }
    fsh_str *out = fsh_str_new(s->length);
    for (int64_t i = 0; i < s->length; i++) out->own[i] = (unsigned char)(p[i] - from) < 26 ? p[i] ^ 0x20 : p[i];
    return fsh_str_done(out);
  }
  int64_t n;
  uint32_t *cps = fsh_code_points(s, &n);
  fsh_str *out = fsh_str_new(s->length * 3);
  char *at = out->own;
  const uint32_t (*simple)[2] = upper ? fsh_upper : fsh_lower;
  const uint32_t (*special)[4] = upper ? fsh_upper_special : fsh_lower_special;
  int64_t simples = upper ? FSH_COUNT(fsh_upper) : FSH_COUNT(fsh_lower);
  int64_t specials = upper ? FSH_COUNT(fsh_upper_special) : FSH_COUNT(fsh_lower_special);
  for (int64_t i = 0; i < n; i++) {
    uint32_t c = cps[i];
    if (c < 0x80) {
      *at++ = c - from < 26 ? c ^ 0x20 : c;
      continue;
    }
    if (!upper && c == 0x3A3) {
      at = fsh_put_cp(at, fsh_final_sigma(cps, n, i) ? 0x3C2 : 0x3C3);
      continue;
    }
    const uint32_t *found = fsh_lookup(simple, simples, c);
    if (found) {
      at = fsh_put_cp(at, found[1]);
      continue;
    }
    int64_t lo = 0, hi = specials - 1, k = -1;
    while (lo <= hi && k < 0) {
      int64_t mid = (lo + hi) / 2;
      if (special[mid][0] == c) k = mid;
      else if (special[mid][0] < c) lo = mid + 1;
      else hi = mid - 1;
    }
    if (k < 0) {
      at = fsh_put_cp(at, c);
      continue;
    }
    for (int x = 1; x < 4 && special[k][x]; x++) at = fsh_put_cp(at, special[k][x]);
  }
  fsh_str *exact = fsh_str_of(out->own, at - out->own);
  fsh_rt_free(out);
  fsh_rt_free(cps);
  return exact;
}

// The async runtime: tasks polled by one worker thread per core.
//
// A task is a block holding a future's frame, the functions that poll it, drop it and drop
// what it gave, then the poll result it finished with. Its state says whether it is waiting
// (idle), queued, being polled, being polled after a wake, or done. It is freed when the last
// of its references goes: the runtime's while it is alive, each JoinHandle, each timer.
enum { FSH_IDLE, FSH_QUEUED, FSH_RUNNING, FSH_NOTIFIED, FSH_DONE };

typedef struct fsh_task fsh_task;
// With aborted set, a poll leaves whatever the frame waits on instead, passing on a wake it was given,
// and gives 4.
typedef int32_t (*fsh_poll_fn)(fsh_task *task, void *frame, int32_t aborted);
typedef void (*fsh_drop_fn)(void *frame);
struct fsh_task {
  int32_t state;
  int32_t outcome;
  // Polled on the blocking pool rather than by a worker: a spawnBlocking call's task.
  int32_t blocking;
  // Started where nothing awaits it, as an async function given as a callback returning nothing
  // is, so the program stays until it is done.
  int32_t started;
  // Set by its JoinHandle's abort(): its next poll cancels what it awaits, its frame is
  // dropped, and it ends with 4.
  int32_t aborted;
  int64_t refs;
  fsh_poll_fn poll;
  fsh_drop_fn drop;
  fsh_drop_fn drop_output;
  fsh_task *joiner;
  fsh_task *prev, *next;
  // The reason it panicked, when its outcome is 3.
  struct fsh_str *panic;
  int64_t frame_size;
  int64_t output_size;
  // In a debug build, the call that spawned it, which its backtraces end with: for a task std
  // spawned with none of the program's frames below, the call that spawned the task doing so.
  const char *spawned;
  // Task inspector metadata: immutable fields set before linking onto fsh_alive; polls and
  // awaiting* updated atomically on the worker polling this task.
  int64_t id;
  const char *name;
  const char *spawn_site;
  int64_t created_ns;
  int64_t polls;
  uint32_t wait_seq;
  // Whether its last poll was stopped at a loop's back-edge.
  int32_t stopped;
  const char *awaiting;
  const char *await_site;
  int64_t await_target;
  // The task group it was spawned into, which it holds a count on, and the glue that moves the
  // error it threw out of its output into the group, as the type the group's await throws.
  struct fsh_group *group;
  void (*fail)(void *output, void *error);
  // Its trace context: the two halves of a trace id, the current span's id and the trace's
  // flags, all zero outside any span. A task starts with a copy of its spawner's.
  int64_t trace[4];
  // The request std:log names its entries with, as std's table keys it, 0 outside any; inherited
  // as the trace context is.
  int64_t log;
  // The AsyncLocalStorage context it runs in, which it holds a count on, inherited at spawn.
  int64_t context;
  // The request budget it counts against, which it holds a count on, inherited at spawn.
  fsh_budget *budget;
  // The worker it is kept on once it made a value that must stay on one thread, or -1.
  int64_t home;
  // Monotonic timestamp when this task was last queued while event-loop delay monitoring was active.
  int64_t queued_ns;
  // Virtual source IP inherited by tasks spawned inside a simulated service node, or empty.
  char sim_node_ip[64];
  char memory[];
};

static int64_t fsh_now(void);
static int64_t fsh_next_task_id = 0;
// How many started tasks aren't done.
static int64_t fsh_started_tasks = 0;
// Set once the runtime has stopped, its threads joined and its tasks dropped.
static int32_t fsh_ended = 0;

static void *fsh_output(fsh_task *t) { return t->memory + t->frame_size; }

// Records what a task is about to park on, with the active user await site when frames are on.
// Uses an even/odd seqlock so concurrent snapshots never read a torn tuple across polls.
static void fsh_task_wait(fsh_task *t, const char *what, int64_t target) {
  if (!t) return;
  uint32_t seq = __atomic_load_n(&t->wait_seq, __ATOMIC_RELAXED);
  __atomic_store_n(&t->wait_seq, seq + 1, __ATOMIC_RELAXED);
  __atomic_thread_fence(__ATOMIC_RELEASE);
  const char *site = fsh_rt_frames ? fsh_rt_frames->site : NULL;
  __atomic_store_n(&t->await_site, site, __ATOMIC_RELAXED);
  __atomic_store_n(&t->await_target, target, __ATOMIC_RELAXED);
  __atomic_store_n(&t->awaiting, what, __ATOMIC_RELAXED);
  __atomic_store_n(&t->wait_seq, seq + 2, __ATOMIC_RELEASE);
}

// A worker's queue: a ring of tasks, guarded by its own lock, which other workers steal from.
// The lock is a spin lock, held for a few loads and stores: a mutex that a thief contends for
// sleeps in the kernel, which costs more than the work it guards.
typedef struct {
  int32_t lock;
  fsh_task **ring;
  int64_t head, count, capacity;
} fsh_queue;

static int64_t fsh_workers = 0;
static fsh_queue *fsh_queues = NULL;
static fsh_queue fsh_injected = { 0, NULL, 0, 0, 0 };
// Each worker's tasks kept on it, which no other worker takes and fsh_queued doesn't count.
static fsh_queue *fsh_homes = NULL;
static pthread_t *fsh_threads = NULL;
static _Thread_local int64_t fsh_worker = -1;
// Workers with nothing to do wait here until a task is queued or the runtime stops.
static pthread_mutex_t fsh_park = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t fsh_parked = PTHREAD_COND_INITIALIZER;
static int64_t fsh_queued = 0;
// Workers waiting on fsh_parked, and workers awake with nothing to run that are looking for a
// task. Queuing one wakes a parked worker only when none is looking, so on a busy runtime a wake
// costs no lock and no system call, as Go's and tokio's schedulers do.
static int64_t fsh_idle = 0;
static int64_t fsh_searching = 0;
static int64_t fsh_stopped = 0;
static int64_t fsh_tasks_live = 0;
static int64_t fsh_workers_busy = 0;
static pthread_cond_t fsh_left = PTHREAD_COND_INITIALIZER;
// The tasks not yet done, dropped when the runtime stops, in lists picked by task id so tasks
// starting and ending on different workers don't contend for one lock; a task's list's lock also
// guards its joiner. How the program ends is announced under fsh_alive_lock.
#define FSH_ALIVE_SHARDS 16
typedef struct { pthread_mutex_t lock; fsh_task *head; } __attribute__((aligned(64))) fsh_alive_shard;
static fsh_alive_shard fsh_alive[FSH_ALIVE_SHARDS] = { [0 ... FSH_ALIVE_SHARDS - 1] = { PTHREAD_MUTEX_INITIALIZER, NULL } };
static pthread_mutex_t fsh_alive_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t fsh_finished = PTHREAD_COND_INITIALIZER;
static int32_t fsh_panicked = 0;
static fsh_task *fsh_main_task = NULL;
// The task this thread is polling, whose trace context is the current one; code that runs
// outside any task, as a program with no async main does, has the thread's own.
static _Thread_local fsh_task *fsh_current = NULL;
static _Thread_local int64_t fsh_trace_root[4];
static _Thread_local int64_t fsh_log_root;
static _Thread_local int64_t fsh_context_root;
static _Thread_local char fsh_sim_root_ip[64];
// Set by the claim that starts the timer task, for the task its thread makes next: the timer
// task has no context, so a timer's callback starts a trace of its own, whichever span was
// current when the first timer was set.
static _Thread_local int32_t fsh_timeouts_starting = 0;
// The task running timers' callbacks, once one is set.
static fsh_task *fsh_timeouts_task = NULL;
// Blocking tasks not yet done, which the runtime's end can't drop while a pool thread may poll one.
static int64_t fsh_blocking_live = 0;
// Blocking tasks done whose pool thread is still letting go of them. The runtime's end waits for
// these, or the blocks that thread is about to free would be counted as leaks.
static int64_t fsh_blocking_ending = 0;

static void fsh_relax(void);

static void fsh_queue_lock(fsh_queue *q) {
  for (int spins = 0; __atomic_exchange_n(&q->lock, 1, __ATOMIC_ACQUIRE); spins++) {
    // Its holder may have been preempted, so a long wait gives up the processor.
    while (__atomic_load_n(&q->lock, __ATOMIC_RELAXED)) {
      if (++spins > 100) sched_yield();
      else fsh_relax();
    }
  }
}

static void fsh_queue_unlock(fsh_queue *q) {
  __atomic_store_n(&q->lock, 0, __ATOMIC_RELEASE);
}

static int fsh_push_checked(fsh_queue *q, fsh_task *t, int check_stopping) {
  fsh_queue_lock(q);
  if (check_stopping && __atomic_load_n(&fsh_stopping, __ATOMIC_ACQUIRE)) {
    fsh_queue_unlock(q);
    return 0;
  }
  if (q->count == q->capacity) {
    int64_t capacity = q->capacity ? q->capacity * 2 : 64;
    fsh_task **ring = fsh_xmalloc(capacity * sizeof(fsh_task *));
    for (int64_t i = 0; i < q->count; i++) ring[i] = q->ring[(q->head + i) % q->capacity];
    free(q->ring);
    q->ring = ring;
    q->head = 0;
    q->capacity = capacity;
  }
  q->ring[(q->head + q->count) % q->capacity] = t;
  __atomic_store_n(&q->count, q->count + 1, __ATOMIC_RELAXED);
  fsh_queue_unlock(q);
  return 1;
}

static void fsh_push(fsh_queue *q, fsh_task *t) {
  (void)fsh_push_checked(q, t, 0);
}

