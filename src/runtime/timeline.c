// A --trace-runtime build's timeline of the scheduler: each task's spawn and life, every poll on
// the thread that ran it and how it ended, each wake that queued a task, and each wait for a socket.
// At exit it is written as Chrome's Trace Event JSON, which Perfetto and chrome://tracing open, to
// trace.<pid>.json or the path FISH_TRACE_RUNTIME names. Without the build flag every hook is empty.
#ifdef FSH_TRACE_RUNTIME
// ponytail: one lock and an in-memory buffer for every event; per-thread buffers if tracing a busy
// server slows it more than the trace is worth.
static pthread_mutex_t fsh_tl_lock = PTHREAD_MUTEX_INITIALIZER;
static char *fsh_tl_data = NULL;
static size_t fsh_tl_length = 0, fsh_tl_capacity = 0;
static int64_t fsh_tl_events = 0, fsh_tl_origin = 0;
static int32_t fsh_tl_threads = 0, fsh_tl_written = 0;
static _Thread_local int32_t fsh_tl_tid = 0;
static _Thread_local const char *fsh_tl_role = NULL;

static void fsh_tl_add(const char *bytes, size_t n) {
  if (fsh_tl_length + n > fsh_tl_capacity) {
    size_t capacity = fsh_tl_capacity ? fsh_tl_capacity * 2 : 65536;
    while (capacity < fsh_tl_length + n) capacity *= 2;
    char *grown = realloc(fsh_tl_data, capacity);
    if (!grown) return;
    fsh_tl_data = grown;
    fsh_tl_capacity = capacity;
  }
  memcpy(fsh_tl_data + fsh_tl_length, bytes, n);
  fsh_tl_length += n;
}

static void fsh_tl_printf(const char *format, ...) {
  char line[512];
  va_list args;
  va_start(args, format);
  int n = vsnprintf(line, sizeof line, format, args);
  va_end(args);
  if (n > 0) fsh_tl_add(line, (size_t)n < sizeof line ? (size_t)n : sizeof line - 1);
}

// A JSON string: names and sites come from the program, so quotes, backslashes and control bytes
// are escaped.
static void fsh_tl_string(const char *s) {
  fsh_tl_add("\"", 1);
  for (; s && *s; s++) {
    unsigned char c = (unsigned char)*s;
    if (c == '"' || c == '\\') {
      char escaped[2] = { '\\', (char)c };
      fsh_tl_add(escaped, 2);
    } else if (c < 0x20) fsh_tl_printf("\\u%04x", c);
    else fsh_tl_add((const char *)&c, 1);
  }
  fsh_tl_add("\"", 1);
}

static int64_t fsh_tl_now(void) { return fsh_now(); }

// Starts an event: its separator, then the fields every event has, the thread's number given on
// its first event along with its name. Called holding the lock; false once the trace is written.
static int fsh_tl_begin(const char *ph, int64_t at) {
  if (fsh_tl_written) return 0;
  if (fsh_tl_events == 0) fsh_tl_origin = at;
  if (fsh_tl_tid == 0) {
    fsh_tl_tid = ++fsh_tl_threads;
    char name[64];
    if (fsh_worker >= 0) snprintf(name, sizeof name, "worker %lld", (long long)fsh_worker);
    else snprintf(name, sizeof name, "%s", fsh_tl_role ? fsh_tl_role : "thread");
    fsh_tl_printf("%s{\"name\":\"thread_name\",\"ph\":\"M\",\"pid\":%d,\"tid\":%d,\"args\":{\"name\":", fsh_tl_events++ ? ",\n" : "", (int)getpid(), fsh_tl_tid);
    fsh_tl_string(name);
    fsh_tl_add("}}", 2);
  }
  fsh_tl_printf(",\n{\"ph\":\"%s\",\"ts\":%.3f,\"pid\":%d,\"tid\":%d,", ph, (double)(at - fsh_tl_origin) / 1000.0, (int)getpid(), fsh_tl_tid);
  fsh_tl_events++;
  return 1;
}

static void fsh_tl_label(fsh_task *t) {
  fsh_tl_add("\"name\":", 7);
  if (t->name && t->name[0]) fsh_tl_string(t->name);
  else fsh_tl_printf("\"task %lld\"", (long long)t->id);
}

static void fsh_tl_spawn(fsh_task *t) {
  pthread_mutex_lock(&fsh_tl_lock);
  if (fsh_tl_begin("i", t->created_ns)) {
    fsh_tl_printf("\"s\":\"t\",\"cat\":\"spawn\",\"name\":\"spawn\",\"args\":{\"task\":%lld,\"site\":", (long long)t->id);
    fsh_tl_string(t->spawn_site);
    fsh_tl_add("}}", 2);
  }
  if (fsh_tl_begin("b", t->created_ns)) {
    fsh_tl_printf("\"cat\":\"task\",\"id\":%lld,", (long long)t->id);
    fsh_tl_label(t);
    fsh_tl_printf(",\"args\":{\"blocking\":%s}}", t->blocking ? "true" : "false");
  }
  pthread_mutex_unlock(&fsh_tl_lock);
}

// A poll that began at began and returned result: 0 waits, or stopped at a loop's back-edge when
// preempted; 1 returned, 2 threw, 3 panicked, 4 was aborted. A task that finished ends its span.
static void fsh_tl_poll(fsh_task *t, int64_t began, int32_t result, int32_t preempted) {
  static const char *results[] = { "pending", "ready", "threw", "panicked", "aborted" };
  const char *how = result == 0 && preempted ? "preempted" : result >= 0 && result <= 4 ? results[result] : "unknown";
  int64_t ended = fsh_now();
  pthread_mutex_lock(&fsh_tl_lock);
  if (fsh_tl_begin("X", began)) {
    fsh_tl_printf("\"cat\":\"poll\",\"dur\":%.3f,", (double)(ended - began) / 1000.0);
    fsh_tl_label(t);
    fsh_tl_printf(",\"args\":{\"task\":%lld,\"poll\":%lld,\"result\":\"%s\"}}", (long long)t->id, (long long)__atomic_load_n(&t->polls, __ATOMIC_RELAXED), how);
  }
  if (result != 0 && fsh_tl_begin("e", ended)) {
    fsh_tl_printf("\"cat\":\"task\",\"id\":%lld,", (long long)t->id);
    fsh_tl_label(t);
    fsh_tl_printf(",\"args\":{\"result\":\"%s\"}}", how);
  }
  pthread_mutex_unlock(&fsh_tl_lock);
}

// A wake that queued t, or asked a poll of it to run again, on the waking thread.
static void fsh_tl_wake(fsh_task *t) {
  int64_t at = fsh_now();
  pthread_mutex_lock(&fsh_tl_lock);
  if (fsh_tl_begin("i", at)) {
    fsh_tl_printf("\"s\":\"t\",\"cat\":\"wake\",\"name\":\"wake\",\"args\":{\"task\":%lld,\"to\":", (long long)t->id);
    if (t->name && t->name[0]) fsh_tl_string(t->name);
    else fsh_tl_printf("\"task %lld\"", (long long)t->id);
    fsh_tl_add("}}", 2);
  }
  pthread_mutex_unlock(&fsh_tl_lock);
}

// A task starting or ending a wait for a socket, as a span on a track of the task's own.
static void fsh_tl_io(fsh_task *t, int fd, int32_t writing, int32_t starting, int32_t closing) {
  int64_t at = fsh_now();
  pthread_mutex_lock(&fsh_tl_lock);
  if (fsh_tl_begin(starting ? "b" : "e", at)) {
    fsh_tl_printf("\"cat\":\"io\",\"id\":\"io %lld\",\"name\":\"%s fd %d\",\"args\":{\"task\":%lld", (long long)t->id, writing ? "write" : "read", fd, (long long)t->id);
    fsh_tl_printf("%s}}", starting ? "" : closing ? ",\"ended\":\"closed\"" : ",\"ended\":\"ready\"");
  }
  pthread_mutex_unlock(&fsh_tl_lock);
}

__attribute__((constructor)) static void fsh_tl_start(void) { fsh_tl_role = "main"; }

__attribute__((destructor)) static void fsh_tl_write(void) {
  pthread_mutex_lock(&fsh_tl_lock);
  fsh_tl_written = 1;
  char path[1100];
  const char *named = getenv("FISH_TRACE_RUNTIME");
  if (named && named[0]) snprintf(path, sizeof path, "%s", named);
  else snprintf(path, sizeof path, "trace.%d.json", (int)getpid());
  FILE *out = fsh_fopen_cloexec(path, "wb");
  int ok = out != NULL;
  if (ok) {
    ok = fputs("{\"traceEvents\":[\n", out) >= 0 && (fsh_tl_length == 0 || fwrite(fsh_tl_data, 1, fsh_tl_length, out) == fsh_tl_length) && fputs("\n],\"displayTimeUnit\":\"ms\"}\n", out) >= 0;
    if (fclose(out) != 0) ok = 0;
  }
  if (ok) fprintf(stderr, "fish trace: %lld events written to %s\n", (long long)fsh_tl_events, path);
  else fprintf(stderr, "fish trace: failed to write '%s' (%s)\n", path, strerror(errno));
  free(fsh_tl_data);
  fsh_tl_data = NULL;
  fsh_tl_length = fsh_tl_capacity = 0;
  pthread_mutex_unlock(&fsh_tl_lock);
}

#define FSH_TL_ROLE(name) (fsh_tl_role = (name))
#else
static inline int64_t fsh_tl_now(void) { return 0; }
static inline void fsh_tl_spawn(fsh_task *t) { (void)t; }
static inline void fsh_tl_poll(fsh_task *t, int64_t began, int32_t result, int32_t preempted) { (void)t; (void)began; (void)result; (void)preempted; }
static inline void fsh_tl_wake(fsh_task *t) { (void)t; }
static inline void fsh_tl_io(fsh_task *t, int fd, int32_t writing, int32_t starting, int32_t closing) { (void)t; (void)fd; (void)writing; (void)starting; (void)closing; }
#define FSH_TL_ROLE(name) ((void)(name))
#endif
