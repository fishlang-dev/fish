static void fsh_listeners_drop(fsh_listener *ls, int64_t n) {
  for (int64_t i = 0; i < n; i++) ((void (*)(void *))ls[i].vtable[0])(ls[i].block);
  fsh_rt_free(ls);
}

// Runs each listener taken from an aborted signal, in the order given, then drops it.
static void fsh_listeners_run(fsh_listener *ls, int64_t n) {
  for (int64_t i = 0; i < n; i++) ((void (*)(void *))ls[i].vtable[3])(ls[i].block);
  fsh_listeners_drop(ls, n);
}

// signal.addEventListener("abort", f), or with handler set signal.onabort = f, which replaces the
// handler it had where it stood. On a signal aborted already, f never runs, as in JavaScript.
void fsh_rt_abort_listen(fsh_signal *s, void *block, void **vtable, int32_t handler) {
  pthread_mutex_lock(&s->lock);
  if (s->aborted) {
    pthread_mutex_unlock(&s->lock);
    ((void (*)(void *))vtable[0])(block);
    return;
  }
  fsh_listener mine = { block, vtable, handler };
  for (int64_t i = 0; handler && i < s->nlisteners; i++) {
    if (!s->listeners[i].handler) continue;
    fsh_listener old = s->listeners[i];
    s->listeners[i] = mine;
    pthread_mutex_unlock(&s->lock);
    ((void (*)(void *))old.vtable[0])(old.block);
    return;
  }
  if (s->nlisteners == s->caplisteners) {
    s->caplisteners = s->caplisteners ? s->caplisteners * 2 : 2;
    fsh_listener *grown = fsh_rt_alloc(s->caplisteners * (int64_t)sizeof(fsh_listener));
    if (s->nlisteners) memcpy(grown, s->listeners, s->nlisteners * sizeof(fsh_listener));
    fsh_rt_free(s->listeners);
    s->listeners = grown;
  }
  s->listeners[s->nlisteners++] = mine;
  pthread_mutex_unlock(&s->lock);
}

// A growable stack of signals, so a long chain of 'AbortSignal.any' signals is released or
// aborted in a loop rather than one C frame per link.
typedef struct { fsh_signal **at; int64_t n, cap; } fsh_signal_stack;

static void fsh_signal_push(fsh_signal_stack *st, fsh_signal *s) {
  if (st->n == st->cap) {
    st->cap = st->cap ? st->cap * 2 : 8;
    fsh_signal **grown = fsh_rt_alloc(st->cap * (int64_t)sizeof(fsh_signal *));
    if (st->n) memcpy(grown, st->at, st->n * sizeof(fsh_signal *));
    fsh_rt_free(st->at);
    st->at = grown;
  }
  st->at[st->n++] = s;
}

// Gives up a count on a signal, saying whether it was the last. Once only its timer still holds a
// timeout's signal, and no listener waits for it, nothing can see it abort, so the timer goes too:
// a program putting a limit on every write would else hold each one's signal until its limit.
static int32_t fsh_signal_left(fsh_signal *s) {
  if (!s->timed) return __atomic_sub_fetch(&s->count, 1, __ATOMIC_ACQ_REL) == 0;
  pthread_mutex_lock(&fsh_timer_lock);
  int64_t left = __atomic_sub_fetch(&s->count, 1, __ATOMIC_ACQ_REL);
  if (left == 1 && s->timer >= 0 && s->nlisteners == 0) {
    fsh_timer_remove(s->timer);
    left = 0;
  }
  pthread_mutex_unlock(&fsh_timer_lock);
  return left == 0;
}

void fsh_rt_signal_release(fsh_signal *s) {
  if (!s || !fsh_signal_left(s)) return;
  fsh_signal_stack dead = { NULL, 0, 0 };
  for (;;) {
    for (int64_t i = 0; i < s->nsources; i++) {
      fsh_signal *from = s->sources[i];
      pthread_mutex_lock(&from->lock);
      // A place past the list, or holding another, is from a list an abort has since emptied.
      int64_t j = s->places[i];
      if (j >= 0 && j < from->ndeps && from->deps[j].signal == s && from->deps[j].source == i) {
        fsh_dep last = from->deps[--from->ndeps];
        from->deps[j] = last;
        last.signal->places[last.source] = j;
      }
      if (from->ndeps == 0) {
        fsh_rt_free(from->deps);
        from->deps = NULL;
        from->capdeps = 0;
      }
      pthread_mutex_unlock(&from->lock);
      if (fsh_signal_left(from)) fsh_signal_push(&dead, from);
    }
    fsh_rt_free(s->sources);
    fsh_rt_free(s->places);
    if (s->reason) fsh_rt_str_release(s->reason);
    if (s->listeners) fsh_listeners_drop(s->listeners, s->nlisteners);
    fsh_waiters_free(&s->waiting);
    pthread_mutex_destroy(&s->lock);
    fsh_rt_free(s);
    if (dead.n == 0) break;
    s = dead.at[--dead.n];
  }
  fsh_rt_free(dead.at);
}

int32_t fsh_rt_signal_aborted(fsh_signal *s) {
  return __atomic_load_n(&s->aborted, __ATOMIC_ACQUIRE);
}

// Before a wait given a signal polls: it joins the signal's waiters once, and is told whether
// the signal has aborted.
int32_t fsh_rt_signal_enter(fsh_signal *s, int32_t *waiting, fsh_task *task) {
  pthread_mutex_lock(&s->lock);
  int32_t aborted = s->aborted;
  if (!aborted && !*waiting) {
    fsh_wait_on(&s->waiting, task, waiting);
    *waiting = 1;
  }
  pthread_mutex_unlock(&s->lock);
  return aborted;
}

// Once a wait given a signal is over, it leaves the signal's waiters if it is still there.
void fsh_rt_signal_leave(fsh_signal *s, int32_t *waiting, fsh_task *task) {
  if (!*waiting) return;
  *waiting = 0;
  pthread_mutex_lock(&s->lock);
  fsh_task *mine = fsh_unwait(&s->waiting, task, waiting);
  pthread_mutex_unlock(&s->lock);
  if (mine) fsh_task_release(mine);
}

// 'AbortSignal.timeout(ms)': a signal the timer thread aborts after ms, holding a count on it
// until then, or until nothing else holds it.
fsh_signal *fsh_rt_signal_timeout(int64_t ms) {
  fsh_signal *s = fsh_rt_signal_new();
  s->count = 2;
  s->timed = 1;
  int64_t now = fsh_now();
  ms = ms > 0 ? ms : 0;
  fsh_timer_add(ms > (INT64_MAX - now) / 1000000 ? INT64_MAX : now + ms * 1000000, NULL, s, &s->timer);
  return s;
}

// 'AbortSignal.any(signals)': a signal that aborts with the first of its n sources to, or is
// aborted already when one of them is.
fsh_signal *fsh_rt_signal_any(fsh_signal **from, int64_t n) {
  fsh_signal *s = fsh_rt_signal_new();
  if (n > 0) {
    s->sources = fsh_rt_alloc(n * (int64_t)sizeof(fsh_signal *));
    s->places = fsh_rt_alloc(n * (int64_t)sizeof(int64_t));
  }
  for (int64_t i = 0; i < n; i++) {
    fsh_signal *f = from[i];
    __atomic_fetch_add(&f->count, 1, __ATOMIC_RELAXED);
    s->places[i] = -1;
    s->sources[s->nsources++] = f;
    pthread_mutex_lock(&f->lock);
    if (__atomic_load_n(&f->aborted, __ATOMIC_ACQUIRE)) {
      if (!__atomic_load_n(&s->aborted, __ATOMIC_ACQUIRE) && f->reason) {
        fsh_rt_str_retain(f->reason);
        s->reason = f->reason;
      }
      __atomic_store_n(&s->aborted, 1, __ATOMIC_RELEASE);
    }
    else if (!__atomic_load_n(&s->aborted, __ATOMIC_ACQUIRE)) {
      if (f->ndeps == f->capdeps) {
        f->capdeps = f->capdeps ? f->capdeps * 2 : 4;
        fsh_dep *grown = fsh_rt_alloc(f->capdeps * (int64_t)sizeof(fsh_dep));
        if (f->ndeps) memcpy(grown, f->deps, f->ndeps * sizeof(fsh_dep));
        fsh_rt_free(f->deps);
        f->deps = grown;
      }
      s->places[i] = f->ndeps;
      f->deps[f->ndeps++] = (fsh_dep){ s, i };
    }
    pthread_mutex_unlock(&f->lock);
  }
  return s;
}

// Aborts once, waking every task waiting on the signal to see it, then its dependents the same
// way. Each signal on the stack holds a count of the loop's own; a dependent whose count already
// reached zero is being freed, so it is passed over, not revived.
// abort(reason): the first abort's reason is kept, NULL giving the default; a dependent takes its
// source's.
void fsh_rt_signal_abort_with(fsh_signal *s, fsh_str *reason) {
  __atomic_fetch_add(&s->count, 1, __ATOMIC_RELAXED);
  pthread_mutex_lock(&s->lock);
  if (!s->aborted && !s->reason && reason) {
    fsh_rt_str_retain(reason);
    s->reason = reason;
  }
  pthread_mutex_unlock(&s->lock);
  fsh_signal_stack todo = { NULL, 0, 0 };
  fsh_signal_push(&todo, s);
  while (todo.n > 0) {
    s = todo.at[--todo.n];
    pthread_mutex_lock(&s->lock);
    int32_t first = !s->aborted;
    __atomic_store_n(&s->aborted, 1, __ATOMIC_RELEASE);
    fsh_waiter *waiting = fsh_waiters_take(&s->waiting);
    fsh_listener *listeners = first ? s->listeners : NULL;
    int64_t nlisteners = first ? s->nlisteners : 0;
    if (first) {
      s->listeners = NULL;
      s->nlisteners = s->caplisteners = 0;
    }
    for (int64_t i = 0; i < s->ndeps; i++) {
      fsh_signal *d = s->deps[i].signal;
      int64_t c = __atomic_load_n(&d->count, __ATOMIC_ACQUIRE);
      while (c > 0 && !__atomic_compare_exchange_n(&d->count, &c, c + 1, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) {}
      if (c <= 0) continue;
      pthread_mutex_lock(&d->lock);
      if (!d->aborted && !d->reason && s->reason) {
        fsh_rt_str_retain(s->reason);
        d->reason = s->reason;
      }
      pthread_mutex_unlock(&d->lock);
      fsh_signal_push(&todo, d);
    }
    fsh_rt_free(s->deps);
    s->deps = NULL;
    s->ndeps = s->capdeps = 0;
    pthread_mutex_unlock(&s->lock);
    fsh_waiters_wake(waiting, 1);
    // Run with no lock held, so a listener may read the signal or abort another.
    if (listeners) fsh_listeners_run(listeners, nlisteners);
    fsh_rt_signal_release(s);
  }
  fsh_rt_free(todo.at);
}

void fsh_rt_signal_abort(fsh_signal *s) {
  fsh_rt_signal_abort_with(s, NULL);
}

// signal.reason: NULL until it aborts, then its reason, or JavaScript's default wording.
fsh_str *fsh_rt_signal_reason(fsh_signal *s) {
  pthread_mutex_lock(&s->lock);
  fsh_str *reason = s->aborted ? s->reason : NULL;
  int aborted = s->aborted;
  if (reason) fsh_rt_str_retain(reason);
  pthread_mutex_unlock(&s->lock);
  if (!aborted || reason) return reason;
  return fsh_rt_str_from_cstring("This operation was aborted");
}

// AbortSignal.abort(reason): a signal aborted already.
fsh_signal *fsh_rt_signal_aborted_new(fsh_str *reason) {
  fsh_signal *s = fsh_rt_signal_new();
  fsh_rt_signal_abort_with(s, reason);
  return s;
}

// A task group's block, shared by the 'taskGroup' call awaiting it, the handle its closure spawns
// through, and every task spawned into it: its count, its lock, how many of its tasks aren't
// done, the task awaiting them, its signal, the first error a task threw, kept as the type the
// await throws until the awaiter takes it, the first panic's reason, and whether the await is
// over, after which dropping the awaiter's handle aborts nothing. With a limit, at most max of
// its tasks run at once: a spawn past it waits in queue, in order, counted live but not running.
//
// Lock order: a group's lock is the innermost there is. Nothing else is locked and nothing is
// called while it is held: fsh_run gives its task's list's lock back before a task's end takes it, and
// the signal is aborted, the awaiter woken and every count released only once it is given back.
typedef struct fsh_group {
  int64_t count; pthread_mutex_t lock; int64_t live; fsh_task *waiter; fsh_signal *signal;
  int32_t errored, over; fsh_str *panic; void *error; int64_t error_size; fsh_drop_fn drop_error;
  int64_t max, running, first, queued, room; fsh_task **queue;
} fsh_group;

// A new group with one count, its closure's, running at most max tasks at once, or any number at 0.
fsh_group *fsh_rt_group_new(int64_t max) {
  fsh_group *g = fsh_rt_alloc(sizeof(fsh_group));
  g->count = 1;
  g->max = max;
  g->running = g->first = g->queued = g->room = 0;
  g->queue = NULL;
  pthread_mutex_init(&g->lock, NULL);
  g->live = 0;
  g->waiter = NULL;
  g->signal = fsh_rt_signal_new();
  g->errored = g->over = 0;
  g->panic = NULL;
  g->error = NULL;
  g->error_size = 0;
  g->drop_error = NULL;
  return g;
}

// The awaiter's count on a group just made, before anything runs: with it, room for an error of
// the type the await throws, when it throws one, and the function dropping one never taken.
void fsh_rt_group_scope(fsh_group *g, int64_t error_size, fsh_drop_fn drop_error) {
  __atomic_fetch_add(&g->count, 1, __ATOMIC_RELAXED);
  if (error_size < 0) return;
  g->error = fsh_rt_alloc(error_size > 0 ? error_size : 1);
  g->error_size = error_size;
  g->drop_error = drop_error;
}

// Another handle to the group's signal.
fsh_signal *fsh_rt_group_signal(fsh_group *g) {
  __atomic_fetch_add(&g->signal->count, 1, __ATOMIC_RELAXED);
  return g->signal;
}

// The group's closure threw: its tasks are told to stop.
void fsh_rt_group_abort(fsh_group *g) {
  fsh_rt_signal_abort(g->signal);
}

void fsh_rt_group_release(fsh_group *g) {
  if (!g || __atomic_sub_fetch(&g->count, 1, __ATOMIC_ACQ_REL) > 0) return;
  if (g->errored && g->drop_error) g->drop_error(g->error);
  fsh_rt_free(g->error);
  fsh_rt_str_release(g->panic);
  if (g->waiter) fsh_task_release(g->waiter);
  fsh_rt_signal_release(g->signal);
  fsh_rt_free(g->queue);
  pthread_mutex_destroy(&g->lock);
  fsh_rt_free(g);
}

// Drops the awaiter's handle. Before the await is over, its future was dropped where it waited:
// the group's signal is aborted, and its tasks finish on their own, waking nobody.
void fsh_rt_group_drop(fsh_group *g) {
  if (!g) return;
  pthread_mutex_lock(&g->lock);
  int32_t over = g->over;
  fsh_task *waiter = g->waiter;
  g->waiter = NULL;
  pthread_mutex_unlock(&g->lock);
  if (waiter) fsh_task_release(waiter);
  if (!over) fsh_rt_signal_abort(g->signal);
  fsh_rt_group_release(g);
}

// Starts a future as a task of the group, which waits for it and gives no handle to it: the
// runtime's reference is the task's only one, and the task holds a count on the group.
void fsh_rt_group_spawn(fsh_group *g, fsh_poll_fn poll, fsh_drop_fn drop, fsh_drop_fn drop_output, void (*fail)(void *, void *), void *frame, int64_t frame_size, int64_t output_size, const char *name, const char *site) {
  fsh_task *t = fsh_task_new(poll, drop, drop_output, frame, frame_size, output_size, name, site, 0);
  t->refs = 1;
  __atomic_fetch_add(&g->count, 1, __ATOMIC_RELAXED);
  t->group = g;
  t->fail = fail;
  int32_t start = 1;
  pthread_mutex_lock(&g->lock);
  g->live++;
  if (g->max > 0 && g->running >= g->max) {
    start = 0;
    if (g->first + g->queued == g->room) {
      if (g->first > 0) {
        memmove(g->queue, g->queue + g->first, g->queued * sizeof(fsh_task *));
        g->first = 0;
      }
      if (g->queued == g->room) {
        g->room = g->room ? g->room * 2 : 8;
        fsh_task **grown = fsh_rt_alloc(g->room * sizeof(fsh_task *));
        if (g->queued) memcpy(grown, g->queue, g->queued * sizeof(fsh_task *));
        fsh_rt_free(g->queue);
        g->queue = grown;
      }
    }
    g->queue[g->first + g->queued++] = t;
  } else {
    g->running++;
  }
  pthread_mutex_unlock(&g->lock);
  if (start) fsh_schedule(t);
}

// A task of a group is done. The first to throw gives the group its error and the first to
// panic its reason, and either aborts the group's signal; then the task is no longer live, and
// the last one wakes the awaiter. The error is moved outside the lock: only the task that
// claimed the group's room for it writes there, and it is read once no task is live.
static void fsh_group_done(fsh_group *g, fsh_task *t, int32_t result) {
  if (result >= 2) {
    fsh_str *reason = result == 3 ? t->panic : NULL;
    int32_t claimed = 0;
    fsh_rt_str_retain(reason);
    pthread_mutex_lock(&g->lock);
    if (result == 2 && t->fail && g->error && !g->errored) g->errored = claimed = 1;
    if (reason && !g->panic) {
      g->panic = reason;
      reason = NULL;
    }
    pthread_mutex_unlock(&g->lock);
    fsh_rt_str_release(reason);
    if (claimed) {
      t->fail(fsh_output(t), g->error);
      t->outcome = 0;
    }
    fsh_rt_signal_abort(g->signal);
  }
  fsh_task *next = NULL;
  pthread_mutex_lock(&g->lock);
  if (g->queued > 0) {
    next = g->queue[g->first++];
    if (--g->queued == 0) g->first = 0;
  } else {
    g->running--;
  }
  fsh_task *waiter = --g->live == 0 ? g->waiter : NULL;
  if (waiter) g->waiter = NULL;
  pthread_mutex_unlock(&g->lock);
  if (next) fsh_schedule(next);
  fsh_wake_waiter(waiter);
}

// Awaits a group's tasks. While any is live, the awaiting task is noted for the last of them to
// wake, and this gives 0; so it does while the group's closure is still running and no task has
// failed. Once none is live, it gives 1, or 2 with the first error a task threw moved to out; if
// a task panicked, the awaiter panics at at instead, as one awaiting that task would.
int32_t fsh_rt_group_wait(fsh_group *g, fsh_task *waiter, void *out, const char *at, int32_t running) {
  fsh_task *old = NULL;
  fsh_str *panic = NULL;
  int32_t result = 0;
  pthread_mutex_lock(&g->lock);
  if (g->live > 0) {
    if (g->waiter != waiter) {
      old = g->waiter;
      __atomic_fetch_add(&waiter->refs, 1, __ATOMIC_RELAXED);
      g->waiter = waiter;
    }
  } else if (!running || g->errored || g->panic) {
    g->over = 1;
    panic = g->panic;
    g->panic = NULL;
    result = 1;
    if (!panic && g->errored) {
      memcpy(out, g->error, g->error_size);
      g->errored = 0;
      result = 2;
    }
  }
  pthread_mutex_unlock(&g->lock);
  if (old) fsh_task_release(old);
  if (panic) {
    char reason[1100];
    fsh_str *text = panic;
    FSH_OPEN(text);
    int n = snprintf(reason, sizeof reason, "a task this awaited panicked: %.*s", (int)text->length, text->bytes);
    fsh_rt_str_release(panic);
    fsh_panic_at(at);
    fsh_panic_write(reason, strlen(reason));
    fsh_panic_reason(reason, n < (int)sizeof reason ? (size_t)n : sizeof reason - 1);
    fsh_rt_panic("\ncatch what can fail inside the group's tasks, or 'spawn' one and await 'handle.join()' to catch its panic\n");
  }
  if (result == 0 && !running) fsh_task_wait(waiter, "task_group", 0);
  return result;
}

// A group's future is cancelled where it waits: the group no longer wakes its task.
void fsh_rt_group_leave(fsh_group *g) {
  if (!g) return;
  pthread_mutex_lock(&g->lock);
  fsh_task *waiter = g->waiter;
  g->waiter = NULL;
  pthread_mutex_unlock(&g->lock);
  if (waiter) fsh_task_release(waiter);
}

// 'process.shutdown': a signal the first SIGINT or SIGTERM aborts. Its handlers are installed the
// first time a program asks for it, so one that never does dies at Ctrl-C as usual. A handler
// only writes the signal's number to a nonblocking pipe, as async-signal-safe code must; a thread
// of its own reads it, aborting the signal the first time and exiting with 128 plus the number the
// second, flushing output but running no drops. The block is static and the runtime holds a count
// on it, so it is never freed.
static fsh_signal fsh_shutdown;
static pthread_once_t fsh_shutdown_once = PTHREAD_ONCE_INIT;
static int fsh_shutdown_pipe[2];

static void fsh_shutdown_caught(int sig) {
  int saved = errno;
  unsigned char number = (unsigned char)sig;
  (void)!write(fsh_shutdown_pipe[1], &number, 1);
  errno = saved;
}

// The second signal's exit flushes what output it can. A stream another thread holds, as one
// blocked writing a line to a full pipe does, is skipped; a flush that blocks itself is cut off
// by the watcher's exit a second later.
static int32_t fsh_shutdown_code;

static void *fsh_shutdown_flush(void *arg) {
  (void)arg;
  FILE *streams[2] = { stdout, stderr };
  for (int i = 0; i < 2; i++) {
    if (ftrylockfile(streams[i]) != 0) continue;
    fflush(streams[i]);
    funlockfile(streams[i]);
  }
  _exit(fsh_shutdown_code);
}

static void *fsh_shutdown_watch(void *arg) {
  (void)arg;
  int32_t seen = 0;
  for (;;) {
    unsigned char number;
    ssize_t got = read(fsh_shutdown_pipe[0], &number, 1);
    if (got < 0 && errno == EINTR) continue;
    if (got <= 0) return NULL;
    if (seen++ == 0) {
      __atomic_store_n(&fsh_shutdown_busy, 1, __ATOMIC_SEQ_CST);
      if (!__atomic_load_n(&fsh_stopping, __ATOMIC_SEQ_CST)) fsh_rt_signal_abort(&fsh_shutdown);
      __atomic_store_n(&fsh_shutdown_busy, 0, __ATOMIC_SEQ_CST);
      if (__atomic_load_n(&fsh_stopping, __ATOMIC_SEQ_CST)) {
        pthread_mutex_lock(&fsh_park);
        pthread_cond_signal(&fsh_left);
        pthread_mutex_unlock(&fsh_park);
      }
      continue;
    }
    fsh_shutdown_code = 128 + number;
    pthread_t flusher;
    if (pthread_create(&flusher, NULL, fsh_shutdown_flush, NULL) == 0) {
      struct timespec bound = { 1, 0 };
      nanosleep(&bound, NULL);
    }
    _exit(fsh_shutdown_code);
  }
}

static void fsh_shutdown_waiters_free(void) {
  pthread_mutex_lock(&fsh_shutdown.lock);
  fsh_waiters w = fsh_shutdown.waiting;
  fsh_shutdown.waiting = FSH_NO_WAITERS;
  pthread_mutex_unlock(&fsh_shutdown.lock);
  fsh_waiters_free(&w);
}

static void fsh_shutdown_start(void) {
  fsh_sim_init();
  fsh_shutdown.count = 1;
  pthread_mutex_init(&fsh_shutdown.lock, NULL);
  fsh_shutdown_end = fsh_shutdown_waiters_free;
  // In deterministic simulation mode, never spawn a background signal-watcher thread that would
  // race on fsh_sim_ready; leave default SIGINT/SIGTERM process termination in place.
  if (fsh_sim_active) return;
  const char *failed = "fish: the shutdown signal couldn't be set up, so SIGINT and SIGTERM end the program at once\n";
  if (pipe(fsh_shutdown_pipe) != 0) return (void)fputs(failed, stderr);
  fcntl(fsh_shutdown_pipe[0], F_SETFD, FD_CLOEXEC);
  fcntl(fsh_shutdown_pipe[1], F_SETFD, FD_CLOEXEC);
  fcntl(fsh_shutdown_pipe[1], F_SETFL, O_NONBLOCK);
  pthread_t watcher;
  if (pthread_create(&watcher, NULL, fsh_shutdown_watch, NULL) != 0) return (void)fputs(failed, stderr);
  pthread_detach(watcher);
  struct sigaction caught;
  memset(&caught, 0, sizeof caught);
  caught.sa_handler = fsh_shutdown_caught;
  sigemptyset(&caught.sa_mask);
  caught.sa_flags = SA_RESTART;
  sigaction(SIGINT, &caught, NULL);
  sigaction(SIGTERM, &caught, NULL);
}

// serve's per-request budgets, each an i64 handle to std. Limits are 0 for none, CPU in ms.
int64_t fsh_rt_budget_new(int64_t max_bytes, int64_t max_tasks, int64_t max_cpu_ms) {
  fsh_budget *b = fsh_rt_alloc(sizeof(fsh_budget));
  memset(b, 0, sizeof *b);
  b->refs = 1;
  b->max_bytes = max_bytes;
  // The handler's own task counts, so the limit is on the tasks it spawns besides.
  b->max_tasks = max_tasks > 0 ? max_tasks + 1 : 0;
  b->max_cpu_ns = max_cpu_ms * 1000000;
  b->signal = fsh_rt_signal_new();
  return (int64_t)(intptr_t)b;
}

// Makes the budget the one this thread's spawns and allocations count against, 0 none, until
// left: std enters one only around spawning a request's handler.
void fsh_rt_budget_enter(int64_t b) {
  fsh_budget_now = (fsh_budget *)(intptr_t)b;
}

// Which limit went over first: 0 none, 1 bytes, 2 tasks, 3 CPU.
int64_t fsh_rt_budget_over(int64_t b) {
  return __atomic_load_n(&((fsh_budget *)(intptr_t)b)->over, __ATOMIC_ACQUIRE);
}

// Notes that the request's handler has answered, and whether it has.
void fsh_rt_budget_answer(int64_t b) {
  if (b) __atomic_store_n(&((fsh_budget *)(intptr_t)b)->answered, 1, __ATOMIC_RELEASE);
}

int64_t fsh_rt_budget_answered(int64_t b) {
  return __atomic_load_n(&((fsh_budget *)(intptr_t)b)->answered, __ATOMIC_ACQUIRE);
}

// The budget the running task counts against, 0 for none: a request's, or measure()'s.
int64_t fsh_rt_budget_current(void) {
  return (int64_t)(intptr_t)fsh_budget_now;
}

// What a budget's tasks have spent so far: bytes allocated, allocations, tasks spawned besides the
// first, which is the handler's or the measured one, and CPU in nanoseconds of polls that ended.
void fsh_rt_budget_cost(int64_t b, int64_t *out) {
  fsh_budget *p = (fsh_budget *)(intptr_t)b;
  out[0] = __atomic_load_n(&p->bytes, __ATOMIC_RELAXED);
  out[1] = __atomic_load_n(&p->allocs, __ATOMIC_RELAXED);
  int64_t tasks = __atomic_load_n(&p->tasks, __ATOMIC_RELAXED);
  out[2] = tasks > 0 ? tasks - 1 : 0;
  out[3] = __atomic_load_n(&p->cpu_ns, __ATOMIC_RELAXED);
}

void fsh_rt_budget_release(int64_t b) {
  fsh_budget_release((fsh_budget *)(intptr_t)b);
}

// The signal the budget aborts when a limit goes over, as a counted handle.
fsh_signal *fsh_rt_budget_signal(int64_t b) {
  fsh_signal *s = ((fsh_budget *)(intptr_t)b)->signal;
  __atomic_fetch_add(&s->count, 1, __ATOMIC_RELAXED);
  return s;
}

fsh_signal *fsh_rt_signal_shutdown(void) {
  pthread_once(&fsh_shutdown_once, fsh_shutdown_start);
  __atomic_fetch_add(&fsh_shutdown.count, 1, __ATOMIC_RELAXED);
  return &fsh_shutdown;
}

// Signals a program listens for, counted as they arrive. A handler only writes the signal's number
// to a nonblocking pipe, as async-signal-safe code must, and a thread of its own counts them, so
// std can see a new delivery by its count going up. A signal listened for this way replaces
// whatever handled it before, the shutdown signal's SIGINT and SIGTERM handlers included.
static int64_t fsh_signal_counts[65];
static int fsh_signals_pipe[2] = { -1, -1 };
static pthread_once_t fsh_signals_once = PTHREAD_ONCE_INIT;
static int32_t fsh_signals_ready = 0;

static void fsh_signals_caught(int sig) {
  int saved = errno;
  unsigned char number = (unsigned char)sig;
  (void)!write(fsh_signals_pipe[1], &number, 1);
  errno = saved;
}

static void *fsh_signals_watch(void *arg) {
  (void)arg;
  for (;;) {
    unsigned char number;
    ssize_t got = read(fsh_signals_pipe[0], &number, 1);
    if (got < 0 && errno == EINTR) continue;
    if (got <= 0) return NULL;
    if (number < 65) __atomic_fetch_add(&fsh_signal_counts[number], 1, __ATOMIC_RELEASE);
  }
}

static void fsh_signals_start(void) {
  if (pipe(fsh_signals_pipe) != 0) return;
  fcntl(fsh_signals_pipe[0], F_SETFD, FD_CLOEXEC);
  fcntl(fsh_signals_pipe[1], F_SETFD, FD_CLOEXEC);
  fcntl(fsh_signals_pipe[1], F_SETFL, O_NONBLOCK);
  pthread_t watcher;
  if (pthread_create(&watcher, NULL, fsh_signals_watch, NULL) != 0) return;
  pthread_detach(watcher);
  fsh_signals_ready = 1;
}

// Starts counting signal n, giving how many have arrived so far, or -1 when it can't be caught.
int64_t fsh_rt_signal_listen(int64_t n) {
  if (n < 1 || n > 64 || n == SIGKILL || n == SIGSTOP) return -1;
#ifdef FSH_PROFILE
  if (n == SIGPROF && fsh_prof_is_active()) return -1;
#endif
  pthread_once(&fsh_signals_once, fsh_signals_start);
  if (!fsh_signals_ready) return -1;
  struct sigaction caught;
  memset(&caught, 0, sizeof caught);
  caught.sa_handler = fsh_signals_caught;
  sigemptyset(&caught.sa_mask);
  caught.sa_flags = SA_RESTART;
  if (sigaction((int)n, &caught, NULL) != 0) return -1;
  return __atomic_load_n(&fsh_signal_counts[n], __ATOMIC_ACQUIRE);
}

int64_t fsh_rt_signal_count(int64_t n) {
  return n < 1 || n > 64 ? 0 : __atomic_load_n(&fsh_signal_counts[n], __ATOMIC_ACQUIRE);
}

