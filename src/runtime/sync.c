// A Lock's word: 0 unlocked, or the token of the thread holding it. A lock is held only for a
// synchronous callback, so a waiter spins briefly, gives its thread up a few times, then sleeps
// until the word changes. Taking a lock this thread already holds would wait forever, so it is
// refused: 1, and the caller panics.
static int32_t fsh_me(void) {
  // 0 marks an unlocked word, so a counter wrapping round skips it.
  while (!fsh_token) fsh_token = __atomic_add_fetch(&fsh_tokens, 1, __ATOMIC_RELAXED);
  return fsh_token;
}

// Whether this thread holds what holder marks, a listener process.exit() runs counting what the
// thread held when it called it.
static int fsh_mine(int32_t holder) {
  return holder == fsh_me() || (holder != 0 && holder == fsh_exit_token);
}

// Whether a lock's holder is a thread's token from before it panicked. Until a thread panics
// holding a lock, which is rare, the answer needs no lock.
static int fsh_poison_holder(int32_t holder) {
  if (__atomic_load_n(&fsh_poison_count, __ATOMIC_SEQ_CST) == 0) return 0;
  pthread_mutex_lock(&fsh_poison_lock);
  int found = 0;
  for (int64_t i = 0; i < fsh_poison_count && !found; i++) found = fsh_poison_tokens[i] == holder;
  pthread_mutex_unlock(&fsh_poison_lock);
  return found;
}

// A wait on a word that held seen, which a free word never holds: early tries give the thread up,
// later ones sleep until the word changes or holder, a token or 0 for readers, is poisoned. One
// that can never end, as process.exit() stopped the holder, is given up.
static void fsh_lock_pause(int32_t *word, int32_t seen, int32_t holder, int spins) {
  if (spins < 80) return (void)sched_yield();
  fsh_lock_park *p = fsh_park_of(word);
  pthread_mutex_lock(&p->lock);
  __atomic_add_fetch(&p->waiters, 1, __ATOMIC_SEQ_CST);
  int halted = 0;
  while (__atomic_load_n(word, __ATOMIC_SEQ_CST) == seen && !(holder && fsh_poison_holder(holder))) {
    halted = fsh_halted(word, holder);
    if (halted) break;
    pthread_cond_wait(&p->changed, &p->lock);
  }
  __atomic_sub_fetch(&p->waiters, 1, __ATOMIC_SEQ_CST);
  pthread_mutex_unlock(&p->lock);
  if (halted) fsh_exit_give_up();
}

#ifndef FSH_LOCK_ORDER
// 2 when a task panicked holding the lock, which stays held, so the caller panics too.
int32_t fsh_rt_lock(int32_t *word) {
  int32_t me = fsh_me();
  if (fsh_mine(__atomic_load_n(word, __ATOMIC_RELAXED))) return 1;
  fsh_awaited mine = { NULL, me, word, 0 };
  int waits = 0;
  for (int spins = 0;; spins++) {
    int32_t open = 0;
    if (__atomic_compare_exchange_n(word, &open, me, 1, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) {
      if (waits) fsh_unawait(&mine);
      fsh_locks_held++;
      return 0;
    }
    if (spins >= 64 && open) {
      if (fsh_poison_holder(open)) {
        if (waits) fsh_unawait(&mine);
        return 2;
      }
      if (!waits) {
        int awaited = fsh_await(&mine);
        if (awaited == 0) return 1;
        if (awaited == 2) continue;
        waits = 1;
      }
      fsh_lock_pause(word, open, open, spins);
    }
  }
}

void fsh_rt_unlock(int32_t *word) {
  fsh_locks_held--;
  __atomic_store_n(word, 0, __ATOMIC_SEQ_CST);
  fsh_lock_wake(word);
}

// 'tryLock': takes the word only if it is free now, else 3, this thread's own hold included,
// which a wait would never see end; 2 as fsh_rt_lock gives it.
int32_t fsh_rt_try_lock(int32_t *word, const char *at) {
  (void)at;
  int32_t open = 0;
  if (__atomic_compare_exchange_n(word, &open, fsh_me(), 0, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) {
    fsh_locks_held++;
    return 0;
  }
  return open != fsh_me() && fsh_poison_holder(open) ? 2 : 3;
}
#else
// Lock-order checking, in debug builds only, as Linux's lockdep does it. Each static Lock /
// shared creation site is given one class id, kept in its word while it is free as minus the id,
// so it moves with the value and repeated allocations at the same site never grow the table; a
// word of 0 is a lock made while compiling, given an id when first taken. Every "A held while B
// was taken" is an edge in one graph of all threads' takings, and a taking whose edge would close
// a cycle panics, naming both locks, whether or not the threads ever met: two tasks taking them
// in those orders at once would wait on each other forever.
typedef struct { int32_t to; const char *held; const char *taken; } fsh_order_edge;
typedef struct { const char *made; fsh_order_edge *edges; int32_t count, capacity; } fsh_order_lock;
static pthread_mutex_t fsh_order_mutex = PTHREAD_MUTEX_INITIALIZER;
static fsh_order_lock *fsh_order_locks = NULL;
static int32_t fsh_order_count = 0, fsh_order_capacity = 0;
// Maps each static creation site string pointer to its class id so fsh_order_locks stays bounded.
typedef struct { const char *made; int32_t id; } fsh_order_site;
static fsh_order_site *fsh_order_sites = NULL;
static int64_t fsh_order_sites_used = 0, fsh_order_sites_size = 0;
// The id of the lock at each currently-held word, set as it is taken and removed on unlock, so a
// thread waiting on a held lock knows which lock it waits on without unbounded table growth.
typedef struct { int32_t *word; int32_t id; } fsh_order_slot;
static fsh_order_slot *fsh_order_words = NULL;
static int64_t fsh_order_used = 0, fsh_order_size = 0;

static _Noreturn void fsh_order_oom(void) {
  fputs("out of memory\n", stderr);
  exit(101);
}

static void *fsh_order_grow(void *p, size_t n) {
  void *q = realloc(p, n);
  if (!q) fsh_order_oom();
  return q;
}

static uint64_t fsh_order_ptr_hash(const void *p) {
  return ((uint64_t)(uintptr_t)p >> 2) * 0x9E3779B97F4A7C15ull;
}

static fsh_order_site *fsh_order_site_find(const char *made) {
  uint64_t mask = (uint64_t)(fsh_order_sites_size - 1);
  uint64_t i = fsh_order_ptr_hash(made) & mask;
  while (fsh_order_sites[i].made && fsh_order_sites[i].made != made) i = (i + 1) & mask;
  return &fsh_order_sites[i];
}

// A lock's class id, from 1; made is its "panicked at" line, or null for one made while compiling.
static int32_t fsh_order_new(const char *made) {
  if (made && fsh_order_sites_size) {
    fsh_order_site *s = fsh_order_site_find(made);
    if (s->made) return s->id;
  }
  if (fsh_order_count == fsh_order_capacity) {
    fsh_order_capacity = fsh_order_capacity ? fsh_order_capacity * 2 : 64;
    fsh_order_locks = fsh_order_grow(fsh_order_locks, (size_t)fsh_order_capacity * sizeof *fsh_order_locks);
  }
  fsh_order_locks[fsh_order_count] = (fsh_order_lock){ made, NULL, 0, 0 };
  int32_t id = ++fsh_order_count;
  if (made) {
    if ((fsh_order_sites_used + 1) * 2 > fsh_order_sites_size) {
      fsh_order_site *old = fsh_order_sites;
      int64_t size = fsh_order_sites_size;
      fsh_order_sites_size = size ? size * 2 : 64;
      fsh_order_sites = calloc((size_t)fsh_order_sites_size, sizeof *fsh_order_sites);
      if (!fsh_order_sites) fsh_order_oom();
      for (int64_t i = 0; i < size; i++) if (old[i].made) *fsh_order_site_find(old[i].made) = old[i];
      free(old);
    }
    fsh_order_site *s = fsh_order_site_find(made);
    s->made = made;
    s->id = id;
    fsh_order_sites_used++;
  }
  return id;
}

// The word a new lock starts with: minus its id.
int32_t fsh_rt_lock_new(const char *made) {
  pthread_mutex_lock(&fsh_order_mutex);
  int32_t id = fsh_order_new(made);
  pthread_mutex_unlock(&fsh_order_mutex);
  return -id;
}

static uint64_t fsh_order_hash(int32_t *word) {
  return fsh_order_ptr_hash(word);
}

static fsh_order_slot *fsh_order_find(int32_t *word) {
  uint64_t i = fsh_order_hash(word) & (uint64_t)(fsh_order_size - 1);
  while (fsh_order_words[i].word && fsh_order_words[i].word != word) i = (i + 1) & (uint64_t)(fsh_order_size - 1);
  return &fsh_order_words[i];
}

static void fsh_order_place(int32_t *word, int32_t id) {
  if ((fsh_order_used + 1) * 2 > fsh_order_size) {
    fsh_order_slot *old = fsh_order_words;
    int64_t size = fsh_order_size;
    fsh_order_size = size ? size * 2 : 256;
    fsh_order_words = calloc((size_t)fsh_order_size, sizeof *fsh_order_words);
    if (!fsh_order_words) fsh_order_oom();
    for (int64_t i = 0; i < size; i++) if (old[i].word) *fsh_order_find(old[i].word) = old[i];
    free(old);
  }
  fsh_order_slot *slot = fsh_order_find(word);
  if (!slot->word) fsh_order_used++;
  slot->word = word;
  slot->id = id;
}

static void fsh_order_unplace(int32_t *word) {
  if (!fsh_order_size) return;
  uint64_t mask = (uint64_t)(fsh_order_size - 1);
  uint64_t i = fsh_order_hash(word) & mask;
  while (fsh_order_words[i].word && fsh_order_words[i].word != word) i = (i + 1) & mask;
  if (!fsh_order_words[i].word) return;
  fsh_order_used--;
  uint64_t j = i;
  for (;;) {
    j = (j + 1) & mask;
    if (!fsh_order_words[j].word) break;
    uint64_t k = fsh_order_hash(fsh_order_words[j].word) & mask;
    if (((i - k) & mask) < ((j - k) & mask)) {
      fsh_order_words[i] = fsh_order_words[j];
      i = j;
    }
  }
  fsh_order_words[i].word = NULL;
  fsh_order_words[i].id = 0;
}

// Where a "panicked at <place>:" line points, as "<place>".
static int fsh_order_place_length(const char *line) {
  return (int)strlen(line) - 12 - 2;
}

// "the lock made at <place>", or how a lock made while compiling is named.
static void fsh_order_name(char **out, size_t *left, int32_t id) {
  const char *made = fsh_order_locks[id - 1].made;
  int n = made ? snprintf(*out, *left, "the lock made at %.*s", fsh_order_place_length(made), made + 12) : snprintf(*out, *left, "a lock made while compiling");
  if (n < 0 || (size_t)n >= *left) n = (int)*left - 1;
  *out += n;
  *left -= (size_t)n;
}

static void fsh_order_text(char **out, size_t *left, const char *text) {
  int n = snprintf(*out, *left, "%s", text);
  if (n < 0 || (size_t)n >= *left) n = (int)*left - 1;
  *out += n;
  *left -= (size_t)n;
}

static void fsh_order_at(char **out, size_t *left, const char *at) {
  int n = at ? snprintf(*out, *left, "%.*s", fsh_order_place_length(at), at + 12) : snprintf(*out, *left, "a place not known");
  if (n < 0 || (size_t)n >= *left) n = (int)*left - 1;
  *out += n;
  *left -= (size_t)n;
}

// Whether the graph already has from -> to.
static int fsh_order_has(int32_t from, int32_t to) {
  fsh_order_lock *l = &fsh_order_locks[from - 1];
  for (int32_t i = 0; i < l->count; i++) if (l->edges[i].to == to) return 1;
  return 0;
}

// A path from -> ... -> to, as the edge each lock on it was reached by, or 0 when there is none.
static int fsh_order_path(int32_t from, int32_t to, const fsh_order_edge **via) {
  int32_t *stack = fsh_order_grow(NULL, (size_t)fsh_order_count * sizeof(int32_t));
  int32_t depth = 0;
  for (int32_t i = 0; i < fsh_order_count; i++) via[i] = NULL;
  static const fsh_order_edge start = { 0, NULL, NULL };
  via[from - 1] = &start;
  stack[depth++] = from;
  int found = 0;
  while (depth > 0 && !found) {
    fsh_order_lock *l = &fsh_order_locks[stack[--depth] - 1];
    for (int32_t i = 0; i < l->count; i++) {
      int32_t next = l->edges[i].to;
      if (via[next - 1]) continue;
      via[next - 1] = &l->edges[i];
      if (next == to) {
        found = 1;
        break;
      }
      stack[depth++] = next;
    }
  }
  free(stack);
  return found;
}

// Panics, taking lock id at at while holding the lock of h, as the path from id to h's lock
// says something took them the other way round.
static _Noreturn void fsh_order_refuse(int32_t id, const char *at, const fsh_order_held *h, const fsh_order_edge **via) {
  // The path, read back from h's lock to id.
  int32_t chain[64];
  int32_t n = 0;
  for (int32_t at_id = h->id; at_id != id && n < 64; ) {
    chain[n++] = at_id;
    const fsh_order_edge *e = via[at_id - 1];
    int32_t back = 0;
    for (int32_t i = 0; i < fsh_order_count && !back; i++) {
      fsh_order_lock *l = &fsh_order_locks[i];
      if (e >= l->edges && e < l->edges + l->count) back = i + 1;
    }
    at_id = back;
  }
  chain[n++] = id;
  size_t size = 4096;
  char *message = fsh_order_grow(NULL, size);
  char *out = message;
  size_t left = size;
  int w = snprintf(out, left, "%s", at ? at : "panicked at a place not known:\n");
  out += w;
  left -= (size_t)w;
  fsh_order_text(&out, &left, "lock order inversion: this takes ");
  fsh_order_name(&out, &left, id);
  fsh_order_text(&out, &left, " while holding ");
  fsh_order_name(&out, &left, h->id);
  fsh_order_text(&out, &left, ", taken at ");
  fsh_order_at(&out, &left, h->at);
  fsh_order_text(&out, &left, ", but before");
  // chain runs from id back up to h's lock reversed: chain[n - 1] is id, chain[0] h's lock.
  for (int32_t i = n - 1; i > 0; i--) {
    const fsh_order_edge *e = via[chain[i - 1] - 1];
    fsh_order_text(&out, &left, i == n - 1 ? " " : ", and ");
    fsh_order_name(&out, &left, chain[i]);
    fsh_order_text(&out, &left, " was held, taken at ");
    fsh_order_at(&out, &left, e->held);
    fsh_order_text(&out, &left, ", while ");
    fsh_order_name(&out, &left, chain[i - 1]);
    fsh_order_text(&out, &left, " was taken at ");
    fsh_order_at(&out, &left, e->taken);
  }
  fsh_order_text(&out, &left, "; two tasks taking them in these orders at once would wait on each other forever, so take them in one order everywhere\n");
  pthread_mutex_unlock(&fsh_order_mutex);
  fsh_rt_panic(message);
}

// Records this thread's held locks as held while lock id is taken at at, under the mutex,
// panicking instead if one of those edges would close a cycle.
static void fsh_order_check(int32_t id, const char *at) {
  const fsh_order_edge **via = NULL;
  for (int32_t i = 0; i < fsh_order_depth; i++) {
    const fsh_order_held *h = &fsh_order_stack[i];
    if (h->id == id || fsh_order_has(h->id, id)) continue;
    // Nothing was ever taken while id was held, so no path leads on from it: true of each new lock,
    // which would otherwise cost a look at every lock ever made.
    if (fsh_order_locks[id - 1].count > 0) {
      if (!via) via = fsh_order_grow(NULL, (size_t)fsh_order_count * sizeof *via);
      if (fsh_order_path(id, h->id, via)) fsh_order_refuse(id, at, h, via);
    }
    fsh_order_lock *l = &fsh_order_locks[h->id - 1];
    if (l->count == l->capacity) {
      l->capacity = l->capacity ? l->capacity * 2 : 4;
      l->edges = fsh_order_grow(l->edges, (size_t)l->capacity * sizeof *l->edges);
    }
    l->edges[l->count++] = (fsh_order_edge){ id, h->at, at };
  }
  free(via);
}

// Takes a Lock's word as fsh_rt_lock does, at at, a "panicked at" line, first checking the
// order it is taken in against every other taking of the program's.
int32_t fsh_rt_lock_at(int32_t *word, const char *at) {
  int32_t me = fsh_me();
  if (fsh_mine(__atomic_load_n(word, __ATOMIC_RELAXED))) return 1;
  fsh_awaited mine = { NULL, me, word, 0 };
  int checked = 0, waits = 0;
  for (int spins = 0;; spins++) {
    int32_t seen = __atomic_load_n(word, __ATOMIC_ACQUIRE);
    if (seen <= 0) {
      if (!checked && waits) {
        fsh_unawait(&mine);
        waits = 0;
      }
      pthread_mutex_lock(&fsh_order_mutex);
      // A word of 0 is given its id by whoever first takes it, here under the mutex.
      int32_t id = seen < 0 ? -seen : fsh_order_new(NULL);
      if (!checked) fsh_order_check(id, at);
      checked = 1;
      pthread_mutex_unlock(&fsh_order_mutex);
      if (__atomic_compare_exchange_n(word, &seen, me, 1, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) {
        if (waits) fsh_unawait(&mine);
        pthread_mutex_lock(&fsh_order_mutex);
        fsh_order_place(word, id);
        pthread_mutex_unlock(&fsh_order_mutex);
        if (fsh_order_depth == fsh_order_room) {
          fsh_order_room = fsh_order_room ? fsh_order_room * 2 : 8;
          fsh_order_stack = fsh_order_grow(fsh_order_stack, (size_t)fsh_order_room * sizeof *fsh_order_stack);
        }
        fsh_order_stack[fsh_order_depth++] = (fsh_order_held){ word, -id, id, at };
        fsh_locks_held++;
        return 0;
      }
      continue;
    }
    if (!checked) {
      // Held by another thread: the lock it waits on is known by its word, so a cycle that
      // would leave both threads waiting is reported rather than waited out.
      if (waits) {
        fsh_unawait(&mine);
        waits = 0;
      }
      pthread_mutex_lock(&fsh_order_mutex);
      fsh_order_slot *slot = fsh_order_size ? fsh_order_find(word) : NULL;
      if (slot && slot->word) {
        fsh_order_check(slot->id, at);
        checked = 1;
      }
      pthread_mutex_unlock(&fsh_order_mutex);
    }
    if (spins >= 64) {
      if (fsh_poison_holder(seen)) {
        if (waits) fsh_unawait(&mine);
        return 2;
      }
      if (!waits) {
        int awaited = fsh_await(&mine);
        if (awaited == 0) return 1;
        if (awaited == 2) continue;
        waits = 1;
      }
      fsh_lock_pause(word, seen, seen, spins);
    }
  }
}

int32_t fsh_rt_lock(int32_t *word) {
  return fsh_rt_lock_at(word, NULL);
}

// Gives the word back what it held while free, its id.
void fsh_rt_unlock(int32_t *word) {
  fsh_locks_held--;
  int32_t free_word = 0;
  for (int32_t i = fsh_order_depth - 1; i >= 0; i--) {
    if (fsh_order_stack[i].word != word) continue;
    free_word = fsh_order_stack[i].free;
    fsh_order_stack[i] = fsh_order_stack[--fsh_order_depth];
    break;
  }
  pthread_mutex_lock(&fsh_order_mutex);
  fsh_order_unplace(word);
  pthread_mutex_unlock(&fsh_order_mutex);
  __atomic_store_n(word, free_word, __ATOMIC_SEQ_CST);
  fsh_lock_wake(word);
}

// 'tryLock' as fsh_rt_lock_at takes it, but only if the word is free now, else 3. A try never
// waits, so its own taking can't close a cycle and isn't checked; what is taken while it is held
// is, as at any taking.
int32_t fsh_rt_try_lock(int32_t *word, const char *at) {
  int32_t me = fsh_me();
  int32_t seen = __atomic_load_n(word, __ATOMIC_ACQUIRE);
  if (seen > 0) return seen != me && fsh_poison_holder(seen) ? 2 : 3;
  if (!__atomic_compare_exchange_n(word, &seen, me, 0, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) return 3;
  pthread_mutex_lock(&fsh_order_mutex);
  int32_t id = seen < 0 ? -seen : fsh_order_new(NULL);
  fsh_order_place(word, id);
  pthread_mutex_unlock(&fsh_order_mutex);
  if (fsh_order_depth == fsh_order_room) {
    fsh_order_room = fsh_order_room ? fsh_order_room * 2 : 8;
    fsh_order_stack = fsh_order_grow(fsh_order_stack, (size_t)fsh_order_room * sizeof *fsh_order_stack);
  }
  fsh_order_stack[fsh_order_depth++] = (fsh_order_held){ word, -id, id, at };
  fsh_locks_held++;
  return 0;
}
#endif

// An RwLock's word: 0 free, n > 0 held by n readers, or minus the token of the thread writing.
// A writer waiting for readers to leave sets FSH_WRITER_WAITING beside their count, and new
// readers wait behind it, so a stream of overlapping reads can't starve an update. A thread
// already reading the same lock still enters, so a read nested in a read never waits on a
// writer that waits on it. The same 1 and 2 as a Lock's: a lock this thread already holds the
// conflicting side of, and a writer that panicked.
#define FSH_WRITER_WAITING 0x40000000

static int fsh_reads(int32_t *word) {
  for (int64_t i = 0; i < fsh_reading_count; i++) if (fsh_reading[i] == word) return 1;
  return 0;
}

int32_t fsh_rt_read_lock(int32_t *word) {
  if (fsh_mine(-__atomic_load_n(word, __ATOMIC_RELAXED))) return 1;
  int nested = fsh_reads(word);
  for (int spins = 0;; spins++) {
    int32_t seen = __atomic_load_n(word, __ATOMIC_RELAXED);
    if (seen >= 0 && (nested || !(seen & FSH_WRITER_WAITING))) {
      if (__atomic_compare_exchange_n(word, &seen, seen + 1, 1, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) break;
    } else if (spins >= 64) {
      if (seen < 0 && fsh_poison_holder(-seen)) return 2;
      fsh_lock_pause(word, seen, seen < 0 ? -seen : 0, spins);
    }
  }
  if (fsh_reading_count == fsh_reading_capacity) {
    fsh_reading_capacity = fsh_reading_capacity ? fsh_reading_capacity * 2 : 8;
    fsh_reading = fsh_xrealloc(fsh_reading, fsh_reading_capacity * sizeof(int32_t *));
  }
  fsh_reading[fsh_reading_count++] = word;
  fsh_locks_held++;
  return 0;
}

// Reads end innermost first: a read's callback can't await, so they never interleave.
void fsh_rt_read_unlock(int32_t *word) {
  fsh_reading_count--;
  fsh_locks_held--;
  __atomic_sub_fetch(word, 1, __ATOMIC_SEQ_CST);
  fsh_lock_wake(word);
}

// Taking the word clears the waiting mark; another waiting writer sets it again on its next try.
int32_t fsh_rt_write_lock(int32_t *word) {
  int32_t me = fsh_me();
  if (fsh_mine(-__atomic_load_n(word, __ATOMIC_RELAXED)) || fsh_reads(word)) return 1;
  for (int spins = 0;; spins++) {
    int32_t seen = __atomic_load_n(word, __ATOMIC_RELAXED);
    if (seen == 0 || seen == FSH_WRITER_WAITING) {
      if (__atomic_compare_exchange_n(word, &seen, -me, 1, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) {
        fsh_locks_held++;
        return 0;
      }
    } else if (seen > 0 && !(seen & FSH_WRITER_WAITING)) {
      __atomic_compare_exchange_n(word, &seen, seen | FSH_WRITER_WAITING, 1, __ATOMIC_RELAXED, __ATOMIC_RELAXED);
    } else if (spins >= 64) {
      if (seen < 0 && fsh_poison_holder(-seen)) return 2;
      fsh_lock_pause(word, seen, seen < 0 ? -seen : 0, spins);
    }
  }
}

// 'tryLock' on an RwLock: its write side only if nobody reads or writes now, else 3.
int32_t fsh_rt_try_write_lock(int32_t *word, const char *at) {
  (void)at;
  int32_t me = fsh_me();
  if (fsh_reads(word)) return 3;
  int32_t seen = __atomic_load_n(word, __ATOMIC_RELAXED);
  if ((seen == 0 || seen == FSH_WRITER_WAITING) && __atomic_compare_exchange_n(word, &seen, -me, 0, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) {
    fsh_locks_held++;
    return 0;
  }
  return seen < 0 && seen != -me && fsh_poison_holder(-seen) ? 2 : 3;
}

// A shared value's block: its count, then a Lock's word and the value. Made with one count.
void *fsh_rt_shared_new(int64_t size) {
  int64_t *block = fsh_rt_alloc(size);
  block[0] = 1;
  *(int32_t *)(block + 1) = 0;
  return block;
}

void fsh_rt_shared_retain(int64_t *block) {
  if (!block) return;
  FSH_OWNED(block, "a shared value was copied through a borrow after it was dropped");
  __atomic_fetch_add(block, 1, __ATOMIC_RELAXED);
}

// Gives up a count: whether it was the last, so the caller drops the value and frees the block.
// A handle moved out of its slot leaves null, which holds no count.
int32_t fsh_rt_shared_release(int64_t *block) {
  if (!block) return 0;
  FSH_OWNED(block, "a shared value was dropped twice");
  return __atomic_sub_fetch(block, 1, __ATOMIC_ACQ_REL) == 0;
}

// An Rc's block: its strong and weak counts, then a Lock's word and the value. One thread owns
// every handle to it, so the counts change without atomics. The strong handles hold one weak
// count between them, so the block outlives the value until the last Weak lets go.
void *fsh_rt_rc_new(int64_t size) {
  int64_t *block = fsh_rt_alloc(size);
  block[0] = 1;
  block[1] = 1;
  *(int32_t *)(block + 2) = 0;
  return block;
}

void fsh_rt_rc_retain(int64_t *block) {
  if (!block) return;
  FSH_OWNED(block, "an Rc was copied through a borrow after it was dropped");
  block[0]++;
}

// Set on the weak count of an Rc a WeakMap or WeakSet holds as a key, so its last strong count
// runs the weak collections' hook. It is cleared then, before the weak count can reach 0.
#define FSH_RC_WATCHED ((int64_t)1 << 62)
static void (*fsh_rc_gone)(uint64_t);

// Marks the block watched, with the hook to run as its last strong count goes. Every weak
// collection gives the same hook.
void fsh_rt_rc_watch(uint64_t block, void (*gone)(uint64_t)) {
  __atomic_store_n(&fsh_rc_gone, gone, __ATOMIC_RELAXED);
  ((int64_t *)(uintptr_t)block)[1] |= FSH_RC_WATCHED;
}

// Whether that was the last strong count, so the caller drops the value, then the weak count. A
// block whose value was dropped lives on for its Weaks, so a strong count already 0 is a drop too
// many. A watched block's entries in weak collections go first, while the value is still there.
int32_t fsh_rt_rc_release(int64_t *block) {
  if (!block) return 0;
  FSH_OWNED(block, "an Rc was dropped twice");
#ifdef FSH_CHECK_OWNERSHIP
  if (block[0] <= 0) fsh_ownership_bug("an Rc was dropped after its last strong count", "");
#endif
  if (--block[0] != 0) return 0;
  if (block[1] & FSH_RC_WATCHED) {
    block[1] &= ~FSH_RC_WATCHED;
    __atomic_load_n(&fsh_rc_gone, __ATOMIC_RELAXED)((uint64_t)(uintptr_t)block);
  }
  return 1;
}

void fsh_rt_weak_retain(int64_t *block) {
  if (!block) return;
  FSH_OWNED(block, "a Weak was copied through a borrow after it was dropped");
  block[1]++;
}

// A Weak made with nothing to reach, or moved out of its slot, is null and holds no count.
void fsh_rt_weak_release(int64_t *block) {
  if (!block) return;
  FSH_OWNED(block, "a Weak was dropped twice");
  if (--block[1] == 0) fsh_rt_free(block);
}

// An Rc's word counts the reads running on its value, or is -1 while an update changes it.
// Reads nest; a read under an update, or an update under either, is refused with 1 or 2, which
// the caller turns into a panic, as RefCell's borrow flag does.
int32_t fsh_rt_rc_read(int32_t *word) {
  if (*word < 0) return 1;
  ++*word;
  return 0;
}

void fsh_rt_rc_read_end(int32_t *word) {
  --*word;
}

int32_t fsh_rt_rc_write(int32_t *word) {
  if (*word != 0) return *word < 0 ? 1 : 2;
  *word = -1;
  return 0;
}

void fsh_rt_rc_write_end(int32_t *word) {
  *word = 0;
}

// The block with a new strong count while its value is alive, or null.
void *fsh_rt_rc_upgrade(int64_t *block) {
  if (!block || block[0] == 0) return 0;
  block[0]++;
  return block;
}

// Waits on a semaphore, a channel or a signal, oldest first, each holding a count on its task. A
// task waits once for each of its futures waiting, which the tag tells apart: the future's frame,
// or for a signal its waiting flag. A semaphore's waiter also has how many slots it waits for.
typedef struct fsh_waiter { fsh_task *task; void *tag; struct fsh_waiter *prev, *next; int64_t need; } fsh_waiter;

// A line of waiters, oldest first, and an index of them by task and tag, so joining it, leaving
// it and taking the oldest each cost the same however long it is.
typedef struct { fsh_waiter *head, *tail; fsh_index index; } fsh_waiters;
#define FSH_NO_WAITERS ((fsh_waiters){ NULL, NULL, { NULL, 0, 0 } })

// Takes a waiter out of the line and frees it, giving its task, whose count passes to the caller.
static fsh_task *fsh_waiter_out(fsh_waiters *w, fsh_waiter *n, fsh_slot *slot) {
  fsh_index_remove(&w->index, slot ? slot : fsh_index_find(&w->index, (uintptr_t)n->task, (uintptr_t)n->tag));
  if (n->prev) n->prev->next = n->next;
  else w->head = n->next;
  if (n->next) n->next->prev = n->prev;
  else w->tail = n->prev;
  fsh_task *t = n->task;
  fsh_rt_free(n);
  return t;
}

// A future already waiting stays where it is: a wake it didn't wait for, from a timer, an abort
// or another future of its task, polls it again, and a second place in line would swallow a wake
// meant for the next.
static void fsh_wait_on(fsh_waiters *w, fsh_task *t, void *tag) {
  if (fsh_index_find(&w->index, (uintptr_t)t, (uintptr_t)tag)) return;
  fsh_waiter *n = fsh_rt_alloc(sizeof(fsh_waiter));
  *n = (fsh_waiter){ t, tag, w->tail, NULL, 0 };
  if (w->tail) w->tail->next = n;
  else w->head = n;
  w->tail = n;
  fsh_index_put(&w->index, (uintptr_t)t, (uintptr_t)tag, n);
  __atomic_fetch_add(&t->refs, 1, __ATOMIC_RELAXED);
}

// The oldest waiter's task, taken off the list, for the caller to wake once its lock is released.
static fsh_task *fsh_next_waiter(fsh_waiters *w) {
  return w->head ? fsh_waiter_out(w, w->head, NULL) : NULL;
}

static void fsh_wake_waiter(fsh_task *t) {
  if (!t) return;
  fsh_rt_wake(t);
  fsh_task_release(t);
}

// Takes a future's wait off a list, for the caller to release its task once its lock is
// released; NULL when it isn't there, as when a wake already took it off.
static fsh_task *fsh_unwait(fsh_waiters *w, fsh_task *t, void *tag) {
  fsh_slot *slot = fsh_index_find(&w->index, (uintptr_t)t, (uintptr_t)tag);
  return slot ? fsh_waiter_out(w, slot->value, slot) : NULL;
}

// The whole line, taken out under the lock and left empty, for fsh_waiters_wake to wake or
// release once the lock is let go.
static fsh_waiter *fsh_waiters_take(fsh_waiters *w) {
  fsh_waiter *line = w->head;
  fsh_index_free(&w->index);
  *w = FSH_NO_WAITERS;
  return line;
}

static void fsh_waiters_wake(fsh_waiter *line, int32_t wake) {
  while (line) {
    fsh_waiter *next = line->next;
    if (wake) fsh_wake_waiter(line->task);
    else fsh_task_release(line->task);
    fsh_rt_free(line);
    line = next;
  }
}

static void fsh_waiters_free(fsh_waiters *w) {
  fsh_waiters_wake(fsh_waiters_take(w), 0);
}

// A semaphore's block: its count, its lock, the slots free, and the tasks waiting for one.
typedef struct { int64_t count; pthread_mutex_t lock; int64_t permits; fsh_waiters waiting; } fsh_semaphore;

fsh_semaphore *fsh_rt_semaphore_new(int64_t permits) {
  fsh_semaphore *s = fsh_rt_alloc(sizeof(fsh_semaphore));
  s->count = 1;
  pthread_mutex_init(&s->lock, NULL);
  s->permits = permits;
  s->waiting = FSH_NO_WAITERS;
  return s;
}

// Another count on a semaphore's or a channel's block, both of which start with theirs.
void fsh_rt_block_retain(int64_t *block) {
  if (block) __atomic_fetch_add(block, 1, __ATOMIC_RELAXED);
}

// The temporaries a match's subject or an awaited call was made from, kept across pauses: a count, the function
// dropping them, NULL until all are made, then the temporaries.
typedef struct {
  int64_t count;
  void (*drop)(void *);
} fsh_temporaries;

void fsh_rt_held_release(fsh_temporaries *h) {
  if (!h || __atomic_sub_fetch(&h->count, 1, __ATOMIC_ACQ_REL) > 0) return;
  if (h->drop) h->drop(h);
  fsh_rt_free(h);
}

void fsh_rt_semaphore_release(fsh_semaphore *s) {
  if (!s || __atomic_sub_fetch(&s->count, 1, __ATOMIC_ACQ_REL) > 0) return;
  fsh_waiters_free(&s->waiting);
  pthread_mutex_destroy(&s->lock);
  fsh_rt_free(s);
}

int64_t fsh_rt_semaphore_available(fsh_semaphore *s) {
  pthread_mutex_lock(&s->lock);
  int64_t free = s->permits;
  pthread_mutex_unlock(&s->lock);
  return free;
}

// A Permit's block: its own count, so copies the compiler makes share its slots, its semaphore,
// on which it holds a count, and how many slots it holds.
typedef struct { int64_t count; fsh_semaphore *semaphore; int64_t slots; } fsh_permit;

// With the lock held: takes off the line, oldest first, each waiter the free slots cover, counting
// what each waits for against them and passing over one they don't, for fsh_semaphore_wake to
// wake once the lock is released. A waiter that asks for more than is free lets those behind it
// that fit go first, so no slot sits free while a waiter it covers sleeps.
static fsh_task **fsh_semaphore_due(fsh_semaphore *s) {
  int64_t left = s->permits, n = 0;
  for (fsh_waiter *w = s->waiting.head; w && left > 0; w = w->next) {
    if (w->need <= left) {
      left -= w->need;
      n++;
    }
  }
  if (n == 0) return NULL;
  fsh_task **due = fsh_rt_alloc((n + 1) * sizeof *due);
  left = s->permits;
  n = 0;
  for (fsh_waiter *w = s->waiting.head, *next; w && left > 0; w = next) {
    next = w->next;
    if (w->need <= left) {
      left -= w->need;
      due[n++] = fsh_waiter_out(&s->waiting, w, NULL);
    }
  }
  due[n] = NULL;
  return due;
}

static void fsh_semaphore_wake(fsh_task **due) {
  if (!due) return;
  for (fsh_task **t = due; *t; t++) fsh_wake_waiter(*t);
  fsh_rt_free(due);
}

// Polls 'acquire()' and 'acquireMany(slots)': takes the slots together, giving a new Permit
// through out, or waits.
int32_t fsh_rt_semaphore_acquire(fsh_semaphore *s, int64_t slots, fsh_task *task, fsh_permit **out, void *tag) {
  pthread_mutex_lock(&s->lock);
  int32_t taken = s->permits >= slots;
  // One taking its slots while still in line, woken for another of its task's futures, leaves the
  // line, so a later wake goes to a waiter still there.
  fsh_task *mine = taken ? fsh_unwait(&s->waiting, task, tag) : NULL;
  fsh_task **due = NULL;
  if (taken) s->permits -= slots;
  else {
    fsh_wait_on(&s->waiting, task, tag);
    fsh_slot *slot = fsh_index_find(&s->waiting.index, (uintptr_t)task, (uintptr_t)tag);
    if (slot) ((fsh_waiter *)slot->value)->need = slots;
    // Woken for slots another took first, it passes the wake on to waiters the free slots cover.
    due = fsh_semaphore_due(s);
  }
  pthread_mutex_unlock(&s->lock);
  if (mine) fsh_task_release(mine);
  fsh_semaphore_wake(due);
  if (!taken) {
    fsh_task_wait(task, "semaphore", 0);
    return 0;
  }
  fsh_rt_block_retain(&s->count);
  fsh_permit *p = fsh_rt_alloc(sizeof(fsh_permit));
  p->count = 1;
  p->semaphore = s;
  p->slots = slots;
  *out = p;
  return 1;
}

// 'tryAcquire()': a new Permit of one slot if one is free now, or NULL.
fsh_permit *fsh_rt_semaphore_try_acquire(fsh_semaphore *s) {
  pthread_mutex_lock(&s->lock);
  int32_t taken = s->permits >= 1;
  if (taken) s->permits--;
  pthread_mutex_unlock(&s->lock);
  if (!taken) return NULL;
  fsh_rt_block_retain(&s->count);
  fsh_permit *p = fsh_rt_alloc(sizeof(fsh_permit));
  p->count = 1;
  p->semaphore = s;
  p->slots = 1;
  return p;
}

// An aborted 'acquire' leaves the waiters. One a release already woke passes that wake on, so
// the slots it would have taken aren't left with nobody coming for them.
void fsh_rt_semaphore_leave(fsh_semaphore *s, fsh_task *task, void *tag) {
  pthread_mutex_lock(&s->lock);
  fsh_task *mine = fsh_unwait(&s->waiting, task, tag);
  fsh_task **due = !mine ? fsh_semaphore_due(s) : NULL;
  pthread_mutex_unlock(&s->lock);
  if (mine) fsh_task_release(mine);
  fsh_semaphore_wake(due);
}

// 'addPermits(slots)': more slots, waking the waiters they cover.
void fsh_rt_semaphore_add(fsh_semaphore *s, int64_t slots) {
  pthread_mutex_lock(&s->lock);
  s->permits += slots;
  fsh_task **due = fsh_semaphore_due(s);
  pthread_mutex_unlock(&s->lock);
  fsh_semaphore_wake(due);
}

// Drops a count on a Permit; the last gives its slots back, waking the waiters they cover.
void fsh_rt_permit_drop(fsh_permit *p) {
  if (!p || __atomic_sub_fetch(&p->count, 1, __ATOMIC_ACQ_REL) > 0) return;
  fsh_semaphore *s = p->semaphore;
  int64_t slots = p->slots;
  fsh_rt_free(p);
  fsh_rt_semaphore_add(s, slots);
  fsh_rt_semaphore_release(s);
}

// A channel's block: its count, its lock, a ring of up to capacity values of size bytes each,
// whether it is closed or unbounded, the function dropping a value it still holds, and the tasks
// waiting to send and to receive. An unbounded channel's ring doubles when a send finds it full.
typedef struct {
  int64_t count;
  pthread_mutex_t lock;
  int64_t capacity, size, head, length;
  int32_t closed, unbounded;
  char *ring;
  void (*drop)(void *);
  fsh_waiters senders, receivers;
} fsh_channel;

// A capacity of 0 makes an unbounded channel.
fsh_channel *fsh_rt_channel_new(int64_t capacity, int64_t size, void (*drop)(void *)) {
  fsh_channel *c = fsh_rt_alloc(sizeof(fsh_channel));
  c->count = 1;
  pthread_mutex_init(&c->lock, NULL);
  c->unbounded = capacity == 0;
  if (c->unbounded) capacity = 16;
  c->capacity = capacity;
  c->size = size;
  c->head = c->length = 0;
  c->closed = 0;
  c->ring = fsh_rt_alloc(capacity * (size > 0 ? size : 1));
  c->drop = drop;
  c->senders = c->receivers = FSH_NO_WAITERS;
  return c;
}

// A channel's 'length' (0), 'capacity' (1) or 'isClosed' (2). The length is a snapshot: other
// tasks may send or receive before the caller uses it. An unbounded channel's capacity is 0, as it
// was made with; its ring's size is the runtime's business.
int64_t fsh_rt_channel_inspect(fsh_channel *c, int32_t what) {
  if (what == 1) return c->unbounded ? 0 : c->capacity;
  pthread_mutex_lock(&c->lock);
  int64_t got = what == 0 ? c->length : c->closed;
  pthread_mutex_unlock(&c->lock);
  return got;
}

// Whether the ring has room for one more value, doubling an unbounded channel's when it is full,
// its values moved to the front in order. Called under the channel's lock.
static int fsh_channel_room(fsh_channel *c) {
  if (c->length < c->capacity) return 1;
  if (!c->unbounded) return 0;
  int64_t width = c->size > 0 ? c->size : 1;
  if (c->capacity > INT64_MAX / 2 / width) fsh_rt_panic("capacity overflow\n");
  char *ring = fsh_rt_alloc(c->capacity * 2 * width);
  for (int64_t i = 0; i < c->length; i++) memcpy(ring + i * c->size, c->ring + (c->head + i) % c->capacity * c->size, c->size);
  fsh_rt_free(c->ring);
  c->ring = ring;
  c->head = 0;
  c->capacity *= 2;
  return 1;
}

void fsh_rt_channel_release(fsh_channel *c) {
  if (!c || __atomic_sub_fetch(&c->count, 1, __ATOMIC_ACQ_REL) > 0) return;
  for (int64_t i = 0; i < c->length; i++) c->drop(c->ring + (c->head + i) % c->capacity * c->size);
  fsh_rt_free(c->ring);
  fsh_waiters_free(&c->senders);
  fsh_waiters_free(&c->receivers);
  pthread_mutex_destroy(&c->lock);
  fsh_rt_free(c);
}

// Polls 'send(v)': moves the value in, leaving its slot empty, and wakes a receiver; or waits
// while the ring is full. 3 when the channel is closed, for the caller's panic.
int32_t fsh_rt_channel_send(fsh_channel *c, void *value, fsh_task *task, void *tag) {
  pthread_mutex_lock(&c->lock);
  if (c->closed) {
    pthread_mutex_unlock(&c->lock);
    return 3;
  }
  if (!fsh_channel_room(c)) {
    fsh_wait_on(&c->senders, task, tag);
    pthread_mutex_unlock(&c->lock);
    fsh_task_wait(task, "channel.send", 0);
    return 0;
  }
  memcpy(c->ring + (c->head + c->length) % c->capacity * c->size, value, c->size);
  memset(value, 0, c->size);
  c->length++;
  // A send done while still in line leaves it, as an acquire does.
  fsh_task *mine = fsh_unwait(&c->senders, task, tag);
  fsh_task *next = fsh_next_waiter(&c->receivers);
  pthread_mutex_unlock(&c->lock);
  if (mine) fsh_task_release(mine);
  fsh_wake_waiter(next);
  return 1;
}

// Polls 'receive()': moves the oldest value out and wakes a sender, gives 2 with nothing once
// the channel is closed and empty, or waits.
int32_t fsh_rt_channel_receive(fsh_channel *c, void *out, fsh_task *task, void *tag) {
  pthread_mutex_lock(&c->lock);
  if (c->length == 0) {
    int32_t closed = c->closed;
    if (closed) memset(out, 0, c->size);
    else fsh_wait_on(&c->receivers, task, tag);
    pthread_mutex_unlock(&c->lock);
    if (!closed) fsh_task_wait(task, "channel.receive", 0);
    return closed ? 2 : 0;
  }
  memcpy(out, c->ring + c->head * c->size, c->size);
  c->head = (c->head + 1) % c->capacity;
  c->length--;
  // A receive done while still in line leaves it, as an acquire does.
  fsh_task *mine = fsh_unwait(&c->receivers, task, tag);
  fsh_task *next = fsh_next_waiter(&c->senders);
  pthread_mutex_unlock(&c->lock);
  if (mine) fsh_task_release(mine);
  fsh_wake_waiter(next);
  return 1;
}

// 'trySend(v)': moves the value in and wakes a receiver, as a send does, giving 1; or leaves it
// where it is, giving 0, while the ring is full or the channel is closed.
int32_t fsh_rt_channel_try_send(fsh_channel *c, void *value) {
  pthread_mutex_lock(&c->lock);
  if (c->closed || !fsh_channel_room(c)) {
    pthread_mutex_unlock(&c->lock);
    return 0;
  }
  memcpy(c->ring + (c->head + c->length) % c->capacity * c->size, value, c->size);
  c->length++;
  fsh_task *next = fsh_next_waiter(&c->receivers);
  pthread_mutex_unlock(&c->lock);
  fsh_wake_waiter(next);
  return 1;
}

// 'tryReceive()': moves the oldest value out and wakes a sender, giving 1, or 0 when it holds none.
int32_t fsh_rt_channel_try_receive(fsh_channel *c, void *out) {
  pthread_mutex_lock(&c->lock);
  if (c->length == 0) {
    pthread_mutex_unlock(&c->lock);
    return 0;
  }
  memcpy(out, c->ring + c->head * c->size, c->size);
  c->head = (c->head + 1) % c->capacity;
  c->length--;
  fsh_task *next = fsh_next_waiter(&c->senders);
  pthread_mutex_unlock(&c->lock);
  fsh_wake_waiter(next);
  return 1;
}

// An aborted 'send' or 'receive' leaves the waiters, passing on a wake it already took.
void fsh_rt_channel_leave(fsh_channel *c, fsh_task *task, void *tag) {
  pthread_mutex_lock(&c->lock);
  fsh_task *mine = fsh_unwait(&c->receivers, task, tag);
  if (!mine) mine = fsh_unwait(&c->senders, task, tag);
  fsh_task *receiver = !mine && c->length > 0 ? fsh_next_waiter(&c->receivers) : NULL;
  fsh_task *sender = !mine && c->length < c->capacity ? fsh_next_waiter(&c->senders) : NULL;
  pthread_mutex_unlock(&c->lock);
  if (mine) fsh_task_release(mine);
  fsh_wake_waiter(receiver);
  fsh_wake_waiter(sender);
}

// A promise's resolve or reject: moves the value in and closes the channel, waking its receiver,
// unless an earlier settle closed it; 0 then, leaving the value for the caller to drop.
int32_t fsh_rt_channel_settle(fsh_channel *c, void *value) {
  pthread_mutex_lock(&c->lock);
  if (c->closed || c->length == c->capacity) {
    pthread_mutex_unlock(&c->lock);
    return 0;
  }
  memcpy(c->ring + (c->head + c->length) % c->capacity * c->size, value, c->size);
  c->length++;
  c->closed = 1;
  fsh_waiter *receivers = fsh_waiters_take(&c->receivers);
  pthread_mutex_unlock(&c->lock);
  fsh_waiters_wake(receivers, 1);
  return 1;
}

// Closes a channel: what it holds can still be received, and every task waiting is woken to
// see it closed.
void fsh_rt_channel_close(fsh_channel *c) {
  pthread_mutex_lock(&c->lock);
  c->closed = 1;
  fsh_waiter *senders = fsh_waiters_take(&c->senders), *receivers = fsh_waiters_take(&c->receivers);
  pthread_mutex_unlock(&c->lock);
  fsh_waiters_wake(senders, 1);
  fsh_waiters_wake(receivers, 1);
}

// An abort signal's block, shared by its controller and every signal handle: its count, its lock,
// whether it has aborted, and the tasks waiting on it to. An 'AbortSignal.any' signal also holds a
// count on each of its sources, and each source lists it, uncounted, among the dependents its
// abort aborts: a dependent leaves those lists when it is freed, so a long-lived source doesn't
// keep every signal ever combined with it. A dependent knows its place in each source's list,
// under that source's lock, so leaving it is a swap with the last.
struct fsh_signal;
typedef struct { struct fsh_signal *signal; int64_t source; } fsh_dep;
typedef struct { void *block; void **vtable; int32_t handler; } fsh_listener;
typedef struct fsh_signal {
  int64_t count; pthread_mutex_t lock; int32_t aborted; fsh_waiters waiting;
  fsh_dep *deps; int64_t ndeps, capdeps; struct fsh_signal **sources; int64_t *places; int64_t nsources;
  // Why it aborted, as abort(reason) gave it or a source passed it on: NULL for the default.
  fsh_str *reason;
  // The callables addEventListener and onabort gave it, each run once as it aborts; at most one is
  // the onabort handler.
  fsh_listener *listeners; int64_t nlisteners, caplisteners;
  // Whether 'AbortSignal.timeout' made it, and then its timer's place in the heap, kept under the
  // timers' lock.
  int32_t timed; int64_t timer;
} fsh_signal;

fsh_signal *fsh_rt_signal_new(void) {
  fsh_signal *s = fsh_rt_alloc(sizeof(fsh_signal));
  s->count = 1;
  pthread_mutex_init(&s->lock, NULL);
  s->aborted = 0;
  s->waiting = FSH_NO_WAITERS;
  s->deps = NULL;
  s->sources = NULL;
  s->places = NULL;
  s->ndeps = s->capdeps = s->nsources = 0;
  s->reason = NULL;
  s->listeners = NULL;
  s->nlisteners = s->caplisteners = 0;
  s->timed = 0;
  s->timer = -1;
  return s;
}

