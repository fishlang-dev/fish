// Largest group first: by count, then bytes, then where.
static int fsh_by_size(const void *x, const void *y) {
  const fsh_leak *a = x, *b = y;
  if (a->count != b->count) return a->count > b->count ? -1 : 1;
  if (a->bytes != b->bytes) return a->bytes > b->bytes ? -1 : 1;
  int c = fsh_site_order(a->site, b->site);
  return c ? c : fsh_text_order(a->name, b->name);
}

// Every block still live, grouped by site, after anything the program printed.
static void fsh_leak_report(void) {
  pthread_mutex_lock(&fsh_blocks_lock);
  int64_t n = 0, total = 0;
  for (fsh_block *b = fsh_blocks.next; b != &fsh_blocks; b = b->next) n++;
  fsh_leak *all = malloc((n ? n : 1) * sizeof(fsh_leak));
  if (!all) abort();
  n = 0;
  for (fsh_block *b = fsh_blocks.next; b != &fsh_blocks; b = b->next) {
    all[n++] = (fsh_leak){ b->site, b->name, 1, b->size };
    total += b->size;
  }
  pthread_mutex_unlock(&fsh_blocks_lock);
  qsort(all, n, sizeof(fsh_leak), fsh_by_site);
  int64_t groups = 0;
  for (int64_t i = 0; i < n; i++) {
    if (groups > 0 && fsh_by_site(&all[groups - 1], &all[i]) == 0) {
      all[groups - 1].count++;
      all[groups - 1].bytes += all[i].bytes;
    } else all[groups++] = all[i];
  }
  qsort(all, groups, sizeof(fsh_leak), fsh_by_size);
  fflush(NULL);
  fprintf(stderr, "fish: leaked %lld allocation%s (%lld byte%s)\n", (long long)n, n == 1 ? "" : "s", (long long)total, total == 1 ? "" : "s");
  for (int64_t i = 0; i < groups; i++) {
    fsh_leak *g = &all[i];
    fprintf(stderr, "  %lld allocation%s, %lld byte%s, ", (long long)g->count, g->count == 1 ? "" : "s", (long long)g->bytes, g->bytes == 1 ? "" : "s");
    if (!g->name) fputs("at <runtime>\n", stderr);
    else if (g->site) fprintf(stderr, "at %s in %s\n", g->site, g->name);
    else fprintf(stderr, "in %s\n", g->name);
  }
  free(all);
}
#endif

#ifdef FSH_COPY_SITES
// What each place copied, a place met twice, as a name kept in two units is, summed as one.
static void fsh_copy_report(void) {
  pthread_mutex_lock(&fsh_copies_lock);
  fsh_copy *all = malloc(FSH_COPIES * sizeof(fsh_copy));
  if (!all) abort();
  int64_t n = 0, count = 0, bytes = 0;
  for (int64_t i = 0; i < FSH_COPIES; i++) if (fsh_copies[i].used) all[n++] = fsh_copies[i];
  pthread_mutex_unlock(&fsh_copies_lock);
  qsort(all, n, sizeof(fsh_copy), fsh_copy_by_site);
  int64_t groups = 0;
  for (int64_t i = 0; i < n; i++) {
    count += all[i].count;
    bytes += all[i].bytes;
    if (groups > 0 && fsh_copy_by_site(&all[groups - 1], &all[i]) == 0) {
      all[groups - 1].count += all[i].count;
      all[groups - 1].bytes += all[i].bytes;
      all[groups - 1].cloned += all[i].cloned;
    } else all[groups++] = all[i];
  }
  fflush(NULL);
  fprintf(stderr, "fish: copied %lld times (%lld bytes)\n", (long long)count, (long long)bytes);
  for (int64_t i = 0; i < groups; i++) {
    fsh_copy *g = &all[i];
    fprintf(stderr, "  %lld copies, %lld bytes, %lld cloned, ", (long long)g->count, (long long)g->bytes, (long long)g->cloned);
    if (!g->name) fputs("at <runtime>\n", stderr);
    else if (g->site) fprintf(stderr, "at %s in %s\n", g->site, g->name);
    else fprintf(stderr, "in %s\n", g->name);
  }
  free(all);
}
#endif

#ifdef FSH_HEAP_PROFILE
// The heap profiler: about one allocation in each 512 KiB allocated is sampled, by a countdown of
// bytes each thread draws from an exponential distribution, as Go's and tcmalloc's are, so a
// sample stands for 1 / (1 - e^(-size / 512 KiB)) allocations of its size. A sample charges the
// program's frames at that moment to a stack; its free takes back the live share. SIGUSR1 and the
// program's exit each write the profile, in pprof's format, to heap.<pid>.<n>.pb, or to the path
// FISH_HEAP_PROFILE names with .<n> added.
#define FSH_HEAP_RATE 524288.0
#define FSH_HEAP_DEPTH 64

typedef struct {
  int32_t depth;
  const char *names[FSH_HEAP_DEPTH];
  const char *sites[FSH_HEAP_DEPTH];
  uint64_t hash;
  double alloc_n, alloc_b, live_n, live_b;
} fsh_heap_stack;

static pthread_mutex_t fsh_heap_lock = PTHREAD_MUTEX_INITIALIZER;
static fsh_heap_stack *fsh_heap_stacks = NULL;
static int64_t fsh_heap_count = 0, fsh_heap_cap = 0;
// Open addressing over the stacks by hash: each slot holds a stack's index + 1.
static int64_t *fsh_heap_index = NULL;
static int64_t fsh_heap_slots = 0;
static _Thread_local double fsh_heap_left = -1;
static _Thread_local uint64_t fsh_heap_seed = 0;
static int32_t fsh_heap_snapshots = 0;

static double fsh_heap_draw(void) {
  if (fsh_heap_seed == 0) fsh_heap_seed = ((uint64_t)(uintptr_t)&fsh_heap_seed) ^ ((uint64_t)time(NULL) << 20) ^ 0x9E3779B97F4A7C15ULL;
  fsh_heap_seed ^= fsh_heap_seed << 13;
  fsh_heap_seed ^= fsh_heap_seed >> 7;
  fsh_heap_seed ^= fsh_heap_seed << 17;
  double u = ((double)(fsh_heap_seed >> 11) + 1.0) / 9007199254740993.0;
  return -log(u) * FSH_HEAP_RATE;
}

static double fsh_heap_scale(int64_t size) {
  double p = 1.0 - exp(-(double)size / FSH_HEAP_RATE);
  return p > 0 ? 1.0 / p : 1.0;
}

static void fsh_heap_grow(void) {
  int64_t slots = fsh_heap_slots ? fsh_heap_slots * 2 : 1024;
  int64_t *index = calloc((size_t)slots, sizeof(int64_t));
  if (!index) return;
  for (int64_t i = 0; i < fsh_heap_count; i++) {
    int64_t at = (int64_t)(fsh_heap_stacks[i].hash & (uint64_t)(slots - 1));
    while (index[at]) at = (at + 1) & (slots - 1);
    index[at] = i + 1;
  }
  free(fsh_heap_index);
  fsh_heap_index = index;
  fsh_heap_slots = slots;
}

// The stack the frames running now are, made if it's new; -1 when there's no room.
static int64_t fsh_heap_stack_now(void) {
  fsh_heap_stack s;
  s.depth = 0;
  s.hash = 1469598103934665603ULL;
  for (fsh_frame *f = fsh_rt_frames; f && s.depth < FSH_HEAP_DEPTH; f = f->prev) {
    s.names[s.depth] = f->name;
    s.sites[s.depth] = f->site;
    s.hash = (s.hash ^ (uint64_t)(uintptr_t)f->name) * 1099511628211ULL;
    s.hash = (s.hash ^ (uint64_t)(uintptr_t)f->site) * 1099511628211ULL;
    s.depth++;
  }
  if (fsh_heap_count * 2 >= fsh_heap_slots) fsh_heap_grow();
  if (!fsh_heap_slots) return -1;
  int64_t at = (int64_t)(s.hash & (uint64_t)(fsh_heap_slots - 1));
  while (fsh_heap_index[at]) {
    fsh_heap_stack *o = &fsh_heap_stacks[fsh_heap_index[at] - 1];
    if (o->hash == s.hash && o->depth == s.depth && memcmp(o->names, s.names, sizeof(char *) * s.depth) == 0 && memcmp(o->sites, s.sites, sizeof(char *) * s.depth) == 0) return fsh_heap_index[at] - 1;
    at = (at + 1) & (fsh_heap_slots - 1);
  }
  if (fsh_heap_count == fsh_heap_cap) {
    int64_t cap = fsh_heap_cap ? fsh_heap_cap * 2 : 256;
    fsh_heap_stack *grown = realloc(fsh_heap_stacks, (size_t)cap * sizeof *grown);
    if (!grown) return -1;
    fsh_heap_stacks = grown;
    fsh_heap_cap = cap;
  }
  s.alloc_n = s.alloc_b = s.live_n = s.live_b = 0;
  fsh_heap_stacks[fsh_heap_count] = s;
  fsh_heap_index[at] = fsh_heap_count + 1;
  return fsh_heap_count++;
}

static void fsh_heap_alloc(fsh_hblock *h) {
  h->stack = 0;
  if (fsh_heap_left < 0) fsh_heap_left = fsh_heap_draw();
  fsh_heap_left -= (double)h->size;
  if (fsh_heap_left >= 0) return;
  fsh_heap_left = fsh_heap_draw();
  double scale = fsh_heap_scale(h->size);
  pthread_mutex_lock(&fsh_heap_lock);
  int64_t i = fsh_heap_stack_now();
  if (i >= 0) {
    fsh_heap_stack *s = &fsh_heap_stacks[i];
    s->alloc_n += scale;
    s->alloc_b += scale * (double)h->size;
    s->live_n += scale;
    s->live_b += scale * (double)h->size;
    h->stack = i + 1;
  }
  pthread_mutex_unlock(&fsh_heap_lock);
}

static void fsh_heap_free(fsh_hblock *h) {
  double scale = fsh_heap_scale(h->size);
  pthread_mutex_lock(&fsh_heap_lock);
  fsh_heap_stack *s = &fsh_heap_stacks[h->stack - 1];
  s->live_n -= scale;
  s->live_b -= scale * (double)h->size;
  pthread_mutex_unlock(&fsh_heap_lock);
}

#endif

// pprof's protobuf, written by hand: varints, and messages built into buffers of their own so
// their lengths are known before they are written. The heap profiler and the CPU profiler's served
// profiles both write it.
#if defined(FSH_HEAP_PROFILE) || defined(FSH_PROFILE)
typedef struct { uint8_t *data; size_t length, capacity; } fsh_pb;

static void fsh_pb_bytes(fsh_pb *b, const void *data, size_t n) {
  if (n == 0) return;
  if (b->length + n > b->capacity) {
    size_t cap = b->capacity ? b->capacity : 256;
    while (cap < b->length + n) cap *= 2;
    uint8_t *grown = realloc(b->data, cap);
    if (!grown) return;
    b->data = grown;
    b->capacity = cap;
  }
  memcpy(b->data + b->length, data, n);
  b->length += n;
}

static void fsh_pb_varint(fsh_pb *b, uint64_t v) {
  uint8_t out[10];
  size_t n = 0;
  do {
    out[n] = (uint8_t)(v & 0x7F);
    v >>= 7;
    if (v) out[n] |= 0x80;
    n++;
  } while (v);
  fsh_pb_bytes(b, out, n);
}

static void fsh_pb_int(fsh_pb *b, int field, uint64_t v) {
  fsh_pb_varint(b, (uint64_t)field << 3);
  fsh_pb_varint(b, v);
}

static void fsh_pb_sub(fsh_pb *b, int field, fsh_pb *inner) {
  fsh_pb_varint(b, ((uint64_t)field << 3) | 2);
  fsh_pb_varint(b, inner->length);
  fsh_pb_bytes(b, inner->data, inner->length);
  inner->length = 0;
}

// The string table, deduplicated by a linear scan.
// ponytail: linear lookups; a hash would matter only for profiles with tens of thousands of names.
typedef struct { const char **items; int64_t count, capacity; } fsh_pb_strings;

static int64_t fsh_pb_string(fsh_pb_strings *t, const char *s, size_t n) {
  for (int64_t i = 0; i < t->count; i++) if (strlen(t->items[i]) == n && memcmp(t->items[i], s, n) == 0) return i;
  if (t->count == t->capacity) {
    int64_t cap = t->capacity ? t->capacity * 2 : 64;
    const char **grown = realloc(t->items, (size_t)cap * sizeof(char *));
    if (!grown) return 0;
    t->items = grown;
    t->capacity = cap;
  }
  char *copy = malloc(n + 1);
  if (!copy) return 0;
  memcpy(copy, s, n);
  copy[n] = 0;
  t->items[t->count] = copy;
  return t->count++;
}

// Writes the string table as the profile's field 6, freeing it.
static void fsh_pb_strings_write(fsh_pb *out, fsh_pb_strings *strings) {
  for (int64_t i = 0; i < strings->count; i++) {
    size_t length = strlen(strings->items[i]);
    fsh_pb_varint(out, (6 << 3) | 2);
    fsh_pb_varint(out, length);
    fsh_pb_bytes(out, strings->items[i], length);
    free((void *)strings->items[i]);
  }
  free(strings->items);
}

// Copies a served profile out, as std:pprof reads it into its bytes, and frees it.
void fsh_rt_pprof_take(fsh_pb *b, uint8_t *out) {
  if (b->length > 0) memcpy(out, b->data, b->length);
  free(b->data);
  free(b);
}
#else
void fsh_rt_pprof_take(void *b, uint8_t *out) {
  (void)b;
  (void)out;
}
#endif

#ifdef FSH_HEAP_PROFILE

// A frame's site, "file:line:col", split into its file and line; a frame with none is line 0.
static void fsh_heap_site(const char *site, const char **file, size_t *file_length, int64_t *line) {
  *file = "";
  *file_length = 0;
  *line = 0;
  if (!site) return;
  const char *col = strrchr(site, ':');
  const char *at = col;
  while (at && at > site && at[-1] != ':') at--;
  if (!col || at == site) {
    *file = site;
    *file_length = strlen(site);
    return;
  }
  *file = site;
  *file_length = (size_t)(at - 1 - site);
  *line = atoll(at);
}

// The profile as it stands, with the bytes live and the stacks it holds.
static void fsh_heap_encode(fsh_pb *out_, double *total_, int64_t *stacks_) {
  fsh_pb out = { 0 }, msg = { 0 }, inner = { 0 }, line = { 0 };
  pthread_mutex_lock(&fsh_heap_lock);
  fsh_pb_strings strings = { 0 };
  fsh_pb_string(&strings, "", 0);
  const char *types[4][2] = { { "alloc_objects", "count" }, { "alloc_space", "bytes" }, { "inuse_objects", "count" }, { "inuse_space", "bytes" } };
  for (int i = 0; i < 4; i++) {
    fsh_pb_int(&msg, 1, (uint64_t)fsh_pb_string(&strings, types[i][0], strlen(types[i][0])));
    fsh_pb_int(&msg, 2, (uint64_t)fsh_pb_string(&strings, types[i][1], strlen(types[i][1])));
    fsh_pb_sub(&out, 1, &msg);
  }
  // A location and a function for each frame of each stack: their ids are the frame's place
  // across the stacks, so nothing needs deduplicating but the strings.
  uint64_t next = 1;
  double total = 0;
  for (int64_t i = 0; i < fsh_heap_count; i++) {
    fsh_heap_stack *s = &fsh_heap_stacks[i];
    uint64_t first = next;
    for (int32_t d = 0; d < s->depth; d++, next++) {
      const char *file;
      size_t file_length;
      int64_t at;
      fsh_heap_site(s->sites[d], &file, &file_length, &at);
      const char *name = s->names[d] ? s->names[d] : "<runtime>";
      int64_t named_at = fsh_pb_string(&strings, name, strlen(name));
      int64_t file_at = fsh_pb_string(&strings, file, file_length);
      fsh_pb_int(&msg, 1, next);
      fsh_pb_int(&msg, 2, (uint64_t)named_at);
      fsh_pb_int(&msg, 3, (uint64_t)named_at);
      fsh_pb_int(&msg, 4, (uint64_t)file_at);
      fsh_pb_sub(&out, 5, &msg);
      fsh_pb_int(&line, 1, next);
      fsh_pb_int(&line, 2, (uint64_t)at);
      fsh_pb_int(&msg, 1, next);
      fsh_pb_sub(&msg, 4, &line);
      fsh_pb_sub(&out, 4, &msg);
    }
    if (s->depth == 0) {
      int64_t named_at = fsh_pb_string(&strings, "<runtime>", 9);
      fsh_pb_int(&msg, 1, next);
      fsh_pb_int(&msg, 2, (uint64_t)named_at);
      fsh_pb_int(&msg, 3, (uint64_t)named_at);
      fsh_pb_sub(&out, 5, &msg);
      fsh_pb_int(&line, 1, next);
      fsh_pb_int(&msg, 1, next);
      fsh_pb_sub(&msg, 4, &line);
      fsh_pb_sub(&out, 4, &msg);
      next++;
    }
    for (uint64_t id = first; id < next; id++) fsh_pb_varint(&inner, id);
    fsh_pb_sub(&msg, 1, &inner);
    double values[4] = { s->alloc_n, s->alloc_b, s->live_n, s->live_b };
    for (int v = 0; v < 4; v++) fsh_pb_varint(&inner, (uint64_t)(int64_t)(values[v] + 0.5));
    fsh_pb_sub(&msg, 2, &inner);
    fsh_pb_sub(&out, 2, &msg);
    total += s->live_b;
  }
  fsh_pb_int(&msg, 1, (uint64_t)fsh_pb_string(&strings, "space", 5));
  fsh_pb_int(&msg, 2, (uint64_t)fsh_pb_string(&strings, "bytes", 5));
  fsh_pb_sub(&out, 11, &msg);
  fsh_pb_strings_write(&out, &strings);
  *stacks_ = fsh_heap_count;
  pthread_mutex_unlock(&fsh_heap_lock);
  fsh_pb_int(&out, 12, (uint64_t)FSH_HEAP_RATE);
  *total_ = total;
  *out_ = out;
  free(msg.data);
  free(inner.data);
  free(line.data);
}

static void fsh_heap_write(void) {
  int32_t n = __atomic_add_fetch(&fsh_heap_snapshots, 1, __ATOMIC_SEQ_CST);
  char path[1100];
  const char *named = getenv("FISH_HEAP_PROFILE");
  if (named && named[0]) snprintf(path, sizeof path, "%s.%d", named, n);
  else snprintf(path, sizeof path, "heap.%d.%d.pb", (int)getpid(), n);
  fsh_pb out;
  double total;
  int64_t stacks;
  fsh_heap_encode(&out, &total, &stacks);
  FILE *f = fsh_fopen_cloexec(path, "wb");
  if (!f || fwrite(out.data, 1, out.length, f) != out.length) fprintf(stderr, "fish heap profile: can't write '%s' (%s)\n", path, strerror(errno));
  else fprintf(stderr, "fish heap profile: %lld stacks, %.0f bytes live, written to %s\n", (long long)stacks, total, path);
  if (f) fclose(f);
  free(out.data);
}

// The profile as it stands, for std:pprof's heapProfile, read back with fsh_rt_pprof_take.
fsh_pb *fsh_rt_pprof_heap(int64_t *length) {
  fsh_pb *out = fsh_xcalloc(1, sizeof *out);
  double total;
  int64_t stacks;
  fsh_heap_encode(out, &total, &stacks);
  *length = (int64_t)out->length;
  return out;
}

// SIGUSR1 wakes a thread of the profiler's own, which writes the profile outside the handler.
static int fsh_heap_pipe[2] = { -1, -1 };

static void fsh_heap_signal(int n) {
  (void)n;
  char one = 1;
  ssize_t wrote = write(fsh_heap_pipe[1], &one, 1);
  (void)wrote;
}

static void *fsh_heap_waiter(void *unused) {
  (void)unused;
  char one;
  while (read(fsh_heap_pipe[0], &one, 1) == 1 || errno == EINTR) fsh_heap_write();
  return NULL;
}

__attribute__((constructor)) static void fsh_heap_start(void) {
  if (fsh_pipe_cloexec(fsh_heap_pipe) != 0) return;
  pthread_t waiter;
  if (pthread_create(&waiter, NULL, fsh_heap_waiter, NULL) != 0) return;
  pthread_detach(waiter);
  struct sigaction sa;
  memset(&sa, 0, sizeof sa);
  sa.sa_handler = fsh_heap_signal;
  sigemptyset(&sa.sa_mask);
  sa.sa_flags = SA_RESTART;
  sigaction(SIGUSR1, &sa, NULL);
}

__attribute__((destructor)) static void fsh_heap_end(void) {
  fsh_heap_write();
}
#else
// A build without the heap profiler has no profile to serve.
void *fsh_rt_pprof_heap(int64_t *length) {
  *length = -1;
  return NULL;
}
#endif

// A panic raised at an expression: its "panicked at" line, and what its raiser writes after it
// through fsh_panic_write, are held until the panic hook has run, then written as they came.
static _Thread_local int32_t fsh_panic_held = 0;
static _Thread_local char *fsh_panic_text = NULL;
static _Thread_local size_t fsh_panic_text_length = 0;

static void fsh_panic_at(const char *at) {
  fflush(stdout);
  fsh_panic_line = at;
  fsh_panic_held = 1;
}

static void fsh_panic_write(const char *bytes, size_t length) {
  char *grown = realloc(fsh_panic_text, fsh_panic_text_length + length);
  if (!grown) return;
  memcpy(grown + fsh_panic_text_length, bytes, length);
  fsh_panic_text = grown;
  fsh_panic_text_length += length;
}

// The stack, innermost first, numbered as Rust's is. The innermost frame is where the panic
// happened, unless that is inside std or one of its built-in modules, whose frames are hidden:
// then it is the frame's call into std. FISH_BACKTRACE=0 silences it and any other value asks for
// it, as RUST_BACKTRACE does; unset, a debug build prints it and a release build keeping frames,
// as --leaks does, doesn't.
static void fsh_backtrace(void) {
  if (!fsh_rt_frames) return;
  const char *wanted = getenv("FISH_BACKTRACE");
#ifdef FSH_RELEASE
  if (!wanted || strcmp(wanted, "0") == 0) return;
#else
  if (wanted && strcmp(wanted, "0") == 0) return;
#endif
  fputs("stack backtrace:\n", stderr);
  const char *at = fsh_panic_line && strncmp(fsh_panic_line, "panicked at ", 12) == 0 ? fsh_panic_line + 12 : NULL;
  if (at && (strncmp(at, "<fish std>", 10) == 0 || strncmp(at, "std:", 4) == 0)) at = NULL;
  int64_t n = 0;
  for (fsh_frame *f = fsh_rt_frames; f; f = f->prev, n++) {
    if (n == 64) {
      int64_t rest = 0;
      for (; f; f = f->prev) rest++;
      fprintf(stderr, "... %lld more frames\n", (long long)rest);
      break;
    }
    if (n == 0 && at) fprintf(stderr, "%4lld: %s at %.*s\n", (long long)n, f->name, (int)strcspn(at, "\n") - 1, at);
    else if (f->site) fprintf(stderr, "%4lld: %s at %s\n", (long long)n, f->name, f->site);
    else fprintf(stderr, "%4lld: %s\n", (long long)n, f->name);
  }
  if (fsh_spawned_at) fprintf(stderr, "spawned at %s\n", fsh_spawned_at);
}
// How many frames an Error keeps: V8's default of 10, readable and writable through
// Error.stackTraceLimit. Stored atomically so concurrent tasks never race on it.
static int64_t fsh_stack_trace_limit = 10;

int64_t fsh_rt_stack_limit_get(void) {
  return __atomic_load_n(&fsh_stack_trace_limit, __ATOMIC_RELAXED);
}

void fsh_rt_stack_limit_set(int64_t limit) {
  __atomic_store_n(&fsh_stack_trace_limit, limit, __ATOMIC_RELAXED);
}

// Where an Error's captured frames begin: the innermost frame when skip is empty, or the frame
// just below the innermost frame matching skip (omitting skip and everything above it). If skip
// is not on the stack, returns NULL so no frames are kept.
static fsh_frame *fsh_error_stack_start(const char *skip) {
  fsh_frame *f = fsh_rt_frames;
  if (!skip || !skip[0]) return f;
  while (f) {
    if (f->name && strcmp(f->name, skip) == 0) return f->prev;
    f = f->prev;
  }
  return NULL;
}

// An Error's frames: how many of the program's own are running from the starting frame, capped at
// Error.stackTraceLimit (0 when the limit is <= 0), then each one's site and name, both static
// strings, so formatting can wait until stack is read.
int64_t fsh_rt_stack_depth_from(const char *skip) {
  int64_t limit = __atomic_load_n(&fsh_stack_trace_limit, __ATOMIC_RELAXED);
  if (limit <= 0) return 0;
  int64_t n = 0;
  for (fsh_frame *f = fsh_error_stack_start(skip); f && n < limit; f = f->prev) n++;
  return n;
}

void fsh_rt_stack_fill_from(const char *skip, uint64_t *out, int64_t count) {
  fsh_frame *f = fsh_error_stack_start(skip);
  for (int64_t i = 0; i < count && f; i++, f = f->prev) {
    out[2 * i] = (uint64_t)(uintptr_t)f->site;
    out[2 * i + 1] = (uint64_t)(uintptr_t)f->name;
  }
}

int64_t fsh_rt_stack_depth(void) {
  return fsh_rt_stack_depth_from(NULL);
}

void fsh_rt_stack_fill(uint64_t *out, int64_t count) {
  fsh_rt_stack_fill_from(NULL, out, count);
}

// The frames as V8 writes them, a line each after the header, into out as snprintf does: the
// length it needs is returned whatever room it had.
int64_t fsh_rt_stack_text(const uint64_t *frames, int64_t count, char *out, int64_t room) {
  int64_t length = 0;
  for (int64_t i = 0; i < count; i++) {
    const char *site = (const char *)(uintptr_t)frames[2 * i];
    const char *name = (const char *)(uintptr_t)frames[2 * i + 1];
    char *at = length < room ? out + length : NULL;
    size_t left = length < room ? (size_t)(room - length) : 0;
    length += site ? snprintf(at, left, "\n    at %s (%s)", name, site) : snprintf(at, left, "\n    at %s", name);
  }
  return length;
}

// A panic's reason, without its "panicked at" line, kept for the task it ends: a TaskPanic's
// message, or what its awaiter's own panic names. A long one is cut short.
static _Thread_local char fsh_reason[1024];
static _Thread_local int32_t fsh_reason_given = 0;
static void fsh_panic_reason(const char *bytes, size_t length) {
  while (length > 0 && bytes[length - 1] == '\n') length--;
  // A cut lands on a character's first byte, so the reason stays valid text.
  if (length >= sizeof fsh_reason) {
    length = sizeof fsh_reason - 1;
    while (length > 0 && ((unsigned char)bytes[length] & 0xC0) == 0x80) length--;
  }
  memcpy(fsh_reason, bytes, length);
  fsh_reason[length] = 0;
  fsh_reason_given = 1;
}

// Tokens of threads that panicked holding a lock or making a lazy const, so whoever waits for one is
// told rather than waiting forever: Rust's poisoning.
static pthread_mutex_t fsh_poison_lock = PTHREAD_MUTEX_INITIALIZER;
static int32_t *fsh_poison_tokens = NULL;
static int64_t fsh_poison_count = 0;
// A thread waiting on a held Lock or RwLock sleeps in one of these, picked by the word's address,
// as parking_lot's table does: whoever frees a word wakes its slot when a waiter is counted
// there, and a thread poisoning wakes them all to look at the holder again.
typedef struct { pthread_mutex_t lock; pthread_cond_t changed; int32_t waiters; } fsh_lock_park;
#define FSH_LOCK_PARKS 64
static fsh_lock_park fsh_lock_parks[FSH_LOCK_PARKS] = { [0 ... FSH_LOCK_PARKS - 1] = { PTHREAD_MUTEX_INITIALIZER, PTHREAD_COND_INITIALIZER, 0 } };

static fsh_lock_park *fsh_park_of(int32_t *word) {
  return &fsh_lock_parks[((uint64_t)(uintptr_t)word >> 2) * 0x9E3779B97F4A7C15ull >> 58];
}

// Called after the word changed with a sequentially consistent write: a sleeper counts itself
// before it reads the word, so either it sees the change or this sees it counted.
static void fsh_lock_wake(int32_t *word) {
  fsh_lock_park *p = fsh_park_of(word);
  if (__atomic_load_n(&p->waiters, __ATOMIC_SEQ_CST) == 0) return;
  pthread_mutex_lock(&p->lock);
  pthread_cond_broadcast(&p->changed);
  pthread_mutex_unlock(&p->lock);
}

// Taking each slot's lock waits out a sleeper between its look at the holder and its wait.
static void fsh_lock_wake_all(void) {
  for (int i = 0; i < FSH_LOCK_PARKS; i++) {
    pthread_mutex_lock(&fsh_lock_parks[i].lock);
    pthread_cond_broadcast(&fsh_lock_parks[i].changed);
    pthread_mutex_unlock(&fsh_lock_parks[i].lock);
  }
}
// How many locks this thread holds, so a call into JS under one, which could wait forever on a
// callback JS runs that takes the same lock, is refused.
static _Thread_local int32_t fsh_locks_held = 0;
#ifdef FSH_LOCK_ORDER
// How many locks lock-order checking has this thread holding.
static _Thread_local int32_t fsh_order_depth = 0;
// The locks this thread holds, innermost last: the word, what it held while free, its id and
// where it was taken. Lock callbacks can't await, so they end innermost first.
typedef struct { int32_t *word; int32_t free; int32_t id; const char *at; } fsh_order_held;
static _Thread_local fsh_order_held *fsh_order_stack = NULL;
static _Thread_local int32_t fsh_order_room = 0;
#endif
// The RwLock words this thread reads under, innermost last.
static _Thread_local int32_t **fsh_reading = NULL;
static _Thread_local int64_t fsh_reading_count = 0, fsh_reading_capacity = 0;

// Frees the lists of what a runtime thread holds as it ends: nothing points at a thread's own
// once it is gone, so a leak checker would count them.
static void fsh_thread_leave(void) {
  free(fsh_reading);
  fsh_reading = NULL;
  fsh_reading_capacity = 0;
#ifdef FSH_LOCK_ORDER
  free(fsh_order_stack);
  fsh_order_stack = NULL;
  fsh_order_room = 0;
#endif
}
// How many Fish callbacks JS is running on this thread. A panic in one would unwind through the
// engine's frames, leaving its lock held, so it ends the program instead, as Rust's panics that
// would cross foreign frames do.
static _Thread_local int32_t fsh_in_js = 0;

#if defined(FSH_RELEASE) && !defined(_WIN32) && !defined(__wasi__)
static void fsh_crash_report(const char *message);
#endif

// setPanicHook's runner, called with the reason, where the panic happened (file null when no
// place is known) and the frames, a "name at site" line each, innermost first.
typedef void (*fsh_panic_hook_fn)(const char *message, const char *file, int64_t line, int64_t column, const char *frames);
static fsh_panic_hook_fn fsh_panic_hook = NULL;
// Set while this thread runs the hook: a panic inside it aborts, as Rust's does.
static _Thread_local int32_t fsh_in_panic_hook = 0;

void fsh_rt_panic_hook(fsh_panic_hook_fn run) {
  __atomic_store_n(&fsh_panic_hook, run, __ATOMIC_RELEASE);
}

// Reads "<file>:<line>:<column>" from its end, as a file's name may hold ':'. 0 when it isn't one.
static int64_t fsh_place_number(const char *from, const char **end) {
  const char *at = *end;
  int64_t n = 0, scale = 1;
  while (at > from && at[-1] >= '0' && at[-1] <= '9' && scale < 1000000000) n += (*--at - '0') * scale, scale *= 10;
  if (at == *end || at == from || at[-1] != ':') return 0;
  *end = at - 1;
  return n;
}

static void fsh_panic_hook_run(void) {
  fsh_panic_hook_fn run = __atomic_load_n(&fsh_panic_hook, __ATOMIC_ACQUIRE);
  if (!run) return;
  char file[1024] = { 0 };
  int64_t line = 0, column = 0;
  const char *at = fsh_panic_line && strncmp(fsh_panic_line, "panicked at ", 12) == 0 ? fsh_panic_line + 12 : NULL;
  if (at) {
    const char *stop = at + strcspn(at, "\n");
    if (stop > at && stop[-1] == ':') stop--;
    const char *end = stop;
    column = fsh_place_number(at, &end);
    line = column ? fsh_place_number(at, &end) : 0;
    if (!line) column = 0, end = stop;
    snprintf(file, sizeof file, "%.*s", (int)(end - at), at);
  }
  // The frames as fsh_backtrace finds them, std's innermost place given as its caller's.
  if (at && (strncmp(at, "<fish std>", 10) == 0 || strncmp(at, "std:", 4) == 0)) at = NULL;
  char *frames = NULL;
  size_t length = 0;
  int64_t n = 0;
  for (fsh_frame *f = fsh_rt_frames; f && n < 64; f = f->prev, n++) {
    char entry[1024];
    int size = n == 0 && at ? snprintf(entry, sizeof entry, "%s%s at %.*s", n ? "\n" : "", f->name, (int)strcspn(at, "\n") - 1, at)
      : f->site ? snprintf(entry, sizeof entry, "%s%s at %s", n ? "\n" : "", f->name, f->site)
      : snprintf(entry, sizeof entry, "%s%s", n ? "\n" : "", f->name);
    if (size < 0) continue;
    if ((size_t)size >= sizeof entry) size = sizeof entry - 1;
    char *grown = realloc(frames, length + (size_t)size + 1);
    if (!grown) break;
    frames = grown;
    memcpy(frames + length, entry, (size_t)size);
    length += (size_t)size;
  }
  if (frames) frames[length] = 0;
  // What is held for the default output is set aside, so a panic in the hook starts from nothing.
  const char *place = fsh_panic_line;
  int32_t held = fsh_panic_held;
  char *text = fsh_panic_text;
  size_t text_length = fsh_panic_text_length;
  fsh_panic_held = 0;
  fsh_panic_text = NULL;
  fsh_panic_text_length = 0;
  fsh_in_panic_hook = 1;
  run(fsh_reason, file[0] || line ? file : NULL, line, column, frames ? frames : "");
  fsh_in_panic_hook = 0;
  fsh_panic_line = place;
  fsh_panic_held = held;
  fsh_panic_text = text;
  fsh_panic_text_length = text_length;
  free(frames);
}

// Unwinds a panic already reported to whoever catches it, or ends the program.
static _Noreturn void fsh_unwind(void) {
#ifndef __wasi__
  static _Thread_local struct _Unwind_Exception exception;
#endif
#ifndef __wasi__
  exception.exception_class = 0x46495348; // "FISH"
#ifdef FSH_ASAN
  // The frames unwound never return, so ASan clears what it marked in them, as it does for a
  // throw it intercepts; the pads would run on a stack it still calls poisoned.
  __asan_handle_no_return();
#endif
  fsh_unwinding = 1;
  _Unwind_ForcedUnwind(&exception, fsh_unwound, NULL);
#endif
  fsh_panic_began = 1;
  exit(101);
}

_Noreturn void fsh_rt_panic(const char *message) {
  if (!fsh_reason_given) {
    const char *nl = strncmp(message, "panicked ", 9) == 0 ? strchr(message, '\n') : NULL;
    const char *reason = nl ? nl + 1 : message;
    fsh_panic_reason(reason, strlen(reason));
  }
  fsh_reason_given = 0;
  if (strncmp(message, "panicked at ", 12) == 0) fsh_panic_line = message;
  int32_t nested = fsh_in_panic_hook;
  if (!nested) fsh_panic_hook_run();
  // A reader changed nothing, so its hold is given back rather than poisoning the lock, as in
  // Rust; the unwind skips the release after its callback.
  for (int64_t i = fsh_reading_count - 1; i >= 0; i--) {
    __atomic_sub_fetch(fsh_reading[i], 1, __ATOMIC_SEQ_CST);
    fsh_lock_wake(fsh_reading[i]);
  }
  fsh_locks_held -= (int32_t)fsh_reading_count;
  fsh_reading_count = 0;
  if ((fsh_locks_held > 0 || fsh_making > 0) && fsh_token) {
    pthread_mutex_lock(&fsh_poison_lock);
    fsh_poison_tokens = fsh_xrealloc(fsh_poison_tokens, (fsh_poison_count + 1) * sizeof(int32_t));
    fsh_poison_tokens[fsh_poison_count] = fsh_token;
    __atomic_store_n(&fsh_poison_count, fsh_poison_count + 1, __ATOMIC_SEQ_CST);
    pthread_mutex_unlock(&fsh_poison_lock);
    fsh_lock_wake_all();
  }
  fsh_locks_held = 0;
  fsh_making = 0;
  fsh_token = 0;
#ifdef FSH_LOCK_ORDER
  // The locks it held stay held, poisoned, under the token it gives up.
  fsh_order_depth = 0;
#endif
  // Not every stream: other threads go on after a caught panic, and one may hold its own for long.
  fflush(stdout);
  if (fsh_panic_held) {
    fputs(fsh_panic_line, stderr);
    if (fsh_panic_text_length > 0) fwrite(fsh_panic_text, 1, fsh_panic_text_length, stderr);
    free(fsh_panic_text);
    fsh_panic_text = NULL;
    fsh_panic_text_length = 0;
    fsh_panic_held = 0;
  }
  fputs(message, stderr);
#if defined(FSH_RELEASE) && !defined(_WIN32) && !defined(__wasi__)
  fsh_crash_report(message);
#endif
  fsh_backtrace();
  fsh_panic_line = NULL;
  if (nested) {
    fputs("thread panicked while processing panic. aborting.\n", stderr);
    abort();
  }
  // An unwind pops no frame, and a drop it runs may panic again: that panic starts from nothing,
  // rather than walking frames the unwind already left. A task's poller gets its own stack back.
  fsh_rt_frames = NULL;
  fsh_alloc_budget_now = NULL;
  fsh_in_alloc_budget_panic = 0;
#ifdef __wasi__
  // A module can't unwind, and WASI has no signal to abort with, so a panic ends it as one that
  // unwound to the end of the stack does.
  fsh_panic_began = 1;
  exit(101);
#endif
  if (fsh_panic_abort) abort();
  if (fsh_in_js > 0) {
    fsh_panic_began = 1;
    exit(101);
  }
  fsh_unwind();
}

// Keeps in `first` the reason of the panic just caught, or unwinding here, unless it holds an
// earlier one's.
void fsh_rt_cancel_failed(char **first) {
  if (!*first) *first = strdup(fsh_reason);
}

// The reason of the panic whose unwind is running a drop here, or NULL.
const char *fsh_rt_unwinding(void) {
  return fsh_unwinding ? fsh_reason : NULL;
}

// Clears panic unwinding state after a host boundary catches a panic and transfers control back.
void fsh_rt_unwind_clear(void) {
  fsh_unwinding = 0;
  fsh_reason[0] = 0;
  fsh_reason_given = 0;
}

// Once every sibling is cancelled: the first panic's reason is the one reported, and it goes on
// unwinding, by the caller's own pad when that is `padding`.
void fsh_rt_cancel_end(char **first, int32_t padding) {
  if (!*first) return;
  fsh_panic_reason(*first, strlen(*first));
  fsh_reason_given = 0;
  free(*first);
  *first = NULL;
  if (!padding) fsh_unwind();
}

typedef struct { char *data; int64_t length; int64_t capacity; } fsh_array;

// The bytes of count elements of size bytes, a count no buffer can hold panicking, as Rust's Vec
// does.
static int64_t fsh_array_bytes(int64_t count, int64_t size) {
  int64_t bytes = 0;
  if (count < 0 || __builtin_mul_overflow(count, size, &bytes)) fsh_rt_panic("capacity overflow\n");
  return bytes;
}

// Detaches a static read-only array buffer (capacity < 0) into a writable heap copy.
void fsh_rt_array_detach(fsh_array *a, int64_t size) {
  if (a->capacity >= 0) return;
  int64_t capacity = a->length;
  char *data = capacity ? fsh_rt_alloc(fsh_array_bytes(capacity, size)) : NULL;
  if (capacity) memcpy(data, a->data, (size_t)fsh_array_bytes(capacity, size));
  a->data = data;
  a->capacity = capacity;
}

// Makes room for one more element of size bytes, doubling the buffer when it is full.
void fsh_rt_array_reserve(fsh_array *a, int64_t size) {
  if (a->length < a->capacity) return;
  int64_t capacity = 4;
  int64_t cur = a->capacity < 0 ? a->length : a->capacity;
  if (cur && __builtin_mul_overflow(cur, 2, &capacity)) fsh_rt_panic("capacity overflow\n");
  char *data = fsh_rt_alloc(fsh_array_bytes(capacity, size));
  if (a->length) memcpy(data, a->data, a->length * size);
  if (a->capacity >= 0) fsh_rt_free(a->data);
  a->data = data;
  a->capacity = capacity;
}

// Makes room for at least more elements of size bytes past the length, doubling the buffer as it
// grows.
static void fsh_array_room(fsh_array *a, int64_t more, int64_t size) {
  int64_t need = 0;
  if (more < 0 || __builtin_add_overflow(a->length, more, &need)) fsh_rt_panic("capacity overflow\n");
  if (need <= a->capacity) return;
  int64_t cur = a->capacity < 0 ? a->length : a->capacity;
  int64_t capacity = cur ? cur : 4;
  while (capacity < need) capacity = capacity > INT64_MAX / 2 ? need : capacity * 2;
  char *data = fsh_rt_alloc(fsh_array_bytes(capacity, size));
  if (a->length) memcpy(data, a->data, a->length * size);
  if (a->capacity >= 0) fsh_rt_free(a->data);
  a->data = data;
  a->capacity = capacity;
}

// Makes room for at least more elements beyond the length, as Rust's Vec::reserve does. A
// negative count is no count at all.
void fsh_rt_array_grow(fsh_array *a, int64_t more, int64_t size, const char *at) {
  if (more < 0 || more > INT64_MAX / (size ? size : 1) - a->length) {
    fsh_panic_at(at);
    fsh_rt_panic("capacity overflow\n");
  }
  if (a->length + more <= a->capacity) return;
  // Growing at least doubles, as pushes do, so a reserve before each push stays linear; from
  // nothing it gives exactly what was asked, as Rust's does.
  int64_t cur = a->capacity < 0 ? 0 : a->capacity;
  int64_t capacity = cur <= INT64_MAX / 2 && cur * 2 > a->length + more ? cur * 2 : a->length + more;
  char *data = fsh_rt_alloc(fsh_array_bytes(capacity, size));
  if (a->length) memcpy(data, a->data, a->length * size);
  if (a->capacity >= 0) fsh_rt_free(a->data);
  a->data = data;
  a->capacity = capacity;
}

