// An async main's top-level consts with effects, run by fsh_rt_run once its executor exists and
// main is queued, before any worker polls: run earlier, a timer or task they start would start a
// second runtime; main queued first runs ahead of what they spawn, as a module's top level does.
static void (*fsh_start_hook)(void);
void fsh_rt_on_start(void (*hook)(void)) {
  fsh_start_hook = hook;
}
static void fsh_run_start_hook(void) {
  if (fsh_start_hook) fsh_start_hook();
}

// Whether nothing keeps the program running once main has returned: its timer task is done, or was
// never claimed, one claimed but not yet registered being waited for, and so is every started task.
static int fsh_nothing_left(void) {
  int32_t claimed = __atomic_load_n(&fsh_timeouts_claimed, __ATOMIC_ACQUIRE);
  int done = fsh_timeouts_task ? __atomic_load_n(&fsh_timeouts_task->state, __ATOMIC_ACQUIRE) == FSH_DONE : !claimed;
  return done && fsh_rt_started() == 0;
}

// Where an async main's output holds the exit code it gives, or -1 for a main giving none.
static int64_t fsh_main_code_at = -1;
void fsh_rt_main_code_at(int64_t at) {
  fsh_main_code_at = at;
}

// Runs beforeExit's listeners while the runtime still does, so what an async one starts is waited
// for, giving 0 once there are none to run.
static int fsh_before_exit(void) {
  if (!fsh_before_exit_waits()) return 0;
  if (fsh_main_code_at >= 0) fsh_rt_exit_code_set(1, *(int32_t *)((char *)fsh_output(fsh_main_task) + fsh_main_code_at));
  fsh_main_code_at = -1;
  fsh_exit_code_given = 1;
  while (fsh_exit_hook_next(1)) {}
  return 1;
}

// Single-threaded deterministic simulation executor: no worker, timer, reactor, or pool threads.
static int32_t fsh_sim_run(fsh_poll_fn poll, fsh_drop_fn drop, fsh_drop_fn drop_output, void *frame, int64_t frame_size, int64_t output_size, void *out, const char *name, const char *site) {
  fsh_sim_stopping = 0;
  fsh_main_task = fsh_rt_spawn(poll, drop, drop_output, frame, frame_size, output_size, name, site);
  fsh_run_start_hook();
  for (int phase = 0; phase < 2; phase++) {
    if (phase == 1) {
      if (fsh_panicked || fsh_main_task->outcome == 2) break;
      fsh_timeouts_main_returned();
    }
    for (;;) {
      if (fsh_panicked) break;
      fsh_sim_tick();
      if (phase == 0 && __atomic_load_n(&fsh_main_task->state, __ATOMIC_ACQUIRE) == FSH_DONE) break;
      if (phase == 1 && fsh_nothing_left()) {
        if (!fsh_before_exit()) break;
        continue;
      }
      fsh_sim_fire_due();
      if (fsh_sim_ready_count > 0) {
        // On real time, tasks run in the order they woke, as a native worker's queue runs them.
        // ponytail: taking the first shifts the rest; a ring buffer if thousands wait at once.
        fsh_task *t;
        if (fsh_sim_real) {
          t = fsh_sim_ready[0];
          memmove(fsh_sim_ready, fsh_sim_ready + 1, (size_t)(--fsh_sim_ready_count) * sizeof *fsh_sim_ready);
        } else {
          int64_t idx = (int64_t)(fsh_sim_next_u64(fsh_sim_sched_rng) % (uint64_t)fsh_sim_ready_count);
          t = fsh_sim_ready[idx];
          fsh_sim_ready[idx] = fsh_sim_ready[--fsh_sim_ready_count];
        }
        fsh_run(t);
        continue;
      }
      int64_t next_ns = 0;
      if (fsh_sim_next_event_ns(&next_ns)) {
        // On real time nothing is due before the next timer, so the thread sleeps until it, in
        // WASI's poll_oneoff.
        if (fsh_sim_real && next_ns > fsh_sim_now_ns) {
          int64_t wait = next_ns - fsh_sim_now_ns;
          struct timespec for_ = { (time_t)(wait / 1000000000), (long)(wait % 1000000000) };
          nanosleep(&for_, NULL);
          fsh_sim_tick();
        }
        if (next_ns > fsh_sim_now_ns) fsh_sim_now_ns = next_ns;
        fsh_sim_fire_due();
        continue;
      }
      if (phase == 0 && __atomic_load_n(&fsh_main_task->state, __ATOMIC_ACQUIRE) == FSH_DONE) break;
      if (phase == 1 && fsh_nothing_left()) {
        if (!fsh_before_exit()) break;
        continue;
      }
      if (fsh_sim_real) fputs("fish: deadlock: every task waits, and no timer or network event can wake one\n", stderr);
      else fprintf(stderr, "fish sim deadlock (seed %llu) at %lldms: no runnable tasks, timers, or network events\n",
        (unsigned long long)fsh_sim_seed_val, (long long)(fsh_sim_now_ns / 1000000));
      for (int sh = 0; sh < FSH_ALIVE_SHARDS; sh++) for (fsh_task *a = fsh_alive[sh].head; a; a = a->next) {
        const char *aw = a->awaiting ? a->awaiting : "idle";
        fprintf(stderr, "  task #%lld (%s): awaiting %s\n", (long long)a->id, a->name && a->name[0] ? a->name : "<anonymous>", aw);
      }
      fflush(stderr);
      fsh_abandoned = 1;
      exit(101);
    }
  }
  fsh_sim_stopping = 1;
  __atomic_store_n(&fsh_stopping, 1, __ATOMIC_SEQ_CST);
  fsh_sim_drain_events();
  fsh_timers_end();
  for (;;) {
    fsh_task *t = NULL;
    for (int sh = 0; sh < FSH_ALIVE_SHARDS && !t; sh++) t = fsh_alive[sh].head;
    if (!t) break;
    fsh_unlink(t);
    __atomic_store_n(&t->state, FSH_DONE, __ATOMIC_RELEASE);
    fsh_tasks_left++;
    fsh_rt_alloc_budget_drop(t->memory);
    t->drop(t->memory);
    if (t->joiner) fsh_task_release(t->joiner);
    t->joiner = NULL;
    fsh_task_release(t);
  }
  while (fsh_timeout_count > 0) {
    fsh_timeout t = fsh_timeout_take(0);
    ((void (*)(void *))t.vtable[0])(t.block);
  }
  free(fsh_timeouts);
  fsh_timeouts = NULL;
  fsh_timeout_capacity = 0;
  fsh_index_free(&fsh_timeout_places);
  if (fsh_timeouts_waiter) fsh_task_release(fsh_timeouts_waiter);
  if (fsh_timeouts_task) fsh_task_release(fsh_timeouts_task);
  fsh_timeouts_waiter = fsh_timeouts_task = NULL;
  fsh_sim_free_globals();
  if (fsh_panicked) {
    fsh_task_release(fsh_main_task);
    exit(101);
  }
  fsh_ended = 1;
  int32_t outcome = fsh_main_task->outcome;
  memcpy(out, fsh_output(fsh_main_task), output_size);
  fsh_main_task->outcome = 0;
  fsh_task_release(fsh_main_task);
  return outcome;
}

// The runtime started with no main task, for a library whose host calls in from its own threads:
// the workers, the reactor and the timer thread, once, left running until the process ends.
// ponytail: a panicking task here prints its message but nothing waits to end the process with
// 101, as a program's main thread does; give libraries a panic hook if that matters.
static pthread_once_t fsh_background_once = PTHREAD_ONCE_INIT;

// Rounds a positive quota / period pair up to whole CPUs without signed overflow, returning 0
// when either value is non-positive.
static __attribute__((unused)) int64_t fsh_quota_ceil(int64_t quota, int64_t period) {
  if (quota <= 0 || period <= 0) return 0;
  uint64_t q = (uint64_t)quota;
  uint64_t p = (uint64_t)period;
  return (int64_t)((q - 1) / p + 1);
}

// Parses a positive base-10 integer terminated by whitespace or end-of-string.
static __attribute__((unused)) int fsh_parse_positive_i64(const char *s, const char **rest, int64_t *out) {
  if (!s) return 0;
  while (*s == ' ' || *s == '\t') s++;
  if (*s < '0' || *s > '9') return 0;
  char *end = NULL;
  errno = 0;
  long long v = strtoll(s, &end, 10);
  if (end == s || errno != 0 || v <= 0) return 0;
  if (*end != '\0' && *end != ' ' && *end != '\t' && *end != '\n' && *end != '\r') return 0;
  *out = (int64_t)v;
  if (rest) *rest = end;
  return 1;
}

// Parses cgroup v2 `cpu.max` ("<quota> <period>" or "max <period>"), returning the rounded-up CPU
// limit or 0 when unlimited or unparseable.
static __attribute__((unused)) int64_t fsh_parse_cgroup_v2_cpu_max(const char *text) {
  if (!text) return 0;
  const char *p = text;
  while (*p == ' ' || *p == '\t') p++;
  if (strncmp(p, "max", 3) == 0 && (p[3] == '\0' || p[3] == ' ' || p[3] == '\t' || p[3] == '\n' || p[3] == '\r')) {
    return 0;
  }
  int64_t quota = 0;
  int64_t period = 0;
  if (!fsh_parse_positive_i64(p, &p, &quota)) return 0;
  if (!fsh_parse_positive_i64(p, &p, &period)) return 0;
  return fsh_quota_ceil(quota, period);
}

// Parses cgroup v1 `cpu.cfs_quota_us` and `cpu.cfs_period_us`, returning the rounded-up CPU limit
// or 0 when unlimited (e.g. "-1") or unparseable.
static __attribute__((unused)) int64_t fsh_parse_cgroup_v1_quota(const char *quota_text, const char *period_text) {
  int64_t quota = 0;
  int64_t period = 0;
  if (!fsh_parse_positive_i64(quota_text, NULL, &quota)) return 0;
  if (!fsh_parse_positive_i64(period_text, NULL, &period)) return 0;
  return fsh_quota_ceil(quota, period);
}

// Checks whether a comma-separated list [start, start + len) contains the exact token `token`.
static __attribute__((unused)) int fsh_has_csv_token(const char *start, size_t len, const char *token) {
  size_t tlen = strlen(token);
  size_t i = 0;
  while (i <= len) {
    size_t j = i;
    while (j < len && start[j] != ',') j++;
    if (j - i == tlen && memcmp(start + i, token, tlen) == 0) return 1;
    if (j >= len) break;
    i = j + 1;
  }
  return 0;
}

// Extracts the cgroup path from `/proc/self/cgroup` text: for v2 (`want_v2 != 0`), the "0::"
// unified entry; for v1 (`want_v2 == 0`), the entry whose controller list contains "cpu".
static __attribute__((unused)) int fsh_parse_proc_cgroup(const char *text, int want_v2, char *out, size_t out_cap) {
  if (!text || !out || out_cap == 0) return 0;
  const char *line = text;
  while (*line) {
    const char *nl = strchr(line, '\n');
    size_t llen = nl ? (size_t)(nl - line) : strlen(line);
    const char *c1 = memchr(line, ':', llen);
    if (c1) {
      size_t rem1 = llen - (size_t)(c1 + 1 - line);
      const char *c2 = memchr(c1 + 1, ':', rem1);
      if (c2) {
        int match = 0;
        if (want_v2) {
          match = (c1 - line == 1 && line[0] == '0' && c2 == c1 + 1);
        } else {
          match = fsh_has_csv_token(c1 + 1, (size_t)(c2 - (c1 + 1)), "cpu");
        }
        if (match) {
          const char *path = c2 + 1;
          size_t plen = llen - (size_t)(path - line);
          while (plen > 0 && (path[plen - 1] == '\r' || path[plen - 1] == '\n')) plen--;
          if (plen + 1 <= out_cap) {
            memcpy(out, path, plen);
            out[plen] = '\0';
            return 1;
          }
          return 0;
        }
      }
    }
    if (!nl) break;
    line = nl + 1;
  }
  return 0;
}

// Parses one line of `/proc/self/mountinfo`, extracting its root and mount point for either
// cgroup2 (`want_v2 != 0`) or a cgroup v1 mount with the "cpu" super-option (`want_v2 == 0`).
static __attribute__((unused)) int fsh_parse_mountinfo_line(const char *line, int want_v2, char *root_out, size_t root_cap, char *mount_out, size_t mount_cap) {
  if (!line || !root_out || !mount_out || root_cap == 0 || mount_cap == 0) return 0;
  const char *p = line;
  const char *root = NULL;
  size_t root_len = 0;
  const char *mnt = NULL;
  size_t mnt_len = 0;
  int field = 0;
  int after_dash = -1;
  const char *fs_type = NULL;
  size_t fs_len = 0;
  const char *super_opts = NULL;
  size_t super_len = 0;
  while (*p && *p != '\n' && *p != '\r') {
    while (*p == ' ' || *p == '\t') p++;
    if (!*p || *p == '\n' || *p == '\r') break;
    const char *tok = p;
    while (*p && *p != ' ' && *p != '\t' && *p != '\n' && *p != '\r') p++;
    size_t len = (size_t)(p - tok);
    if (after_dash < 0) {
      if (field == 3) {
        root = tok;
        root_len = len;
      } else if (field == 4) {
        mnt = tok;
        mnt_len = len;
      } else if (len == 1 && tok[0] == '-') {
        after_dash = 0;
      }
      field++;
    } else {
      if (after_dash == 0) {
        fs_type = tok;
        fs_len = len;
      } else if (after_dash == 2) {
        super_opts = tok;
        super_len = len;
      }
      after_dash++;
    }
  }
  if (!root || !mnt || !fs_type) return 0;
  if (want_v2) {
    if (fs_len != 7 || memcmp(fs_type, "cgroup2", 7) != 0) return 0;
  } else {
    if (fs_len != 6 || memcmp(fs_type, "cgroup", 6) != 0) return 0;
    if (!super_opts || !fsh_has_csv_token(super_opts, super_len, "cpu")) return 0;
  }
  if (root_len + 1 > root_cap || mnt_len + 1 > mount_cap) return 0;
  memcpy(root_out, root, root_len);
  root_out[root_len] = '\0';
  memcpy(mount_out, mnt, mnt_len);
  mount_out[mnt_len] = '\0';
  return 1;
}

// Strips a bind-mounted cgroup root prefix from a `/proc/self/cgroup` path when it matches.
static __attribute__((unused)) const char *fsh_strip_mount_root(const char *rel_path, const char *mount_root) {
  if (!rel_path || !rel_path[0]) return "/";
  if (!mount_root || !mount_root[0] || (mount_root[0] == '/' && mount_root[1] == '\0')) return rel_path;
  size_t rlen = strlen(mount_root);
  while (rlen > 1 && mount_root[rlen - 1] == '/') rlen--;
  if (strncmp(rel_path, mount_root, rlen) == 0) {
    if (rel_path[rlen] == '\0') return "/";
    if (rel_path[rlen] == '/') return rel_path + rlen;
  }
  return rel_path;
}

// Reads a small control file into `buf` (NUL-terminated), returning 1 on success.
static __attribute__((unused)) int fsh_read_small_file(const char *path, char *buf, size_t cap) {
  if (!path || !buf || cap == 0) return 0;
  FILE *f = fopen(path, "r");
  if (!f) return 0;
  size_t n = fread(buf, 1, cap - 1, f);
  int err = ferror(f);
  fclose(f);
  if (err) return 0;
  buf[n] = '\0';
  return 1;
}

// Builds `<mount_point><rel_path>` in `dir`, returning the normalized mount prefix length, or 0 on
// error.
static __attribute__((unused)) size_t fsh_join_cgroup_dir(const char *mount_point, const char *rel_path, char *dir, size_t dir_cap) {
  if (!mount_point || !mount_point[0] || !dir || dir_cap == 0) return 0;
  size_t mount_len = strlen(mount_point);
  while (mount_len > 1 && mount_point[mount_len - 1] == '/') mount_len--;
  if (mount_len >= dir_cap) return 0;
  memcpy(dir, mount_point, mount_len);
  dir[mount_len] = '\0';
  if (rel_path && rel_path[0]) {
    const char *sub = rel_path;
    while (*sub == '/') sub++;
    if (*sub) {
      int n = (mount_len == 1 && dir[0] == '/')
        ? snprintf(dir + mount_len, dir_cap - mount_len, "%s", sub)
        : snprintf(dir + mount_len, dir_cap - mount_len, "/%s", sub);
      if (n < 0 || (size_t)n >= dir_cap - mount_len) return 0;
      size_t len = mount_len + (size_t)n;
      while (len > mount_len && dir[len - 1] == '/') dir[--len] = '\0';
    }
  }
  return mount_len;
}

// Steps `dir` up by one path component toward `mount_len`, returning 1 if moved or 0 at the root.
static __attribute__((unused)) int fsh_step_up_cgroup_dir(char *dir, size_t mount_len) {
  size_t len = strlen(dir);
  if (len <= mount_len) return 0;
  while (len > mount_len && dir[len - 1] != '/') len--;
  if (len > mount_len && dir[len - 1] == '/') len--;
  dir[len] = '\0';
  return 1;
}

// Walks from `<mount_point><rel_path>` up to `<mount_point>`, returning the tightest positive
// cgroup v2 `cpu.max` limit (rounded up), or 0 if unlimited or absent.
static __attribute__((unused)) int64_t fsh_cgroup_v2_quota_in(const char *mount_point, const char *rel_path) {
  char dir[PATH_MAX];
  char file[PATH_MAX];
  char buf[128];
  size_t mount_len = fsh_join_cgroup_dir(mount_point, rel_path, dir, sizeof dir);
  if (mount_len == 0) return 0;
  int64_t best = 0;
  for (;;) {
    int n = (dir[0] == '/' && dir[1] == '\0')
      ? snprintf(file, sizeof file, "/cpu.max")
      : snprintf(file, sizeof file, "%s/cpu.max", dir);
    if (n > 0 && (size_t)n < sizeof file && fsh_read_small_file(file, buf, sizeof buf)) {
      int64_t q = fsh_parse_cgroup_v2_cpu_max(buf);
      if (q > 0 && (best == 0 || q < best)) best = q;
    }
    if (!fsh_step_up_cgroup_dir(dir, mount_len)) break;
  }
  return best;
}

// Walks from `<mount_point><rel_path>` up to `<mount_point>`, returning the tightest positive
// cgroup v1 `cpu.cfs_quota_us` / `cpu.cfs_period_us` limit (rounded up), or 0 if unlimited or absent.
static __attribute__((unused)) int64_t fsh_cgroup_v1_quota_in(const char *mount_point, const char *rel_path) {
  char dir[PATH_MAX];
  char qfile[PATH_MAX];
  char pfile[PATH_MAX];
  char qbuf[64];
  char pbuf[64];
  size_t mount_len = fsh_join_cgroup_dir(mount_point, rel_path, dir, sizeof dir);
  if (mount_len == 0) return 0;
  int64_t best = 0;
  for (;;) {
    int qn = (dir[0] == '/' && dir[1] == '\0')
      ? snprintf(qfile, sizeof qfile, "/cpu.cfs_quota_us")
      : snprintf(qfile, sizeof qfile, "%s/cpu.cfs_quota_us", dir);
    int pn = (dir[0] == '/' && dir[1] == '\0')
      ? snprintf(pfile, sizeof pfile, "/cpu.cfs_period_us")
      : snprintf(pfile, sizeof pfile, "%s/cpu.cfs_period_us", dir);
    if (qn > 0 && (size_t)qn < sizeof qfile && pn > 0 && (size_t)pn < sizeof pfile &&
        fsh_read_small_file(qfile, qbuf, sizeof qbuf) && fsh_read_small_file(pfile, pbuf, sizeof pbuf)) {
      int64_t q = fsh_parse_cgroup_v1_quota(qbuf, pbuf);
      if (q > 0 && (best == 0 || q < best)) best = q;
    }
    if (!fsh_step_up_cgroup_dir(dir, mount_len)) break;
  }
  return best;
}

// Combines host online CPUs, CPU affinity, and cgroup CPU quota (0 or negative means no limit),
// returning the smallest positive limit and at least 1.
static __attribute__((unused)) int64_t fsh_effective_cpu_count(int64_t online, int64_t affinity, int64_t quota) {
  int64_t limit = online > 0 ? online : 0;
  if (affinity > 0 && (limit == 0 || affinity < limit)) limit = affinity;
  if (quota > 0 && (limit == 0 || quota < limit)) limit = quota;
  return limit > 0 ? limit : 1;
}

#ifdef __linux__
static int fsh_find_cgroup_mount(int want_v2, char *root_out, size_t root_cap, char *mount_out, size_t mount_cap) {
  FILE *f = fopen("/proc/self/mountinfo", "r");
  if (!f) return 0;
  char line[4096];
  int found = 0;
  while (fgets(line, sizeof line, f)) {
    if (fsh_parse_mountinfo_line(line, want_v2, root_out, root_cap, mount_out, mount_cap)) {
      found = 1;
      break;
    }
  }
  fclose(f);
  return found;
}
#endif

static int64_t fsh_cpu_affinity_count(void) {
#ifdef __linux__
  cpu_set_t fixed;
  if (sched_getaffinity(0, sizeof fixed, &fixed) == 0) {
    int n = CPU_COUNT(&fixed);
    return n > 0 ? (int64_t)n : 0;
  }
  if (errno == EINVAL) {
    for (int cpus = 2048; cpus <= 65536; cpus *= 2) {
      size_t bytes = CPU_ALLOC_SIZE(cpus);
      cpu_set_t *set = CPU_ALLOC(cpus);
      if (!set) break;
      int ok = sched_getaffinity(0, bytes, set) == 0;
      int n = ok ? CPU_COUNT_S(bytes, set) : 0;
      CPU_FREE(set);
      if (ok) return n > 0 ? (int64_t)n : 0;
      if (errno != EINVAL) break;
    }
  }
#endif
  return 0;
}

static int64_t fsh_cgroup_cpu_quota(void) {
#ifdef __linux__
  char cgroup_text[4096];
  char rel[PATH_MAX];
  char mount_root[PATH_MAX];
  char mount_point[PATH_MAX];
  int64_t best = 0;
  if (fsh_read_small_file("/proc/self/cgroup", cgroup_text, sizeof cgroup_text)) {
    if (fsh_parse_proc_cgroup(cgroup_text, 1, rel, sizeof rel)) {
      const char *mnt = "/sys/fs/cgroup";
      const char *sub = rel;
      if (fsh_find_cgroup_mount(1, mount_root, sizeof mount_root, mount_point, sizeof mount_point)) {
        mnt = mount_point;
        sub = fsh_strip_mount_root(rel, mount_root);
      }
      int64_t q = fsh_cgroup_v2_quota_in(mnt, sub);
      if (q > 0 && (best == 0 || q < best)) best = q;
    }
    if (fsh_parse_proc_cgroup(cgroup_text, 0, rel, sizeof rel)) {
      if (fsh_find_cgroup_mount(0, mount_root, sizeof mount_root, mount_point, sizeof mount_point)) {
        const char *sub = fsh_strip_mount_root(rel, mount_root);
        int64_t q = fsh_cgroup_v1_quota_in(mount_point, sub);
        if (q > 0 && (best == 0 || q < best)) best = q;
      } else {
        int64_t q1 = fsh_cgroup_v1_quota_in("/sys/fs/cgroup/cpu", rel);
        if (q1 > 0 && (best == 0 || q1 < best)) best = q1;
        int64_t q2 = fsh_cgroup_v1_quota_in("/sys/fs/cgroup/cpu,cpuacct", rel);
        if (q2 > 0 && (best == 0 || q2 < best)) best = q2;
      }
    }
    return best;
  }
  int64_t qv2 = fsh_cgroup_v2_quota_in("/sys/fs/cgroup", "/");
  if (qv2 > 0 && (best == 0 || qv2 < best)) best = qv2;
  int64_t qv1a = fsh_cgroup_v1_quota_in("/sys/fs/cgroup/cpu", "/");
  if (qv1a > 0 && (best == 0 || qv1a < best)) best = qv1a;
  int64_t qv1b = fsh_cgroup_v1_quota_in("/sys/fs/cgroup/cpu,cpuacct", "/");
  if (qv1b > 0 && (best == 0 || qv1b < best)) best = qv1b;
  return best;
#else
  return 0;
#endif
}

// One worker per usable core (bounded by CPU affinity and cgroup v2/v1 CPU quota), or as many as
// FISH_WORKERS gives. As Tokio treats TOKIO_WORKER_THREADS, anything but a positive whole number
// ends the program at start rather than running with a guess.
static int64_t fsh_worker_count(void) {
  const char *given = getenv("FISH_WORKERS");
  if (!given) {
    long cores = sysconf(_SC_NPROCESSORS_ONLN);
    int64_t online = cores > 0 ? (int64_t)cores : 0;
    int64_t affinity = fsh_cpu_affinity_count();
    int64_t quota = fsh_cgroup_cpu_quota();
    return fsh_effective_cpu_count(online, affinity, quota);
  }
  char *end = NULL;
  errno = 0;
  long long n = strtoll(given, &end, 10);
  if (*given < '0' || *given > '9' || *end != '\0' || errno != 0 || n < 1) {
    fflush(NULL);
    fprintf(stderr, "FISH_WORKERS must be a whole number of worker threads, at least 1, not '%s'\n", given);
    exit(101);
  }
  return (int64_t)n;
}

// The CPUs this process may run on, at least one: matches fsh_worker_count so
// os.availableParallelism() respects FISH_WORKERS, CPU affinity, and cgroup CPU quotas identically.
int64_t fsh_rt_os_parallelism(void) {
  return fsh_worker_count();
}
// The worker threads tasks run on, at least one, for std's parallel map to split its work by.
int64_t fsh_rt_worker_count(void) {
  return fsh_workers > 0 ? fsh_workers : 1;
}
static void fsh_background_start(void) {
  fsh_workers = fsh_worker_count();
  fsh_queue *queues = fsh_xcalloc(fsh_workers, sizeof(fsh_queue));
  fsh_threads = fsh_xcalloc(fsh_workers, sizeof(pthread_t));
  fsh_homes = fsh_xcalloc(fsh_workers, sizeof(fsh_queue));
  fsh_queues = queues;
  fsh_io_start();
  fsh_task_dump_start();
  pthread_attr_t attr;
  pthread_attr_init(&attr);
  pthread_attr_setstacksize(&attr, 64 << 20);
  for (int64_t i = 0; i < fsh_workers; i++) {
    pthread_create(&fsh_threads[i], &attr, fsh_work, (void *)i);
    pthread_detach(fsh_threads[i]);
  }
  pthread_attr_destroy(&attr);
  pthread_create(&fsh_timer_thread, NULL, fsh_timing, NULL);
  pthread_detach(fsh_timer_thread);
}
static void fsh_rt_start_background(void) {
  pthread_once(&fsh_background_once, fsh_background_start);
}

// Runs an async main: starts the workers, runs main as the first task until it is done or a
// task panics, stops them, drops every task still alive, and gives main's outcome, its poll
// result copied to out.
int32_t fsh_rt_run(fsh_poll_fn poll, fsh_drop_fn drop, fsh_drop_fn drop_output, void *frame, int64_t frame_size, int64_t output_size, void *out, const char *name, const char *site) {
  fsh_sim_init();
  if (fsh_sim_active) return fsh_sim_run(poll, drop, drop_output, frame, frame_size, output_size, out, name, site);
  fsh_workers = fsh_worker_count();
  fsh_queues = fsh_xcalloc(fsh_workers, sizeof(fsh_queue));
  fsh_homes = fsh_xcalloc(fsh_workers, sizeof(fsh_queue));
  fsh_threads = fsh_xcalloc(fsh_workers, sizeof(pthread_t));
  // The reactor is ready before any task can wait on a socket.
  fsh_io_start();
  fsh_main_task = fsh_rt_spawn(poll, drop, drop_output, frame, frame_size, output_size, name, site);
  fsh_run_start_hook();
  fsh_inspector_start();
  fsh_task_dump_start();
  // Workers get 64 MiB stacks, since main's calls run on them: deep recursion, as a compiler's
  // over a program's tree, goes as far as it does under a JavaScript engine. Only the pages a
  // thread touches are ever committed.
  pthread_attr_t attr;
  pthread_attr_init(&attr);
  pthread_attr_setstacksize(&attr, 64 << 20);
  for (int64_t i = 0; i < fsh_workers; i++) pthread_create(&fsh_threads[i], &attr, fsh_work, (void *)i);
  pthread_attr_destroy(&attr);
  pthread_create(&fsh_timer_thread, NULL, fsh_timing, NULL);
  pthread_mutex_lock(&fsh_alive_lock);
  while (__atomic_load_n(&fsh_main_task->state, __ATOMIC_ACQUIRE) != FSH_DONE && !fsh_panicked) pthread_cond_wait(&fsh_finished, &fsh_alive_lock);
  pthread_mutex_unlock(&fsh_alive_lock);
  // Pending timers and started tasks keep the program alive: the timer task runs its timers, then
  // ends. A main that failed ends the program with its error, those dropped with the other tasks.
  if (fsh_main_task->outcome != 2) {
    fsh_timeouts_main_returned();
    do {
      pthread_mutex_lock(&fsh_alive_lock);
      while (!fsh_panicked && !fsh_nothing_left()) pthread_cond_wait(&fsh_finished, &fsh_alive_lock);
      pthread_mutex_unlock(&fsh_alive_lock);
    } while (!fsh_panicked && fsh_before_exit());
  }
  fsh_exit_elsewhere();
  pthread_mutex_lock(&fsh_park);
  __atomic_store_n(&fsh_stopping, 1, __ATOMIC_SEQ_CST);
  pthread_cond_broadcast(&fsh_parked);
  // A worker stops between polls, so one inside a long poll with no await can't be waited for:
  // past a grace period, its task and every other is abandoned rather than dropped.
  struct timespec until;
  clock_gettime(CLOCK_REALTIME, &until);
  until.tv_nsec += 100000000;
  until.tv_sec += until.tv_nsec / 1000000000;
  until.tv_nsec %= 1000000000;
  while ((fsh_stopped < fsh_workers || __atomic_load_n(&fsh_pool_busy, __ATOMIC_SEQ_CST) != 0 || __atomic_load_n(&fsh_shutdown_busy, __ATOMIC_SEQ_CST) != 0) && pthread_cond_timedwait(&fsh_left, &fsh_park, &until) == 0) {}
  // A blocking task or pool job still active (or a shutdown signal still aborting) can't be dropped
  // while its thread may still touch runtime state.
  int stuck = fsh_stopped < fsh_workers || __atomic_load_n(&fsh_blocking_live, __ATOMIC_ACQUIRE) != 0 || __atomic_load_n(&fsh_pool_busy, __ATOMIC_SEQ_CST) != 0 || __atomic_load_n(&fsh_shutdown_busy, __ATOMIC_SEQ_CST) != 0;
  pthread_mutex_unlock(&fsh_park);
  if (stuck) {
    fsh_exit_elsewhere();
    fsh_abandoned = 1;
    // Detached, the abandoned threads end with the process rather than as leaks a thread
    // sanitizer reports.
    for (int64_t i = 0; i < fsh_workers; i++) pthread_detach(fsh_threads[i]);
    pthread_detach(fsh_timer_thread);
    pthread_detach(fsh_io_thread);
    fsh_inspector_stop(1);
    if (fsh_panicked) exit(101);
    memcpy(out, fsh_output(fsh_main_task), output_size);
    return fsh_main_task->outcome;
  }
  for (int64_t i = 0; i < fsh_workers; i++) pthread_join(fsh_threads[i], NULL);
  // A pool thread is never joined, so one still freeing a task it finished is waited for here.
  while (__atomic_load_n(&fsh_blocking_ending, __ATOMIC_ACQUIRE) != 0) sched_yield();
  pthread_mutex_lock(&fsh_timer_lock);
  fsh_timers_stopping = 1;
  pthread_cond_signal(&fsh_timer_changed);
  pthread_mutex_unlock(&fsh_timer_lock);
  pthread_join(fsh_timer_thread, NULL);
  fsh_io_stop();
  fsh_inspector_stop(0);
  fsh_timers_end();
  if (fsh_shutdown_end) {
    fsh_shutdown_end();
    fsh_shutdown_end = NULL;
  }
  // Every task not done is dropped where it stopped; one dropping may release another.
  for (;;) {
    fsh_task *t = NULL;
    for (int sh = 0; sh < FSH_ALIVE_SHARDS && !t; sh++) {
      pthread_mutex_lock(&fsh_alive[sh].lock);
      t = fsh_alive[sh].head;
      if (t) {
        fsh_unlink(t);
        __atomic_store_n(&t->state, FSH_DONE, __ATOMIC_RELEASE);
      }
      pthread_mutex_unlock(&fsh_alive[sh].lock);
    }
    if (!t) break;
    fsh_tasks_left++;
    fsh_rt_alloc_budget_drop(t->memory);
    // A kept task's frame may hold a value only its own worker, now gone, may touch, so it is
    // left to the process's end rather than dropped on this thread.
    if (t->home < 0) t->drop(t->memory);
    if (t->joiner) fsh_task_release(t->joiner);
    t->joiner = NULL;
    fsh_task_release(t);
  }
  // Timers left, set after the timer task ended or left by a failed main, are dropped.
  while (fsh_timeout_count > 0) {
    fsh_timeout t = fsh_timeout_take(0);
    ((void (*)(void *))t.vtable[0])(t.block);
  }
  free(fsh_timeouts);
  fsh_timeouts = NULL;
  fsh_timeout_capacity = 0;
  fsh_index_free(&fsh_timeout_places);
  if (fsh_timeouts_waiter) fsh_task_release(fsh_timeouts_waiter);
  if (fsh_timeouts_task) fsh_task_release(fsh_timeouts_task);
  fsh_timeouts_waiter = fsh_timeouts_task = NULL;
  for (int64_t i = 0; i < fsh_workers; i++) {
    free(fsh_queues[i].ring);
    fsh_queue_lock(&fsh_homes[i]);
    free(fsh_homes[i].ring);
    fsh_homes[i].ring = NULL;
    fsh_homes[i].head = fsh_homes[i].count = fsh_homes[i].capacity = 0;
    fsh_queue_unlock(&fsh_homes[i]);
  }
  // fsh_homes itself is kept: a waker still running locks a home queue before its stopping
  // check refuses the push.
  fsh_queue_lock(&fsh_injected);
  free(fsh_injected.ring);
  fsh_injected.ring = NULL;
  fsh_injected.head = fsh_injected.count = fsh_injected.capacity = 0;
  fsh_queue_unlock(&fsh_injected);
  free(fsh_queues);
  free(fsh_threads);
  free(fsh_eld_ring);
  fsh_eld_ring = NULL;

  if (fsh_panicked) {
    fsh_task_release(fsh_main_task);
    exit(101);
  }
  fsh_ended = 1;
  int32_t outcome = fsh_main_task->outcome;
  memcpy(out, fsh_output(fsh_main_task), output_size);
  fsh_main_task->outcome = 0;
  fsh_task_release(fsh_main_task);
  return outcome;
}


#if !defined(_WIN32) && !defined(__wasi__)
#include <grp.h>
#endif

// process.setUser: the process becomes the user name names, groups then gid then uid, as POSIX
// requires for a drop to hold. 0; FSH_USER_UNKNOWN; FSH_USER_BUSY when a task besides the caller
// was ever spawned or a pool job is in flight, since its code would run under a half-changed
// identity; FSH_USER_REGAINABLE when root can be had back afterwards; or the errno, with *call
// set to the call that failed (0 initgroups, 1 setgid, 2 setuid). libc applies each change to
// every thread of the process, so the runtime's own threads follow.
#define FSH_USER_UNKNOWN -1
#define FSH_USER_BUSY -2
#define FSH_USER_REGAINABLE -3
int64_t fsh_rt_set_user(const char *name, int64_t *call) {
  int64_t spawned = __atomic_load_n(&fsh_next_task_id, __ATOMIC_SEQ_CST);
  int caller_only = spawned == 0 || (spawned == 1 && fsh_main_task && fsh_current == fsh_main_task);
  if (!caller_only || __atomic_load_n(&fsh_pool_busy, __ATOMIC_SEQ_CST) != 0) return FSH_USER_BUSY;
#if defined(_WIN32) || defined(__wasi__)
  (void)name;
  *call = 0;
  return ENOSYS;
#else
  struct passwd entry, *found = NULL;
  char buffer[4096];
  int failed = getpwnam_r(name, &entry, buffer, sizeof buffer, &found);
  if (failed != 0 && failed != ENOENT && failed != ESRCH) {
    *call = -1;
    return failed;
  }
  if (!found) return FSH_USER_UNKNOWN;
  uid_t uid = found->pw_uid;
  gid_t gid = found->pw_gid;
  *call = 0;
  if (initgroups(name, (int)gid) != 0) return errno;
  *call = 1;
  if (setgid(gid) != 0) return errno;
  *call = 2;
  if (setuid(uid) != 0) return errno;
  if (uid != 0 && (setuid(0) == 0 || getuid() != uid || geteuid() != uid || getgid() != gid || getegid() != gid)) return FSH_USER_REGAINABLE;
  return 0;
#endif
}

// FISH_STATS=1: when the program started, read with the variable before main, and what it did,
// printed to stderr as it exits, a panic's exit included.
static int64_t fsh_stats_started = 0;

static int64_t fsh_stats_clock(void) {
  struct timespec now;
  clock_gettime(CLOCK_MONOTONIC, &now);
  return (int64_t)now.tv_sec * 1000000000 + now.tv_nsec;
}

__attribute__((constructor)) static void fsh_stats_start(void) {
  if (fsh_stats_on()) fsh_stats_started = fsh_stats_clock();
}

__attribute__((destructor)) static void fsh_stats_report(void) {
  if (__atomic_load_n(&fsh_stats, __ATOMIC_RELAXED) <= 0) return;
  int64_t ran = fsh_stats_clock() - fsh_stats_started;
  int64_t tasks = __atomic_load_n(&fsh_tasks_spawned, __ATOMIC_RELAXED) - (fsh_main_task ? 1 : 0);
  fprintf(stderr, "fish: run time %.3f ms\n", (double)ran / 1e6);
  fprintf(stderr, "fish: allocations %lld\n", (long long)__atomic_load_n(&fsh_allocated, __ATOMIC_RELAXED));
  fprintf(stderr, "fish: peak heap %lld bytes\n", (long long)__atomic_load_n(&fsh_heap_peak, __ATOMIC_RELAXED));
  fprintf(stderr, "fish: tasks spawned %lld\n", (long long)(tasks > 0 ? tasks : 0));
  fprintf(stderr, "fish: worker threads %lld\n", (long long)fsh_workers);
}

__attribute__((destructor)) static void fsh_ab_report(void) {
  if (!fsh_ab_report_on) return;
  pthread_mutex_lock(&fsh_ab_report_lock);
  for (int64_t i = 0; i < fsh_ab_peak_count; i++) {
    fprintf(
      stderr,
      "fish: budget %s peak %lld / %lld bytes\n",
      fsh_ab_peaks[i].name,
      (long long)fsh_ab_peaks[i].peak,
      (long long)fsh_ab_peaks[i].limit
    );
  }
  pthread_mutex_unlock(&fsh_ab_report_lock);
}
