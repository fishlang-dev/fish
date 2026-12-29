// Another reference to a JoinHandle's task, where the compiler copies one it then drops.
void fsh_rt_handle_retain(fsh_task *t) {
  if (t) __atomic_fetch_add(&t->refs, 1, __ATOMIC_RELAXED);
}

// 'handle.abort()': the task is cancelled where it waits, running each `finally` it is inside, then
// dropped, at its next poll, which a wake brings on now unless it is being polled, and ends aborted; a finished task is left as it is. As tokio's
// abort, a task can't be stopped in the middle of a poll, nor a blocking one once it runs.
void fsh_rt_task_abort(fsh_task *t) {
  if (!t) return;
  __atomic_store_n(&t->aborted, 1, __ATOMIC_RELEASE);
  fsh_rt_wake(t);
}

// 'handle.isFinished': whether the task is done, however it ended.
int32_t fsh_rt_task_finished(fsh_task *t) {
  return t && __atomic_load_n(&t->state, __ATOMIC_ACQUIRE) == FSH_DONE;
}

// Drops a JoinHandle: its task runs on, detached, until it is done or the runtime stops.
void fsh_rt_handle_drop(fsh_task *t) {
  if (t) fsh_task_release(t);
}

// Task inspector: thread-safe live snapshots of active tasks formatted as JSON, plain text, or
// HTML. Every internal buffer uses malloc/free so inspecting never triggers runtime leak counts.
typedef struct {
  int64_t id;
  const char *name;
  int32_t state;
  int32_t blocking;
  const char *awaiting;
  const char *await_site;
  int64_t await_target;
  int64_t age_ms;
  const char *spawn_site;
  int64_t polls;
} fsh_task_snap;

typedef struct { char *data; size_t len, cap; int failed; } fsh_buf;

static void fsh_buf_grow(fsh_buf *b, size_t need) {
  if (b->failed) return;
  if (need > SIZE_MAX - b->len - 1) {
    free(b->data);
    b->data = NULL;
    b->len = b->cap = 0;
    b->failed = 1;
    return;
  }
  size_t required = b->len + need + 1;
  if (required <= b->cap) return;
  size_t cap = b->cap ? b->cap : 256;
  while (cap < required) {
    if (cap > SIZE_MAX / 2) { cap = required; break; }
    cap *= 2;
  }
  char *next = realloc(b->data, cap);
  if (!next) {
    free(b->data);
    b->data = NULL;
    b->len = b->cap = 0;
    b->failed = 1;
    return;
  }
  b->data = next;
  b->cap = cap;
}

static void fsh_buf_putn(fsh_buf *b, const char *s, size_t n) {
  fsh_buf_grow(b, n);
  if (b->failed || !b->data) return;
  memcpy(b->data + b->len, s, n);
  b->len += n;
  b->data[b->len] = 0;
}

static void fsh_buf_puts(fsh_buf *b, const char *s) {
  if (s) fsh_buf_putn(b, s, strlen(s));
}

static void fsh_buf_printf(fsh_buf *b, const char *fmt, ...) {
  char tmp[256];
  va_list ap, ap2;
  va_start(ap, fmt);
  va_copy(ap2, ap);
  int n = vsnprintf(tmp, sizeof tmp, fmt, ap);
  va_end(ap);
  if (n >= 0 && (size_t)n < sizeof tmp) {
    fsh_buf_putn(b, tmp, (size_t)n);
  } else if (n > 0) {
    char *big = malloc((size_t)n + 1);
    if (big) {
      vsnprintf(big, (size_t)n + 1, fmt, ap2);
      fsh_buf_putn(b, big, (size_t)n);
      free(big);
    }
  }
  va_end(ap2);
}

static void fsh_buf_json(fsh_buf *b, const char *s) {
  fsh_buf_putn(b, "\"", 1);
  if (s) {
    for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
      if (*p == '"') fsh_buf_putn(b, "\\\"", 2);
      else if (*p == '\\') fsh_buf_putn(b, "\\\\", 2);
      else if (*p == '\n') fsh_buf_putn(b, "\\n", 2);
      else if (*p == '\r') fsh_buf_putn(b, "\\r", 2);
      else if (*p == '\t') fsh_buf_putn(b, "\\t", 2);
      else if (*p < 0x20) fsh_buf_printf(b, "\\u%04x", (unsigned)*p);
      else fsh_buf_putn(b, (const char *)p, 1);
    }
  }
  fsh_buf_putn(b, "\"", 1);
}

static void fsh_buf_html(fsh_buf *b, const char *s) {
  if (!s) return;
  for (const char *p = s; *p; p++) {
    if (*p == '&') fsh_buf_puts(b, "&amp;");
    else if (*p == '<') fsh_buf_puts(b, "&lt;");
    else if (*p == '>') fsh_buf_puts(b, "&gt;");
    else if (*p == '"') fsh_buf_puts(b, "&quot;");
    else fsh_buf_putn(b, p, 1);
  }
}

static int fsh_snap_cmp(const void *a, const void *b) {
  int64_t x = ((const fsh_task_snap *)a)->id;
  int64_t y = ((const fsh_task_snap *)b)->id;
  return x < y ? -1 : x > y ? 1 : 0;
}

static const char *fsh_state_label(int32_t state) {
  switch (state) {
    case FSH_RUNNING: return "running";
    case FSH_QUEUED:
    case FSH_NOTIFIED: return "runnable";
    case FSH_IDLE: return "waiting";
    default: return "done";
  }
}

static void fsh_await_label(char *out, size_t size, const fsh_task_snap *s) {
  if (!s->awaiting || !s->awaiting[0]) {
    out[0] = 0;
    return;
  }
  if (s->await_target > 0) snprintf(out, size, "%s #%lld", s->awaiting, (long long)s->await_target);
  else snprintf(out, size, "%s", s->awaiting);
}

// Copies every alive task's metadata under every list's lock, then sorts by task id.
static fsh_task_snap *fsh_tasks_snapshot(int64_t *count_out) {
  for (int s = 0; s < FSH_ALIVE_SHARDS; s++) pthread_mutex_lock(&fsh_alive[s].lock);
  int64_t n = 0;
  for (int s = 0; s < FSH_ALIVE_SHARDS; s++) for (fsh_task *t = fsh_alive[s].head; t; t = t->next) n++;
  fsh_task_snap *snaps = n > 0 ? malloc((size_t)n * sizeof(fsh_task_snap)) : NULL;
  int64_t now = fsh_now();
  int64_t i = 0;
  for (int sh = 0; snaps && sh < FSH_ALIVE_SHARDS; sh++) {
    for (fsh_task *t = fsh_alive[sh].head; t && i < n; t = t->next, i++) {
      int32_t state = __atomic_load_n(&t->state, __ATOMIC_ACQUIRE);
      const char *awaiting = NULL;
      const char *await_site = NULL;
      int64_t target = 0;
      if (state == FSH_IDLE) {
        for (int tries = 0; tries < 8; tries++) {
          uint32_t s1 = __atomic_load_n(&t->wait_seq, __ATOMIC_ACQUIRE);
          if (s1 & 1u) continue;
          const char *w = __atomic_load_n(&t->awaiting, __ATOMIC_RELAXED);
          const char *as = __atomic_load_n(&t->await_site, __ATOMIC_RELAXED);
          int64_t tg = __atomic_load_n(&t->await_target, __ATOMIC_RELAXED);
          __atomic_thread_fence(__ATOMIC_ACQUIRE);
          uint32_t s2 = __atomic_load_n(&t->wait_seq, __ATOMIC_RELAXED);
          if (s1 == s2) {
            awaiting = w;
            await_site = as;
            target = tg;
            break;
          }
        }
      }
      int64_t age = now >= t->created_ns ? (now - t->created_ns) / 1000000 : 0;
      snaps[i] = (fsh_task_snap){
        t->id,
        t->name ? t->name : "",
        state,
        t->blocking,
        awaiting,
        await_site,
        target,
        age,
        t->spawn_site,
        __atomic_load_n(&t->polls, __ATOMIC_RELAXED),
      };
    }
  }
  for (int s = FSH_ALIVE_SHARDS - 1; s >= 0; s--) pthread_mutex_unlock(&fsh_alive[s].lock);
  if (snaps && i > 1) qsort(snaps, (size_t)i, sizeof(fsh_task_snap), fsh_snap_cmp);
  *count_out = i;
  return snaps;
}

char *fsh_rt_tasks_json(void) {
  int64_t n = 0;
  fsh_task_snap *snaps = fsh_tasks_snapshot(&n);
  fsh_buf b = { NULL, 0, 0, 0 };
  fsh_buf_puts(&b, "[");
  for (int64_t i = 0; i < n; i++) {
    if (i > 0) fsh_buf_puts(&b, ",");
    char await_text[96];
    fsh_await_label(await_text, sizeof await_text, &snaps[i]);
    fsh_buf_printf(&b, "{\"id\":%lld,\"name\":", (long long)snaps[i].id);
    fsh_buf_json(&b, snaps[i].name);
    fsh_buf_puts(&b, ",\"state\":");
    fsh_buf_json(&b, fsh_state_label(snaps[i].state));
    fsh_buf_puts(&b, ",\"awaiting\":");
    fsh_buf_json(&b, await_text);
    fsh_buf_puts(&b, ",\"awaitSite\":");
    fsh_buf_json(&b, snaps[i].await_site ? snaps[i].await_site : "");
    fsh_buf_printf(&b, ",\"ageMs\":%lld,\"spawnSite\":", (long long)snaps[i].age_ms);
    fsh_buf_json(&b, snaps[i].spawn_site ? snaps[i].spawn_site : "");
    fsh_buf_printf(&b, ",\"blocking\":%s,\"polls\":%lld}", snaps[i].blocking ? "true" : "false", (long long)snaps[i].polls);
  }
  fsh_buf_puts(&b, "]");
  free(snaps);
  return b.data;
}

char *fsh_rt_tasks_table(void) {
  int64_t n = 0;
  fsh_task_snap *snaps = fsh_tasks_snapshot(&n);
  fsh_buf b = { NULL, 0, 0, 0 };
  if (n == 0) {
    fsh_buf_puts(&b, "no live tasks\n");
    free(snaps);
    return b.data;
  }
  fsh_buf_printf(&b, "%-6s %-9s %-10s %-7s %-18s %-24s %s\n", "ID", "STATE", "AGE", "POLLS", "AWAITING", "NAME", "SPAWN SITE");
  for (int64_t i = 0; i < n; i++) {
    char await_text[96];
    fsh_await_label(await_text, sizeof await_text, &snaps[i]);
    char age_text[32];
    snprintf(age_text, sizeof age_text, "%lldms", (long long)snaps[i].age_ms);
    const char *what = await_text[0] ? await_text : "-";
    const char *name = snaps[i].name[0] ? snaps[i].name : "-";
    const char *site = snaps[i].spawn_site && snaps[i].spawn_site[0] ? snaps[i].spawn_site : "-";
    fsh_buf_printf(&b, "%-6lld %-9s %-10s %-7lld %-18s %-24s %s\n",
      (long long)snaps[i].id, fsh_state_label(snaps[i].state), age_text, (long long)snaps[i].polls, what, name, site);
  }
  free(snaps);
  return b.data;
}

void fsh_rt_tasks_free(char *p) {
  free(p);
}

// SIGQUIT (Ctrl-\) prints every live task to stderr, as the inspector's table names them, and the
// program runs on, as a JVM's thread dump does. The handler only wakes a thread of the dump's own,
// which takes the task lists' locks outside it. A handler already in place, as a program listening
// for SIGQUIT or a library's host has, is left alone, and a listener added later replaces this.
#if !defined(_WIN32) && !defined(__wasi__)
static int fsh_dump_pipe[2] = { -1, -1 };
static pthread_once_t fsh_dump_once = PTHREAD_ONCE_INIT;

static void fsh_dump_signal(int n) {
  (void)n;
  char one = 1;
  ssize_t wrote = write(fsh_dump_pipe[1], &one, 1);
  (void)wrote;
}

static void *fsh_dump_waiter(void *unused) {
  (void)unused;
  char one;
  for (;;) {
    ssize_t got = read(fsh_dump_pipe[0], &one, 1);
    if (got < 0 && errno == EINTR) continue;
    if (got <= 0) return NULL;
    char *table = fsh_rt_tasks_table();
    fprintf(stderr, "fish: SIGQUIT: live tasks\n%s", table ? table : "");
    fflush(stderr);
    free(table);
  }
}

static void fsh_dump_install(void) {
  struct sigaction old;
  if (sigaction(SIGQUIT, NULL, &old) != 0 || old.sa_handler != SIG_DFL) return;
  if (pipe(fsh_dump_pipe) != 0) return;
  fcntl(fsh_dump_pipe[0], F_SETFD, FD_CLOEXEC);
  fcntl(fsh_dump_pipe[1], F_SETFD, FD_CLOEXEC);
  fcntl(fsh_dump_pipe[1], F_SETFL, O_NONBLOCK);
  // The runtime's own, open for the whole run, so a checked test isn't told it left them open.
  for (int i = 0; i < 2; i++) if (fsh_dump_pipe[i] < FSH_FDS) fsh_fds_before[fsh_dump_pipe[i]] = 1;
  pthread_t waiter;
  if (pthread_create(&waiter, NULL, fsh_dump_waiter, NULL) != 0) return;
  pthread_detach(waiter);
  struct sigaction sa;
  memset(&sa, 0, sizeof sa);
  sa.sa_handler = fsh_dump_signal;
  sigemptyset(&sa.sa_mask);
  sa.sa_flags = SA_RESTART;
  sigaction(SIGQUIT, &sa, NULL);
}
#endif

static void fsh_task_dump_start(void) {
#if !defined(_WIN32) && !defined(__wasi__)
  pthread_once(&fsh_dump_once, fsh_dump_install);
#endif
}

static char *fsh_tasks_html(void) {
  int64_t n = 0;
  fsh_task_snap *snaps = fsh_tasks_snapshot(&n);
  fsh_buf b = { NULL, 0, 0, 0 };
  fsh_buf_puts(&b,
    "<!doctype html><html><head><meta charset=\"utf-8\">"
    "<title>Fish Task Inspector</title>"
    "<noscript><meta http-equiv=\"refresh\" content=\"1\"></noscript>"
    "<style>"
    "body{font-family:ui-monospace,SFMono-Regular,Menlo,monospace;margin:20px;color:#111;background:#fafafa}"
    "h1{font-size:16px;margin:0 0 8px}p{font-size:12px;color:#555;margin:0 0 12px}"
    "table{border-collapse:collapse;width:100%;font-size:13px;background:#fff}"
    "th,td{border:1px solid #ddd;padding:6px 8px;text-align:left;vertical-align:top}"
    "th{background:#f0f0f0}"
    "</style></head><body>"
    "<h1>Fish Task Inspector</h1>"
    "<p id=\"meta\">");
  fsh_buf_printf(&b, "%lld live task%s</p>", (long long)n, n == 1 ? "" : "s");
  fsh_buf_puts(&b,
    "<table><thead><tr>"
    "<th>ID</th><th>State</th><th>Age</th><th>Polls</th><th>Awaiting</th><th>Await Site</th><th>Name</th><th>Spawn Site</th><th>Pool</th>"
    "</tr></thead><tbody id=\"rows\">");
  for (int64_t i = 0; i < n; i++) {
    char await_text[96];
    fsh_await_label(await_text, sizeof await_text, &snaps[i]);
    fsh_buf_printf(&b, "<tr><td>%lld</td><td>", (long long)snaps[i].id);
    fsh_buf_html(&b, fsh_state_label(snaps[i].state));
    fsh_buf_printf(&b, "</td><td>%lldms</td><td>%lld</td><td>", (long long)snaps[i].age_ms, (long long)snaps[i].polls);
    fsh_buf_html(&b, await_text[0] ? await_text : "-");
    fsh_buf_puts(&b, "</td><td>");
    fsh_buf_html(&b, snaps[i].await_site && snaps[i].await_site[0] ? snaps[i].await_site : "-");
    fsh_buf_puts(&b, "</td><td>");
    fsh_buf_html(&b, snaps[i].name[0] ? snaps[i].name : "-");
    fsh_buf_puts(&b, "</td><td>");
    fsh_buf_html(&b, snaps[i].spawn_site && snaps[i].spawn_site[0] ? snaps[i].spawn_site : "-");
    fsh_buf_puts(&b, "</td><td>");
    fsh_buf_puts(&b, snaps[i].blocking ? "blocking" : "worker");
    fsh_buf_puts(&b, "</td></tr>");
  }
  fsh_buf_puts(&b,
    "</tbody></table>"
    "<script>"
    "function cell(tr,v){var td=document.createElement('td');td.textContent=v;tr.appendChild(td);}"
    "function tick(){fetch('/tasks.json').then(function(r){return r.json();}).then(function(ts){"
    "var tb=document.getElementById('rows');tb.textContent='';"
    "document.getElementById('meta').textContent=ts.length+' live task'+(ts.length===1?'':'s');"
    "for(var i=0;i<ts.length;i++){var t=ts[i],tr=document.createElement('tr');"
    "cell(tr,String(t.id));cell(tr,t.state);cell(tr,t.ageMs+'ms');cell(tr,String(t.polls));"
    "cell(tr,t.awaiting||'-');cell(tr,t.awaitSite||'-');cell(tr,t.name||'-');"
    "cell(tr,t.spawnSite||'-');cell(tr,t.blocking?'blocking':'worker');tb.appendChild(tr);}"
    "}).catch(function(){});}"
    "setInterval(tick,500);"
    "</script></body></html>\n");
  free(snaps);
  return b.data;
}

static int fsh_inspect_fd = -1;
static int fsh_inspect_pipe[2] = { -1, -1 };
static pthread_t fsh_inspect_thread;
static int fsh_inspect_running = 0;
static int32_t fsh_inspect_stopping = 0;
static char fsh_inspect_host[64] = "127.0.0.1";

static void fsh_inspect_write_all(int fd, const char *data, size_t len, int64_t deadline) {
  size_t off = 0;
  while (off < len && !__atomic_load_n(&fsh_inspect_stopping, __ATOMIC_ACQUIRE) && fsh_now() < deadline) {
#ifdef MSG_NOSIGNAL
    ssize_t n = send(fd, data + off, len - off, MSG_NOSIGNAL);
#else
    ssize_t n = send(fd, data + off, len - off, 0);
#endif
    if (n > 0) { off += (size_t)n; continue; }
    if (n < 0 && errno == EINTR) continue;
    break;
  }
}

static void fsh_inspect_reply(int fd, const char *status, const char *type, const char *body, size_t len) {
  char head[256];
  int hlen = snprintf(head, sizeof head,
    "HTTP/1.1 %s\r\nContent-Type: %s\r\nContent-Length: %zu\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n",
    status, type, len);
  int64_t deadline = fsh_now() + 2000000000LL;
  if (hlen > 0 && (size_t)hlen < sizeof head) fsh_inspect_write_all(fd, head, (size_t)hlen, deadline);
  if (body && len > 0) fsh_inspect_write_all(fd, body, len, deadline);
}

static int fsh_ascii_ieq(const char *a, const char *b, size_t n) {
  for (size_t i = 0; i < n; i++) {
    unsigned char ca = (unsigned char)a[i], cb = (unsigned char)b[i];
    if (ca >= 'A' && ca <= 'Z') ca += 32;
    if (cb >= 'A' && cb <= 'Z') cb += 32;
    if (ca != cb) return 0;
  }
  return 1;
}

// Guards against DNS rebinding from untrusted browser origins by requiring Host to match
// loopback or the configured bind host.
static int fsh_inspect_host_ok(const char *req) {
  const char *p = strchr(req, '\n');
  while (p) {
    p++;
    if (*p == '\r' || *p == '\n' || !*p) break;
    if (fsh_ascii_ieq(p, "host:", 5)) {
      const char *v = p + 5;
      while (*v == ' ' || *v == '\t') v++;
      const char *e = v;
      while (*e && *e != '\r' && *e != '\n') e++;
      while (e > v && (e[-1] == ' ' || e[-1] == '\t')) e--;
      // Strip optional :port (handling bracketed IPv6 [::1]:port).
      const char *host_end = e;
      if (v < e && *v == '[') {
        const char *rb = memchr(v, ']', (size_t)(e - v));
        if (rb) host_end = rb + 1;
      } else {
        for (const char *c = v; c < e; c++) if (*c == ':') { host_end = c; break; }
      }
      size_t hlen = (size_t)(host_end - v);
      if (hlen == 9 && fsh_ascii_ieq(v, "localhost", 9)) return 1;
      if (hlen == 9 && memcmp(v, "127.0.0.1", 9) == 0) return 1;
      if (hlen == 5 && memcmp(v, "[::1]", 5) == 0) return 1;
      size_t blen = strlen(fsh_inspect_host);
      if (blen > 0 && hlen == blen && fsh_ascii_ieq(v, fsh_inspect_host, blen)) return 1;
      return 0;
    }
    p = strchr(p, '\n');
  }
  return 0;
}

static void fsh_inspect_handle(int c) {
  struct timeval tv = { 1, 0 };
  setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
  setsockopt(c, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof tv);
#ifdef SO_NOSIGPIPE
  int on = 1;
  setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
#endif
  char req[8192];
  size_t total = 0;
  int complete = 0;
  int64_t deadline = fsh_now() + 1000000000LL;
  while (total < sizeof req - 1 && !__atomic_load_n(&fsh_inspect_stopping, __ATOMIC_ACQUIRE) && fsh_now() < deadline) {
    ssize_t n = recv(c, req + total, sizeof req - 1 - total, 0);
    if (n > 0) {
      if (memchr(req + total, 0, (size_t)n) != NULL) {
        const char *msg = "bad request\n";
        fsh_inspect_reply(c, "400 Bad Request", "text/plain; charset=utf-8", msg, strlen(msg));
        return;
      }
      total += (size_t)n;
      req[total] = 0;
      if (strstr(req, "\r\n\r\n") || strstr(req, "\n\n")) {
        complete = 1;
        break;
      }
      continue;
    }
    if (n < 0 && errno == EINTR) continue;
    break;
  }
  if (total == 0) return;
  if (!complete) {
    if (total == sizeof req - 1) {
      const char *msg = "request header fields too large\n";
      fsh_inspect_reply(c, "431 Request Header Fields Too Large", "text/plain; charset=utf-8", msg, strlen(msg));
    }
    return;
  }
  req[total] = 0;
  if (!fsh_inspect_host_ok(req)) {
    const char *msg = "forbidden host\n";
    fsh_inspect_reply(c, "403 Forbidden", "text/plain; charset=utf-8", msg, strlen(msg));
    return;
  }
  if (strncmp(req, "GET ", 4) != 0) {
    const char *msg = "method not allowed\n";
    fsh_inspect_reply(c, "405 Method Not Allowed", "text/plain; charset=utf-8", msg, strlen(msg));
    return;
  }
  char *path = req + 4;
  char *end = path;
  while (*end && *end != ' ' && *end != '?' && *end != '\r' && *end != '\n') end++;
  *end = 0;
  if (strcmp(path, "/") == 0) {
    char *html = fsh_tasks_html();
    fsh_inspect_reply(c, "200 OK", "text/html; charset=utf-8", html ? html : "", html ? strlen(html) : 0);
    free(html);
  } else if (strcmp(path, "/tasks.json") == 0 || strcmp(path, "/json") == 0) {
    char *json = fsh_rt_tasks_json();
    fsh_inspect_reply(c, "200 OK", "application/json", json ? json : "[]", json ? strlen(json) : 2);
    free(json);
  } else if (strcmp(path, "/tasks") == 0 || strcmp(path, "/text") == 0) {
    char *text = fsh_rt_tasks_table();
    fsh_inspect_reply(c, "200 OK", "text/plain; charset=utf-8", text ? text : "", text ? strlen(text) : 0);
    free(text);
  } else {
    const char *msg = "not found\n";
    fsh_inspect_reply(c, "404 Not Found", "text/plain; charset=utf-8", msg, strlen(msg));
  }
}

// Runs on a dedicated thread outside the worker pool so the inspector stays reachable even when
// every Fish worker is blocked.
static void *fsh_inspector_loop(void *arg) {
  (void)arg;
  while (!__atomic_load_n(&fsh_inspect_stopping, __ATOMIC_ACQUIRE)) {
    struct pollfd fds[2];
    fds[0].fd = fsh_inspect_fd;
    fds[0].events = POLLIN;
    fds[0].revents = 0;
    fds[1].fd = fsh_inspect_pipe[0];
    fds[1].events = POLLIN;
    fds[1].revents = 0;
    int r = poll(fds, 2, -1);
    if (r < 0) {
      if (errno == EINTR) continue;
      break;
    }
    if (fds[1].revents & (POLLIN | POLLHUP | POLLERR)) break;
    if (fds[0].revents & POLLIN) {
      while (!__atomic_load_n(&fsh_inspect_stopping, __ATOMIC_ACQUIRE)) {
        int c = FSH_ACCEPT(fsh_inspect_fd, NULL, NULL);
        if (c < 0) {
          if (errno == EINTR || errno == ECONNABORTED || errno == EPROTO) continue;
          break;
        }
        int fl = fcntl(c, F_GETFL, 0);
        if (fl >= 0) fcntl(c, F_SETFL, fl & ~O_NONBLOCK);
        fcntl(c, F_SETFD, FD_CLOEXEC);
        fsh_inspect_handle(c);
        shutdown(c, SHUT_WR);
        close(c);
      }
    }
  }
  return NULL;
}

static int fsh_inspect_parse_port(const char *s, int *out) {
  if (!s || !s[0]) return 0;
  long v = 0;
  for (const char *p = s; *p; p++) {
    if (*p < '0' || *p > '9') return 0;
    v = v * 10 + (*p - '0');
    if (v > 65535) return 0;
  }
  *out = (int)v;
  return 1;
}

static void fsh_inspector_start(void) {
  const char *spec = getenv("FISH_INSPECT");
  if (!spec || !spec[0] || strcmp(spec, "0") == 0 || strcmp(spec, "false") == 0) return;
  char host[64] = "127.0.0.1";
  int port = 9229;
  if (strcmp(spec, "1") == 0 || strcmp(spec, "true") == 0) {
    // Default loopback address and port.
  } else if (fsh_inspect_parse_port(spec, &port)) {
    // Port-only shorthand binds loopback.
  } else {
    const char *colon = strrchr(spec, ':');
    if (!colon || colon == spec || (size_t)(colon - spec) >= sizeof host || !fsh_inspect_parse_port(colon + 1, &port)) {
      fprintf(stderr, "fish inspector: invalid FISH_INSPECT '%s' (expected 1, <port>, or <host>:<port>)\n", spec);
      return;
    }
    memcpy(host, spec, (size_t)(colon - spec));
    host[colon - spec] = 0;
    if (strcmp(host, "localhost") == 0) strcpy(host, "127.0.0.1");
  }
  struct sockaddr_in addr;
  memset(&addr, 0, sizeof addr);
  addr.sin_family = AF_INET;
  addr.sin_port = htons((uint16_t)port);
  if (inet_pton(AF_INET, host, &addr.sin_addr) != 1) {
    fprintf(stderr, "fish inspector: invalid FISH_INSPECT host '%s'\n", host);
    return;
  }
  if (pipe(fsh_inspect_pipe) != 0) {
    fprintf(stderr, "fish inspector: failed to create wakeup pipe\n");
    return;
  }
  fcntl(fsh_inspect_pipe[0], F_SETFD, FD_CLOEXEC);
  fcntl(fsh_inspect_pipe[1], F_SETFD, FD_CLOEXEC);
  fcntl(fsh_inspect_pipe[0], F_SETFL, O_NONBLOCK);
  fcntl(fsh_inspect_pipe[1], F_SETFL, O_NONBLOCK);
  int fd = socket(AF_INET, SOCK_STREAM | FSH_SOCK_CLOEXEC, 0);
  if (fd < 0) {
    fprintf(stderr, "fish inspector: failed to create socket\n");
    close(fsh_inspect_pipe[0]);
    close(fsh_inspect_pipe[1]);
    fsh_inspect_pipe[0] = fsh_inspect_pipe[1] = -1;
    return;
  }
  fcntl(fd, F_SETFD, FD_CLOEXEC);
  fcntl(fd, F_SETFL, O_NONBLOCK);
  int on = 1;
  setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, sizeof on);
  if (bind(fd, (struct sockaddr *)&addr, sizeof addr) != 0 || listen(fd, 16) != 0) {
    fprintf(stderr, "fish inspector: failed to listen on %s:%d (%s)\n", host, port, strerror(errno));
    close(fd);
    close(fsh_inspect_pipe[0]);
    close(fsh_inspect_pipe[1]);
    fsh_inspect_pipe[0] = fsh_inspect_pipe[1] = -1;
    return;
  }
  socklen_t alen = sizeof addr;
  int bound = port;
  if (getsockname(fd, (struct sockaddr *)&addr, &alen) == 0) bound = ntohs(addr.sin_port);
  snprintf(fsh_inspect_host, sizeof fsh_inspect_host, "%s", host);
  __atomic_store_n(&fsh_inspect_stopping, 0, __ATOMIC_RELEASE);
  fsh_inspect_fd = fd;
  if (pthread_create(&fsh_inspect_thread, NULL, fsh_inspector_loop, NULL) != 0) {
    close(fd);
    close(fsh_inspect_pipe[0]);
    close(fsh_inspect_pipe[1]);
    fsh_inspect_fd = fsh_inspect_pipe[0] = fsh_inspect_pipe[1] = -1;
    return;
  }
  fsh_inspect_running = 1;
  if ((ntohl(addr.sin_addr.s_addr) >> 24) != 127) {
    fprintf(stderr, "fish inspector: warning: binding non-loopback address %s:%d without authentication\n", host, bound);
  }
  fprintf(stderr, "fish inspector listening on http://%s:%d\n", host, bound);
  fflush(stderr);
}

static void fsh_inspector_stop(int detach) {
  if (!fsh_inspect_running) return;
  __atomic_store_n(&fsh_inspect_stopping, 1, __ATOMIC_RELEASE);
  char b = 1;
  ssize_t ignored = write(fsh_inspect_pipe[1], &b, 1);
  (void)ignored;
  if (detach) {
    pthread_detach(fsh_inspect_thread);
  } else {
    pthread_join(fsh_inspect_thread, NULL);
    close(fsh_inspect_fd);
    close(fsh_inspect_pipe[0]);
    close(fsh_inspect_pipe[1]);
    fsh_inspect_fd = fsh_inspect_pipe[0] = fsh_inspect_pipe[1] = -1;
  }
  fsh_inspect_running = 0;
}

#ifdef FSH_PROFILE
// Sampling profiler: a dedicated sampler thread sends SIGPROF to registered threads (main,
// async workers, and blocking pool threads). Each target's async-signal-safe handler walks its
// own fsh_rt_frames shadow stack into a lock-free ring buffer; the sampler drains the ring into
// an aggregated stack table and writes a folded-stack or interactive SVG flame graph on exit.
#define FSH_PROF_MAX_THREADS 1024
#define FSH_PROF_MAX_DEPTH 64
#define FSH_PROF_RING 4096

typedef struct {
  pthread_t tid;
  int32_t active;
} fsh_prof_slot;

typedef struct {
  int32_t depth;
  const char *names[FSH_PROF_MAX_DEPTH];
} fsh_prof_sample;

typedef struct {
  char *stack;
  uint64_t hash;
  uint64_t count;
} fsh_prof_entry;

static pthread_mutex_t fsh_prof_lock = PTHREAD_MUTEX_INITIALIZER;
// Held while the sampler adds to the stack table, so a served profile reads it whole.
static pthread_mutex_t fsh_prof_table_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t fsh_prof_cond = PTHREAD_COND_INITIALIZER;
static fsh_prof_slot fsh_prof_slots[FSH_PROF_MAX_THREADS];
// Separate 16 KB state array so fsh_prof_drain avoids scanning 2+ MB of sample payloads per tick.
static int32_t fsh_prof_states[FSH_PROF_RING];
static fsh_prof_sample fsh_prof_ring[FSH_PROF_RING];
static uint64_t fsh_prof_write = 0;
static int32_t fsh_prof_enabled = 0;
static int32_t fsh_prof_stopping = 0;
static int32_t fsh_prof_in_flight = 0;
static int32_t fsh_prof_started = 0;
static int fsh_prof_main_slot = -1;
static int64_t fsh_prof_hz = 997;
static int64_t fsh_prof_threads_seen = 0;
static char fsh_prof_out[1024] = "fish-profile.svg";
static pthread_t fsh_prof_thread;
static fsh_prof_entry *fsh_prof_entries = NULL;
static size_t fsh_prof_cap = 0;
static size_t fsh_prof_count = 0;
static uint64_t fsh_prof_total = 0;

static int fsh_prof_is_active(void) {
  return __atomic_load_n(&fsh_prof_enabled, __ATOMIC_ACQUIRE) != 0;
}

static int fsh_prof_register(void) {
  if (!__atomic_load_n(&fsh_prof_started, __ATOMIC_ACQUIRE) && !__atomic_load_n(&fsh_prof_enabled, __ATOMIC_ACQUIRE)) {
    // Allow main thread registration during constructor before fsh_prof_started flips to 1.
    if (fsh_prof_main_slot != -2) return -1;
  }
  // Force macOS Mach-O lazy TLV allocation on this thread before SIGPROF can arrive here.
  (void)__atomic_load_n(&fsh_rt_frames, __ATOMIC_RELAXED);
  pthread_mutex_lock(&fsh_prof_lock);
  int found = -1;
  for (int i = 0; i < FSH_PROF_MAX_THREADS; i++) {
    if (!fsh_prof_slots[i].active) {
      fsh_prof_slots[i].tid = pthread_self();
      fsh_prof_slots[i].active = 1;
      __atomic_fetch_add(&fsh_prof_threads_seen, 1, __ATOMIC_RELAXED);
      found = i;
      break;
    }
  }
  pthread_mutex_unlock(&fsh_prof_lock);
  return found;
}

static void fsh_prof_unregister(int slot) {
  if (slot < 0 || slot >= FSH_PROF_MAX_THREADS) return;
  pthread_mutex_lock(&fsh_prof_lock);
  fsh_prof_slots[slot].active = 0;
  pthread_mutex_unlock(&fsh_prof_lock);
}

static void fsh_prof_handler(int sig) {
  (void)sig;
  int saved_errno = errno;
  __atomic_fetch_add(&fsh_prof_in_flight, 1, __ATOMIC_SEQ_CST);
  if (__atomic_load_n(&fsh_prof_enabled, __ATOMIC_SEQ_CST)) {
    fsh_frame *f = __atomic_load_n(&fsh_rt_frames, __ATOMIC_RELAXED);
    __atomic_signal_fence(__ATOMIC_ACQUIRE);
    if (f) {
      const char *tmp[FSH_PROF_MAX_DEPTH];
      int32_t depth = 0;
      while (f && depth < FSH_PROF_MAX_DEPTH) {
        tmp[depth++] = f->name ? f->name : "<unknown>";
        f = f->prev;
      }
      if (depth > 0) {
        uint64_t idx = __atomic_fetch_add(&fsh_prof_write, 1, __ATOMIC_RELAXED) & (FSH_PROF_RING - 1);
        int32_t expected = 0;
        if (__atomic_compare_exchange_n(&fsh_prof_states[idx], &expected, 1, 0, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) {
          fsh_prof_ring[idx].depth = depth;
          for (int32_t i = 0; i < depth; i++) fsh_prof_ring[idx].names[i] = tmp[depth - 1 - i];
          __atomic_store_n(&fsh_prof_states[idx], 2, __ATOMIC_RELEASE);
        }
      }
    }
  }
  __atomic_fetch_sub(&fsh_prof_in_flight, 1, __ATOMIC_SEQ_CST);
  errno = saved_errno;
}

static uint64_t fsh_prof_hash(const char *s) {
  uint64_t h = 14695981039346656037ULL;
  for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
    h ^= (uint64_t)*p;
    h *= 1099511628211ULL;
  }
  return h;
}

static void fsh_prof_table_grow(void) {
  size_t new_cap = fsh_prof_cap ? fsh_prof_cap * 2 : 256;
  fsh_prof_entry *next = calloc(new_cap, sizeof(fsh_prof_entry));
  if (!next) return;
  for (size_t i = 0; i < fsh_prof_cap; i++) {
    if (!fsh_prof_entries[i].stack) continue;
    size_t mask = new_cap - 1;
    size_t pos = (size_t)(fsh_prof_entries[i].hash & mask);
    while (next[pos].stack) pos = (pos + 1) & mask;
    next[pos] = fsh_prof_entries[i];
  }
  free(fsh_prof_entries);
  fsh_prof_entries = next;
  fsh_prof_cap = new_cap;
}

static void fsh_prof_record(const char *const *names, int32_t depth) {
  size_t len = 0;
  for (int32_t i = 0; i < depth; i++) len += strlen(names[i]) + (i > 0 ? 1 : 0);
  char *stack = malloc(len + 1);
  if (!stack) return;
  char *w = stack;
  for (int32_t i = 0; i < depth; i++) {
    if (i > 0) *w++ = ';';
    size_t n = strlen(names[i]);
    memcpy(w, names[i], n);
    w += n;
  }
  *w = 0;
  uint64_t h = fsh_prof_hash(stack);
  if (fsh_prof_count * 2 >= fsh_prof_cap) fsh_prof_table_grow();
  if (!fsh_prof_entries || fsh_prof_cap == 0) { free(stack); return; }
  size_t mask = fsh_prof_cap - 1;
  size_t pos = (size_t)(h & mask);
  size_t checked = 0;
  while (fsh_prof_entries[pos].stack) {
    if (fsh_prof_entries[pos].hash == h && strcmp(fsh_prof_entries[pos].stack, stack) == 0) {
      fsh_prof_entries[pos].count++;
      fsh_prof_total++;
      free(stack);
      return;
    }
    if (++checked >= fsh_prof_cap) { free(stack); return; }
    pos = (pos + 1) & mask;
  }
  if (fsh_prof_count + 1 >= fsh_prof_cap) { free(stack); return; }
  fsh_prof_entries[pos].stack = stack;
  fsh_prof_entries[pos].hash = h;
  fsh_prof_entries[pos].count = 1;
  fsh_prof_count++;
  fsh_prof_total++;
}

static void fsh_prof_drain(void) {
  pthread_mutex_lock(&fsh_prof_table_lock);
  for (size_t i = 0; i < FSH_PROF_RING; i++) {
    if (__atomic_load_n(&fsh_prof_states[i], __ATOMIC_ACQUIRE) == 2) {
      int32_t d = fsh_prof_ring[i].depth;
      const char *names[FSH_PROF_MAX_DEPTH];
      if (d > FSH_PROF_MAX_DEPTH) d = FSH_PROF_MAX_DEPTH;
      for (int32_t k = 0; k < d; k++) names[k] = fsh_prof_ring[i].names[k];
      __atomic_store_n(&fsh_prof_states[i], 0, __ATOMIC_RELEASE);
      if (d > 0) fsh_prof_record(names, d);
    }
  }
  pthread_mutex_unlock(&fsh_prof_table_lock);
}

static void *fsh_prof_sampler(void *arg) {
  (void)arg;
  sigset_t mask;
  sigemptyset(&mask);
  sigaddset(&mask, SIGPROF);
  pthread_sigmask(SIG_BLOCK, &mask, NULL);
  int64_t step_ns = 1000000000LL / fsh_prof_hz;
  if (step_ns < 100000LL) step_ns = 100000LL;
  for (;;) {
    pthread_mutex_lock(&fsh_prof_lock);
    if (fsh_prof_stopping) {
      pthread_mutex_unlock(&fsh_prof_lock);
      break;
    }
    struct timespec until;
    clock_gettime(CLOCK_REALTIME, &until);
    until.tv_nsec += (long)step_ns;
    until.tv_sec += until.tv_nsec / 1000000000L;
    until.tv_nsec %= 1000000000L;
    pthread_cond_timedwait(&fsh_prof_cond, &fsh_prof_lock, &until);
    if (fsh_prof_stopping) {
      pthread_mutex_unlock(&fsh_prof_lock);
      break;
    }
    // Hold fsh_prof_lock while sending SIGPROF so no registered thread can unregister and exit
    // before pthread_kill runs; the handler never acquires fsh_prof_lock.
    for (int i = 0; i < FSH_PROF_MAX_THREADS; i++) {
      if (fsh_prof_slots[i].active) pthread_kill(fsh_prof_slots[i].tid, SIGPROF);
    }
    pthread_mutex_unlock(&fsh_prof_lock);
    fsh_prof_drain();
  }
  return NULL;
}

// Orders '\0' < ';' < all other bytes so children ("foo;bar") always sort immediately after their
// parent ("foo") rather than being split by sibling names like "foo2" or "foo.bar".
static int fsh_prof_entry_cmp(const void *a, const void *b) {
  const unsigned char *p = (const unsigned char *)((const fsh_prof_entry *)a)->stack;
  const unsigned char *q = (const unsigned char *)((const fsh_prof_entry *)b)->stack;
  while (*p && *p == *q) { p++; q++; }
  int ca = *p == 0 ? 0 : *p == ';' ? 1 : (int)*p + 2;
  int cb = *q == 0 ? 0 : *q == ';' ? 1 : (int)*q + 2;
  return ca < cb ? -1 : ca > cb ? 1 : 0;
}

static void fsh_buf_xml(fsh_buf *b, const char *s) {
  if (!s) return;
  for (const char *p = s; *p; p++) {
    if (*p == '&') fsh_buf_puts(b, "&amp;");
    else if (*p == '<') fsh_buf_puts(b, "&lt;");
    else if (*p == '>') fsh_buf_puts(b, "&gt;");
    else if (*p == '"') fsh_buf_puts(b, "&quot;");
    else if (*p == '\'') fsh_buf_puts(b, "&apos;");
    else fsh_buf_putn(b, p, 1);
  }
}

typedef struct {
  int32_t depth;
  uint64_t x_start;
  uint64_t samples;
  char *name;
} fsh_fg_rect;

typedef struct {
  char *name;
  uint64_t x_start;
  uint64_t samples;
} fsh_fg_open;

static void fsh_fg_push_rect(fsh_fg_rect **rects, size_t *count, size_t *cap, int32_t depth, uint64_t x_start, uint64_t samples, const char *name) {
  if (!name) return;
  if (*count == *cap) {
    size_t ncap = *cap ? *cap * 2 : 128;
    fsh_fg_rect *next = realloc(*rects, ncap * sizeof(fsh_fg_rect));
    if (!next) return;
    *rects = next;
    *cap = ncap;
  }
  char *copy = strdup(name);
  if (!copy) return;
  (*rects)[(*count)++] = (fsh_fg_rect){ depth, x_start, samples, copy };
}

static int fsh_prof_write_svg(FILE *fp, const fsh_prof_entry *sorted, size_t n, uint64_t total) {
  fsh_fg_rect *rects = NULL;
  size_t rcount = 0, rcap = 0;
  fsh_fg_open open[FSH_PROF_MAX_DEPTH];
  int32_t open_depth = 0;
  int32_t max_depth = 0;
  uint64_t cursor = 0;

  if (total > 0) {
    fsh_fg_push_rect(&rects, &rcount, &rcap, 0, 0, total, "all");
  }
  for (size_t i = 0; i < n; i++) {
    const char *parts[FSH_PROF_MAX_DEPTH];
    size_t plen[FSH_PROF_MAX_DEPTH];
    int32_t depth = 0;
    const char *p = sorted[i].stack;
    while (*p && depth < FSH_PROF_MAX_DEPTH) {
      const char *semi = strchr(p, ';');
      parts[depth] = p;
      plen[depth] = semi ? (size_t)(semi - p) : strlen(p);
      depth++;
      if (!semi) break;
      p = semi + 1;
    }
    if (depth > max_depth) max_depth = depth;
    int32_t common = 0;
    while (common < open_depth && common < depth &&
           strlen(open[common].name) == plen[common] &&
           memcmp(open[common].name, parts[common], plen[common]) == 0) {
      common++;
    }
    for (int32_t d = open_depth - 1; d >= common; d--) {
      fsh_fg_push_rect(&rects, &rcount, &rcap, d + 1, open[d].x_start, open[d].samples, open[d].name);
      free(open[d].name);
    }
    for (int32_t d = 0; d < common; d++) open[d].samples += sorted[i].count;
    int32_t opened = common;
    for (int32_t d = common; d < depth; d++) {
      char *copy = malloc(plen[d] + 1);
      if (!copy) break;
      memcpy(copy, parts[d], plen[d]);
      copy[plen[d]] = 0;
      open[d] = (fsh_fg_open){ copy, cursor, sorted[i].count };
      opened = d + 1;
    }
    open_depth = opened;
    cursor += sorted[i].count;
  }
  for (int32_t d = open_depth - 1; d >= 0; d--) {
    fsh_fg_push_rect(&rects, &rcount, &rcap, d + 1, open[d].x_start, open[d].samples, open[d].name);
    free(open[d].name);
  }

  int width = 1200;
  int pad = 10;
  int frame_h = 18;
  int header_h = 46;
  int footer_h = 26;
  int inner_w = width - pad * 2;
  int height = header_h + footer_h + (max_depth + 2) * frame_h;
  int base_y = height - footer_h;

  fsh_buf b = { NULL, 0, 0, 0 };
  fsh_buf_printf(&b,
    "<?xml version=\"1.0\" standalone=\"no\"?>\n"
    "<svg version=\"1.1\" width=\"%d\" height=\"%d\" viewBox=\"0 0 %d %d\" xmlns=\"http://www.w3.org/2000/svg\">\n"
    "<style>"
    "text{font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:12px;fill:#111}"
    ".fg{cursor:pointer}.fg:hover rect{stroke:#111;stroke-width:0.8}"
    "</style>\n"
    "<rect width=\"100%%\" height=\"100%%\" fill=\"#f8f8f5\"/>\n"
    "<text x=\"%d\" y=\"24\" style=\"font-size:16px;font-weight:bold\">Fish Flame Graph (%llu sample%s)</text>\n"
    "<text id=\"reset\" x=\"%d\" y=\"24\" text-anchor=\"end\" style=\"cursor:pointer;fill:#444;display:none\">Reset Zoom</text>\n",
    width, height, width, height, pad, (unsigned long long)total, total == 1 ? "" : "s", width - pad);

  if (total == 0) {
    fsh_buf_printf(&b, "<text x=\"%d\" y=\"%d\">No stack samples collected.</text>\n", pad, header_h + 18);
  } else {
    for (size_t i = 0; i < rcount; i++) {
      double x = pad + ((double)rects[i].x_start / (double)total) * inner_w;
      double w = ((double)rects[i].samples / (double)total) * inner_w;
      if (w < 0.1) continue;
      int y = base_y - (rects[i].depth + 1) * frame_h;
      double pct = 100.0 * (double)rects[i].samples / (double)total;
      uint64_t h = fsh_prof_hash(rects[i].name);
      int cr = rects[i].depth == 0 ? 225 : (int)(205 + (h % 50));
      int cg = rects[i].depth == 0 ? 190 : (int)(85 + ((h >> 8) % 125));
      int cb = rects[i].depth == 0 ? 140 : (int)(25 + ((h >> 16) % 55));
      fsh_buf_printf(&b, "<g class=\"fg\" data-x=\"%.6f\" data-w=\"%.6f\" data-d=\"%d\"><title>",
        (double)rects[i].x_start / (double)total, (double)rects[i].samples / (double)total, rects[i].depth);
      fsh_buf_xml(&b, rects[i].name);
      fsh_buf_printf(&b, " (%llu sample%s, %.2f%%)</title>", (unsigned long long)rects[i].samples, rects[i].samples == 1 ? "" : "s", pct);
      fsh_buf_printf(&b, "<rect x=\"%.2f\" y=\"%d\" width=\"%.2f\" height=\"%d\" rx=\"2\" fill=\"rgb(%d,%d,%d)\"/>",
        x, y, w > 1.0 ? w - 0.5 : w, frame_h - 1, cr, cg, cb);
      int max_chars = (int)((w - 6.0) / 7.2);
      fsh_buf_printf(&b, "<text x=\"%.2f\" y=\"%d\">", x + 3.0, y + 13);
      if (max_chars >= 3) {
        size_t nlen = strlen(rects[i].name);
        if ((int)nlen <= max_chars) {
          fsh_buf_xml(&b, rects[i].name);
        } else {
          char cut[128];
          int keep = max_chars - 2;
          if (keep > (int)sizeof cut - 4) keep = (int)sizeof cut - 4;
          if (keep < 1) keep = 1;
          while (keep > 0 && ((unsigned char)rects[i].name[keep] & 0xC0) == 0x80) keep--;
          memcpy(cut, rects[i].name, (size_t)keep);
          cut[keep] = '.';
          cut[keep + 1] = '.';
          cut[keep + 2] = 0;
          fsh_buf_xml(&b, cut);
        }
      }
      fsh_buf_puts(&b, "</text></g>\n");
    }
  }

  fsh_buf_printf(&b,
    "<script><![CDATA[\n"
    "(function(){\n"
    "var pad=%d,iw=%d,gs=document.getElementsByClassName('fg'),rst=document.getElementById('reset');\n"
    "function zoom(zx,zw){\n"
    "  rst.style.display=(zx>0||zw<1)?'block':'none';\n"
    "  for(var i=0;i<gs.length;i++){\n"
    "    var g=gs[i],x=parseFloat(g.getAttribute('data-x')),w=parseFloat(g.getAttribute('data-w'));\n"
    "    var x0=Math.max(x,zx),x1=Math.min(x+w,zx+zw);\n"
    "    if(x1<=x0){g.style.display='none';continue;}\n"
    "    g.style.display='';\n"
    "    var px=pad+((x0-zx)/zw)*iw,pw=((x1-x0)/zw)*iw;\n"
    "    var r=g.getElementsByTagName('rect')[0],t=g.getElementsByTagName('text')[0];\n"
    "    r.setAttribute('x',px.toFixed(2));r.setAttribute('width',Math.max(0.5,pw-0.5).toFixed(2));\n"
    "    t.setAttribute('x',(px+3).toFixed(2));\n"
    "  }\n"
    "}\n"
    "for(var i=0;i<gs.length;i++){gs[i].addEventListener('click',function(){zoom(parseFloat(this.getAttribute('data-x')),parseFloat(this.getAttribute('data-w')));});}\n"
    "rst.addEventListener('click',function(){zoom(0,1);});\n"
    "})();\n"
    "]]></script>\n</svg>\n", pad, inner_w);

  int ok = !b.failed && b.data != NULL && fwrite(b.data, 1, b.len, fp) == b.len;
  free(b.data);
  for (size_t i = 0; i < rcount; i++) free(rects[i].name);
  free(rects);
  return ok;
}

// A served CPU profile: the samples taken between a mark and now, in pprof's format. Each frame
// is a function and a location of its own, numbered by its name's place in the string table, as
// the shadow stack names functions with no lines. The mark copies the counts, keyed by the stack
// strings, which the table keeps for the life of the program.
typedef struct { size_t count; const char **stacks; uint64_t *counts; } fsh_prof_mark;

void *fsh_rt_pprof_cpu_mark(void) {
  if (!fsh_prof_is_active()) return NULL;
  fsh_prof_mark *m = calloc(1, sizeof *m);
  if (!m) return NULL;
  pthread_mutex_lock(&fsh_prof_table_lock);
  m->stacks = calloc(fsh_prof_count + 1, sizeof(char *));
  m->counts = calloc(fsh_prof_count + 1, sizeof(uint64_t));
  for (size_t i = 0; m->stacks && m->counts && i < fsh_prof_cap; i++) {
    if (!fsh_prof_entries[i].stack) continue;
    m->stacks[m->count] = fsh_prof_entries[i].stack;
    m->counts[m->count++] = fsh_prof_entries[i].count;
  }
  pthread_mutex_unlock(&fsh_prof_table_lock);
  return m;
}

// ponytail: each stack's count before the mark is found by a scan of the mark; sort both by
// pointer if profiles with tens of thousands of stacks are served.
fsh_pb *fsh_rt_pprof_cpu(fsh_prof_mark *m, int64_t *length) {
  fsh_pb *out = fsh_xcalloc(1, sizeof *out);
  fsh_pb msg = { 0 }, inner = { 0 };
  fsh_pb_strings strings = { 0 };
  fsh_pb_string(&strings, "", 0);
  int64_t samples = fsh_pb_string(&strings, "samples", 7), count = fsh_pb_string(&strings, "count", 5);
  int64_t cpu = fsh_pb_string(&strings, "cpu", 3), nanoseconds = fsh_pb_string(&strings, "nanoseconds", 11);
  fsh_pb_int(&msg, 1, (uint64_t)samples);
  fsh_pb_int(&msg, 2, (uint64_t)count);
  fsh_pb_sub(out, 1, &msg);
  fsh_pb_int(&msg, 1, (uint64_t)cpu);
  fsh_pb_int(&msg, 2, (uint64_t)nanoseconds);
  fsh_pb_sub(out, 1, &msg);
  uint64_t period = 1000000000ULL / (uint64_t)fsh_prof_hz;
  // Which names have their function and location written, by string index.
  uint8_t *written = NULL;
  size_t written_cap = 0;
  pthread_mutex_lock(&fsh_prof_table_lock);
  for (size_t i = 0; i < fsh_prof_cap; i++) {
    const char *stack = fsh_prof_entries[i].stack;
    if (!stack) continue;
    uint64_t n = fsh_prof_entries[i].count;
    for (size_t j = 0; m && j < m->count; j++) if (m->stacks[j] == stack) n -= m->counts[j];
    if (n == 0) continue;
    // The stack is written outermost first, and a sample lists its locations innermost first.
    int64_t ids[FSH_PROF_MAX_DEPTH];
    int32_t depth = 0;
    for (const char *p = stack; *p && depth < FSH_PROF_MAX_DEPTH;) {
      const char *semi = strchr(p, ';');
      size_t len = semi ? (size_t)(semi - p) : strlen(p);
      int64_t id = fsh_pb_string(&strings, p, len);
      if ((size_t)id >= written_cap) {
        size_t cap = written_cap ? written_cap : 64;
        while (cap <= (size_t)id) cap *= 2;
        uint8_t *grown = realloc(written, cap);
        if (!grown) break;
        memset(grown + written_cap, 0, cap - written_cap);
        written = grown;
        written_cap = cap;
      }
      if (!written[id]) {
        written[id] = 1;
        fsh_pb_int(&msg, 1, (uint64_t)id);
        fsh_pb_int(&msg, 2, (uint64_t)id);
        fsh_pb_int(&msg, 3, (uint64_t)id);
        fsh_pb_sub(out, 5, &msg);
        fsh_pb_int(&inner, 1, (uint64_t)id);
        fsh_pb_int(&msg, 1, (uint64_t)id);
        fsh_pb_sub(&msg, 4, &inner);
        fsh_pb_sub(out, 4, &msg);
      }
      ids[depth++] = id;
      if (!semi) break;
      p = semi + 1;
    }
    for (int32_t d = depth - 1; d >= 0; d--) fsh_pb_varint(&inner, (uint64_t)ids[d]);
    fsh_pb_sub(&msg, 1, &inner);
    fsh_pb_varint(&inner, n);
    fsh_pb_varint(&inner, n * period);
    fsh_pb_sub(&msg, 2, &inner);
    fsh_pb_sub(out, 2, &msg);
  }
  pthread_mutex_unlock(&fsh_prof_table_lock);
  fsh_pb_int(&msg, 1, (uint64_t)cpu);
  fsh_pb_int(&msg, 2, (uint64_t)nanoseconds);
  fsh_pb_sub(out, 11, &msg);
  fsh_pb_int(out, 12, period);
  fsh_pb_strings_write(out, &strings);
  free(written);
  free(msg.data);
  free(inner.data);
  if (m) {
    free(m->stacks);
    free(m->counts);
    free(m);
  }
  *length = (int64_t)out->length;
  return out;
}

static int fsh_prof_is_folded(const char *path) {
  size_t len = strlen(path);
  return (len >= 7 && strcmp(path + len - 7, ".folded") == 0) ||
         (len >= 4 && strcmp(path + len - 4, ".txt") == 0);
}

__attribute__((constructor)) static void fsh_prof_init(void) {
  const char *out = getenv("FISH_PROFILE");
  if (out && (strcmp(out, "0") == 0 || strcmp(out, "off") == 0 || strcmp(out, "false") == 0)) return;
  if (out && out[0] && strcmp(out, "1") != 0 && strcmp(out, "true") != 0) {
    int n = snprintf(fsh_prof_out, sizeof fsh_prof_out, "%s", out);
    if (n < 0 || (size_t)n >= sizeof fsh_prof_out) {
      fprintf(stderr, "fish profile: FISH_PROFILE path is too long (max %zu bytes)\n", sizeof fsh_prof_out - 1);
      return;
    }
  }
  const char *hz_env = getenv("FISH_PROFILE_HZ");
  if (hz_env && hz_env[0]) {
    char *end = NULL;
    long v = strtol(hz_env, &end, 10);
    if (end && *end == '\0' && v >= 10 && v <= 10000) fsh_prof_hz = v;
  }
  fsh_prof_main_slot = -2;
  fsh_prof_main_slot = fsh_prof_register();
  struct sigaction sa;
  memset(&sa, 0, sizeof sa);
  sa.sa_handler = fsh_prof_handler;
  sigemptyset(&sa.sa_mask);
  sa.sa_flags = SA_RESTART;
  if (sigaction(SIGPROF, &sa, NULL) != 0) {
    fsh_prof_unregister(fsh_prof_main_slot);
    fsh_prof_main_slot = -1;
    return;
  }
  __atomic_store_n(&fsh_prof_enabled, 1, __ATOMIC_SEQ_CST);
  if (pthread_create(&fsh_prof_thread, NULL, fsh_prof_sampler, NULL) != 0) {
    __atomic_store_n(&fsh_prof_enabled, 0, __ATOMIC_SEQ_CST);
    fsh_prof_unregister(fsh_prof_main_slot);
    fsh_prof_main_slot = -1;
    return;
  }
  __atomic_store_n(&fsh_prof_started, 1, __ATOMIC_RELEASE);
}

__attribute__((destructor)) static void fsh_prof_fini(void) {
  if (!__atomic_load_n(&fsh_prof_started, __ATOMIC_ACQUIRE)) return;
  __atomic_store_n(&fsh_prof_started, 0, __ATOMIC_RELEASE);
  pthread_mutex_lock(&fsh_prof_lock);
  fsh_prof_stopping = 1;
  pthread_cond_broadcast(&fsh_prof_cond);
  pthread_mutex_unlock(&fsh_prof_lock);
  pthread_join(fsh_prof_thread, NULL);
  __atomic_store_n(&fsh_prof_enabled, 0, __ATOMIC_SEQ_CST);
  for (int i = 0; i < 500 && __atomic_load_n(&fsh_prof_in_flight, __ATOMIC_SEQ_CST) > 0; i++) {
    struct timespec ts = { 0, 100000 };
    nanosleep(&ts, NULL);
  }
  signal(SIGPROF, SIG_IGN);
  fsh_prof_unregister(fsh_prof_main_slot);
  fsh_prof_drain();

  fsh_prof_entry *sorted = fsh_prof_count > 0 ? malloc(fsh_prof_count * sizeof(fsh_prof_entry)) : NULL;
  size_t n = 0;
  if (sorted) {
    for (size_t i = 0; i < fsh_prof_cap; i++) {
      if (fsh_prof_entries[i].stack) sorted[n++] = fsh_prof_entries[i];
    }
    if (n > 1) qsort(sorted, n, sizeof(fsh_prof_entry), fsh_prof_entry_cmp);
  }

  int flags = O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC;
#ifdef O_NOFOLLOW
  flags |= O_NOFOLLOW;
#endif
  int fd = open(fsh_prof_out, flags, 0600);
  FILE *fp = fd >= 0 ? fdopen(fd, "wb") : NULL;
  if (fd >= 0 && !fp) {
    int saved = errno;
    close(fd);
    errno = saved;
  }
  if (!fp) {
    fprintf(stderr, "fish profile: failed to write '%s' (%s)\n", fsh_prof_out, strerror(errno));
  } else {
    int ok = 1;
    if (fsh_prof_is_folded(fsh_prof_out)) {
      for (size_t i = 0; i < n; i++) {
        if (fprintf(fp, "%s %llu\n", sorted[i].stack, (unsigned long long)sorted[i].count) < 0) { ok = 0; break; }
      }
    } else {
      ok = fsh_prof_write_svg(fp, sorted, n, fsh_prof_total);
    }
    if (ferror(fp)) ok = 0;
    if (fclose(fp) != 0) ok = 0;
    if (!ok) {
      fprintf(stderr, "fish profile: failed to write '%s'\n", fsh_prof_out);
    } else {
      int64_t threads = __atomic_load_n(&fsh_prof_threads_seen, __ATOMIC_RELAXED);
      fprintf(stderr, "fish profile: %llu samples across %lld thread%s written to %s\n",
        (unsigned long long)fsh_prof_total, (long long)threads, threads == 1 ? "" : "s", fsh_prof_out);
    }
  }

  free(sorted);
  for (size_t i = 0; i < fsh_prof_cap; i++) free(fsh_prof_entries[i].stack);
  free(fsh_prof_entries);
  fsh_prof_entries = NULL;
  fsh_prof_cap = fsh_prof_count = 0;
}
#else
// A build without the CPU profiler has no samples to serve.
void *fsh_rt_pprof_cpu_mark(void) {
  return NULL;
}

void *fsh_rt_pprof_cpu(void *mark, int64_t *length) {
  (void)mark;
  *length = -1;
  return NULL;
}
#endif
