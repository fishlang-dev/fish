// A stack overflow is reported as Rust reports one and ends the program as a panic does, with
// 101, where it would otherwise die of a bare SIGSEGV. Each thread that runs a program's code
// keeps an alternate stack for the handler, since the fault leaves none on its own, and the low
// end of its stack; a fault below that end is the overflow, and any other gets the action that
// was there before, and repeats as it would have.
#if defined(_WIN32) || defined(__wasi__)
static void fsh_stack_guard(const char *name) {}
#else
#ifdef __linux__
#include <sys/resource.h>
#include <sys/syscall.h>
#endif
static _Thread_local uintptr_t fsh_stack_low = 0;
static _Thread_local const char *fsh_stack_name = NULL;
static struct sigaction fsh_stack_segv, fsh_stack_bus;
static pthread_once_t fsh_stack_once = PTHREAD_ONCE_INIT;

static void fsh_stack_fault(int sig, siginfo_t *info, void *context) {
  (void)context;
  uintptr_t at = (uintptr_t)info->si_addr;
  // A frame larger than the guard page faults further below it, so the reach is generous.
  if (fsh_stack_low != 0 && at < fsh_stack_low + 4096 && at + (64 << 20) > fsh_stack_low) {
    fflush(stdout);
    char message[160];
    int n = snprintf(message, sizeof message, "\nthread '%s' has overflowed its stack\nfatal runtime error: stack overflow\n", fsh_stack_name);
    ssize_t written = write(2, message, n > 0 && n < (int)sizeof message ? (size_t)n : 0);
    (void)written;
    _exit(101);
  }
  sigaction(sig, sig == SIGBUS ? &fsh_stack_bus : &fsh_stack_segv, NULL);
}

static void fsh_stack_start(void) {
  struct sigaction caught;
  memset(&caught, 0, sizeof caught);
  caught.sa_sigaction = fsh_stack_fault;
  sigemptyset(&caught.sa_mask);
  caught.sa_flags = SA_SIGINFO | SA_ONSTACK;
  sigaction(SIGSEGV, &caught, &fsh_stack_segv);
  // macOS reports a guard page fault as SIGBUS.
  sigaction(SIGBUS, &caught, &fsh_stack_bus);
}

// The low end of this thread's stack and its size, both 0 when they can't be read.
static void fsh_stack_bounds(uintptr_t *low, uintptr_t *size) {
  *low = *size = 0;
#ifdef __APPLE__
  pthread_t self = pthread_self();
  *size = pthread_get_stacksize_np(self);
  *low = (uintptr_t)pthread_get_stackaddr_np(self) - *size;
#else
  pthread_attr_t attr;
  void *start;
  size_t length;
  if (pthread_getattr_np(pthread_self(), &attr) != 0) return;
  if (pthread_attr_getstack(&attr, &start, &length) == 0) {
    *low = (uintptr_t)start;
    *size = length;
    // musl gives only the part of the main thread's stack in use so far, which grows to the limit.
    struct rlimit limit;
    if (getpid() == (pid_t)syscall(SYS_gettid) && getrlimit(RLIMIT_STACK, &limit) == 0) {
      uintptr_t most = limit.rlim_cur < 1 << 30 ? limit.rlim_cur : 1 << 30;
      if (most > length) {
        *low -= most - length;
        *size = most;
      }
    }
  }
  pthread_attr_destroy(&attr);
#endif
}

int32_t fsh_rt_stack_short(void);

static void fsh_stack_guard(const char *name) {
  // Finds the thread's limit now, since a sandbox entered later may refuse the calls that read it.
  fsh_rt_stack_short();
  // A sanitizer reports overflows itself, and frees each thread's alternate stack as its own.
#if defined(__has_feature)
#if __has_feature(address_sanitizer) || __has_feature(thread_sanitizer)
  (void)name;
  return;
#endif
#endif
  pthread_once(&fsh_stack_once, fsh_stack_start);
  stack_t alt;
  alt.ss_size = 64 << 10;
  alt.ss_sp = malloc(alt.ss_size);
  alt.ss_flags = 0;
  if (!alt.ss_sp || sigaltstack(&alt, NULL) != 0) return;
  uintptr_t size;
  fsh_stack_bounds(&fsh_stack_low, &size);
  fsh_stack_name = name;
}
#endif

// Whether little of this thread's stack is left, which a reader of nested input asks before it goes
// a level deeper: what a level takes depends on the program's types, so no count of levels is safe
// for all of them. A quarter of the stack, 1 MiB at most, is kept for the next level's frame and
// what it calls.
int32_t fsh_rt_stack_short(void) {
#ifdef __wasi__
  return 0;
#else
  static _Thread_local uintptr_t least = 0;
  if (least == 0) {
    uintptr_t low, size;
#ifdef _WIN32
    ULONG_PTR start, end;
    GetCurrentThreadStackLimits(&start, &end);
    low = start;
    size = end - start;
#else
    fsh_stack_bounds(&low, &size);
#endif
    least = low + (size / 4 < 1 << 20 ? size / 4 : 1 << 20) + 1;
  }
  return (uintptr_t)__builtin_frame_address(0) < least;
#endif
}

// The program's arguments, kept from main for process.argv, which holds the runtime's
// path, the script's, then the arguments; a Fish program is both, so its path comes twice.
static int32_t fsh_argc = 0;
static char **fsh_argv = NULL;
static char fsh_exe[PATH_MAX];

void fsh_rt_args(int32_t argc, char **argv) {
  fsh_stack_guard("main");
  fsh_allocated_before_main = __atomic_load_n(&fsh_allocated, __ATOMIC_RELAXED);
  fsh_argc = argc;
  fsh_argv = argv;
  char found[PATH_MAX];
  int ok = 0;
#ifdef __APPLE__
  uint32_t size = sizeof found;
  ok = _NSGetExecutablePath(found, &size) == 0;
#else
  ssize_t n = readlink("/proc/self/exe", found, sizeof found - 1);
  if (n > 0) {
    found[n] = 0;
    ok = 1;
  }
#endif
  if (!ok || !realpath(found, fsh_exe)) {
    if (!argc || !realpath(argv[0], fsh_exe)) snprintf(fsh_exe, sizeof fsh_exe, "%s", argc ? argv[0] : "");
  }
}

int64_t fsh_rt_argc(void) {
  return fsh_argc + 1;
}

const char *fsh_rt_arg(int64_t i) {
  return i < 2 ? fsh_exe : fsh_argv[i - 1];
}

#if defined(FSH_RELEASE) && !defined(_WIN32) && !defined(__wasi__)
#ifdef __APPLE__
#include <mach-o/loader.h>
#else
#include <link.h>
#endif

// A release build's panic also writes a crash report: the message, the fishc that built the
// program, its build ID, the address it is loaded at and the return addresses on the stack, which
// `atos -l <load address>` with its .dSYM, or `addr2line` with its .debug less the load address,
// turn into lines. It goes to FISH_CRASH_DIR, else TMPDIR, else /tmp; FISH_CRASH_REPORTS=0 writes
// none.
typedef struct { char id[48]; uintptr_t base; } fsh_image;
typedef struct { uintptr_t at[64]; int n; } fsh_trace;

static _Unwind_Reason_Code fsh_trace_frame(struct _Unwind_Context *c, void *data) {
  fsh_trace *t = data;
  if (t->n == 64) return _URC_END_OF_STACK;
  uintptr_t ip = _Unwind_GetIP(c);
  if (ip) t->at[t->n++] = ip;
  return _URC_NO_REASON;
}

#ifndef __APPLE__
// The program's own image is the first dl_iterate_phdr reports: its load address, and the GNU
// build ID note the linker wrote, when it wrote one.
static int fsh_image_of(struct dl_phdr_info *info, size_t size, void *data) {
  (void)size;
  fsh_image *image = data;
  image->base = info->dlpi_addr;
  for (int i = 0; i < info->dlpi_phnum; i++) {
    const ElfW(Phdr) *p = &info->dlpi_phdr[i];
    if (p->p_type != PT_NOTE) continue;
    const char *at = (const char *)(info->dlpi_addr + p->p_vaddr), *end = at + p->p_memsz;
    while (at + 12 <= end) {
      uint32_t namesz, descsz, type;
      memcpy(&namesz, at, 4);
      memcpy(&descsz, at + 4, 4);
      memcpy(&type, at + 8, 4);
      const char *name = at + 12, *desc = name + ((namesz + 3) & ~3u);
      if (desc + descsz > end) break;
      if (type == 3 && namesz == 4 && memcmp(name, "GNU", 4) == 0) {
        for (uint32_t k = 0; k < descsz && k < 20; k++) snprintf(image->id + 2 * k, 3, "%02x", (unsigned char)desc[k]);
        return 1;
      }
      at = desc + ((descsz + 3) & ~3u);
    }
  }
  return 1;
}
#endif

static void fsh_image_find(fsh_image *image) {
#ifdef __APPLE__
  const struct mach_header_64 *h = (const struct mach_header_64 *)_dyld_get_image_header(0);
  if (!h) return;
  image->base = (uintptr_t)h;
  const char *at = (const char *)(h + 1);
  for (uint32_t i = 0; i < h->ncmds; i++) {
    const struct load_command *c = (const struct load_command *)at;
    if (c->cmd == LC_UUID) {
      const uint8_t *u = ((const struct uuid_command *)c)->uuid;
      snprintf(image->id, sizeof image->id, "%02X%02X%02X%02X-%02X%02X-%02X%02X-%02X%02X-%02X%02X%02X%02X%02X%02X",
        u[0], u[1], u[2], u[3], u[4], u[5], u[6], u[7], u[8], u[9], u[10], u[11], u[12], u[13], u[14], u[15]);
      return;
    }
    at += c->cmdsize;
  }
#else
  dl_iterate_phdr(fsh_image_of, image);
#endif
}

static void fsh_crash_report(const char *message) {
  const char *off = getenv("FISH_CRASH_REPORTS");
  if (off && strcmp(off, "0") == 0) return;
  fsh_trace trace = { { 0 }, 0 };
  _Unwind_Backtrace(fsh_trace_frame, &trace);
  fsh_image image = { { 0 }, 0 };
  fsh_image_find(&image);
  const char *dir = getenv("FISH_CRASH_DIR");
  if (!dir || !dir[0]) dir = getenv("TMPDIR");
  if (!dir || !dir[0]) dir = "/tmp";
  const char *slash = strrchr(fsh_exe, '/');
  const char *name = slash ? slash + 1 : fsh_exe[0] ? fsh_exe : "fish";
  static int64_t reports = 0;
  int64_t n = __atomic_add_fetch(&reports, 1, __ATOMIC_RELAXED);
  char path[PATH_MAX];
  snprintf(path, sizeof path, "%s%s%s-%lld-%lld.crash", dir, dir[strlen(dir) - 1] == '/' ? "" : "/", name, (long long)getpid(), (long long)n);
  // Not a FILE: closing one while another thread flushes them all can leave that thread waiting for good.
  int f = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0666);
  if (f < 0) return;
  size_t length = strlen(message);
  // A panic whose place was printed first, as an index out of bounds is, gives only its reason.
  const char *at = fsh_panic_line && strncmp(message, "panicked at ", 12) != 0 ? fsh_panic_line : "";
  dprintf(f, "fish crash report\nfishc: %s\nbuild id: %s\nload address: 0x%llx\nmessage:\n%s%s%s", FSH_FISHC, image.id[0] ? image.id : "none", (unsigned long long)image.base, at, message, length > 0 && message[length - 1] == '\n' ? "" : "\n");
  dprintf(f, "backtrace:\n");
  for (int i = 0; i < trace.n; i++) dprintf(f, "  0x%llx\n", (unsigned long long)trace.at[i]);
  close(f);
  fprintf(stderr, "crash report written to %s\n", path);
}
#endif

// The working directory, in the calling thread's buffer, as path.resolve starts from it. One the
// system can't give, deleted or too long, is a panic.
const char *fsh_rt_cwd(void) {
  if (FSH_VIRTUAL) return fsh_sim_fs_cwd();
  if (getcwd(fsh_os_text, sizeof fsh_os_text)) return fsh_os_text;
  char message[256];
  snprintf(message, sizeof message, "the working directory can't be read: %s\n", strerror(errno));
  fsh_rt_panic(message);
  return NULL;
}

// For process.chdir: 0, or -errno for the IoError.
int64_t fsh_rt_chdir(const char *path) {
  if (FSH_VIRTUAL) return fsh_sim_fs_chdir(path);
  return chdir(path) == 0 ? 0 : -errno;
}

// Every read and write of the environment, and every spawn that hands a child this process's own,
// holds this lock: setenv can move environ and free the strings getenv gave.
static pthread_mutex_t fsh_env_lock = PTHREAD_MUTEX_INITIALIZER;

static void fsh_env_hold(void) {
  pthread_mutex_lock(&fsh_env_lock);
}

static void fsh_env_release(void) {
  pthread_mutex_unlock(&fsh_env_lock);
}

// A value read under the lock is copied to the calling thread's buffer, which stays the caller's
// until its next read.
static __thread char *fsh_env_value;
static __thread size_t fsh_env_capacity;

const char *fsh_rt_getenv(const char *name) {
  fsh_env_hold();
  const char *value = getenv(name);
  if (value) {
    size_t size = strlen(value) + 1;
    if (size > fsh_env_capacity) {
      fsh_env_value = fsh_xrealloc(fsh_env_value, size);
      fsh_env_capacity = size;
    }
    memcpy(fsh_env_value, value, size);
  }
  fsh_env_release();
  return value ? fsh_env_value : NULL;
}

// process.env.NAME = value: 0, or -errno, EINVAL for a name that is empty or holds '='.
int64_t fsh_rt_setenv(const char *name, const char *value) {
  fsh_env_hold();
  int result = setenv(name, value, 1) == 0 ? 0 : -errno;
  fsh_env_release();
  return result;
}

int64_t fsh_rt_unsetenv(const char *name) {
  fsh_env_hold();
  int result = unsetenv(name) == 0 ? 0 : -errno;
  fsh_env_release();
  return result;
}

// The environment's entries as "NAME=value", in the order the OS keeps them: count copies them,
// under the lock, to the calling thread's snapshot, which fsh_rt_env_at reads.
static __thread char **fsh_env_entries;
static __thread int64_t fsh_env_entry_count;

int64_t fsh_rt_env_count(void) {
  extern char **environ;
  for (int64_t i = 0; i < fsh_env_entry_count; i++) free(fsh_env_entries[i]);
  free(fsh_env_entries);
  fsh_env_hold();
  int64_t n = 0;
  while (environ[n]) n++;
  fsh_env_entries = fsh_xmalloc((n + 1) * sizeof(char *));
  for (int64_t i = 0; i < n; i++) fsh_env_entries[i] = strdup(environ[i]);
  fsh_env_release();
  fsh_env_entry_count = n;
  return n;
}

const char *fsh_rt_env_at(int64_t i) {
  return fsh_env_entries[i];
}

// Date.now(): the wall clock's milliseconds since the Unix epoch.
int64_t fsh_rt_date_now(void) {
  fsh_sim_init();
  if (FSH_VIRTUAL) return FSH_SIM_EPOCH_MS + fsh_sim_now_ns / 1000000;
  struct timespec t;
  clock_gettime(CLOCK_REALTIME, &t);
  return (int64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

// The host's local time minus UTC, in seconds, at a Unix time in seconds. Worked out from
// localtime_r's fields rather than tm_gmtoff, which Windows lacks.
int64_t fsh_rt_utc_offset(int64_t at) {
  time_t t = (time_t)at;
  struct tm l;
  if (!localtime_r(&t, &l)) return 0;
  // Howard Hinnant's days_from_civil.
  int64_t m = l.tm_mon + 1;
  int64_t y = (int64_t)l.tm_year + 1900 - (m <= 2);
  int64_t era = (y >= 0 ? y : y - 399) / 400;
  int64_t yoe = y - era * 400;
  int64_t doy = (153 * (m > 2 ? m - 3 : m + 9) + 2) / 5 + l.tm_mday - 1;
  int64_t days = era * 146097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719468;
  return days * 86400 + l.tm_hour * 3600 + l.tm_min * 60 + l.tm_sec - at;
}

// The wall clock's nanoseconds since the Unix epoch, as OTLP writes a span's times.
int64_t fsh_rt_unix_nanos(void) {
  fsh_sim_init();
  if (FSH_VIRTUAL) {
    int64_t base = FSH_SIM_EPOCH_MS * 1000000LL;
    return fsh_sim_now_ns > INT64_MAX - base ? INT64_MAX : base + fsh_sim_now_ns;
  }
  struct timespec t;
  clock_gettime(CLOCK_REALTIME, &t);
  return (int64_t)t.tv_sec * 1000000000 + t.tv_nsec;
}

// Fills count bytes from the OS's secure random source: arc4random_buf on macOS, which can't fail,
// and getrandom(2) on Linux, which blocks only until the pool is first seeded at boot.
void fsh_rt_random_fill(uint8_t *at, int64_t count) {
  fsh_sim_init();
  if (FSH_VIRTUAL) {
    // Tasks on the blocking pool's threads draw from the one seeded stream too.
    static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
    pthread_mutex_lock(&lock);
    while (count > 0) {
      uint64_t w = fsh_sim_next_u64(fsh_sim_user_rng);
      int64_t n = count < 8 ? count : 8;
      memcpy(at, &w, (size_t)n);
      at += n;
      count -= n;
    }
    pthread_mutex_unlock(&lock);
    return;
  }
#ifdef __APPLE__
  arc4random_buf(at, (size_t)count);
#elif defined(__wasi__)
  // WASI's random_get, which getentropy calls, takes at most 256 bytes at a time.
  while (count > 0) {
    int64_t n = count < 256 ? count : 256;
    if (getentropy(at, (size_t)n) != 0) fsh_rt_panic("the OS's secure random source failed\n");
    at += n;
    count -= n;
  }
#else
  while (count > 0) {
    ssize_t got = getrandom(at, (size_t)count, 0);
    if (got < 0) {
      if (errno == EINTR) continue;
      fsh_rt_panic("the OS's secure random source failed\n");
    }
    at += got;
    count -= got;
  }
#endif
}

static uint32_t fsh_rotl(uint32_t x, int n) { return (x << n) | (x >> (32 - n)); }
static uint32_t fsh_rotr(uint32_t x, int n) { return (x >> n) | (x << (32 - n)); }

static void fsh_sha1_block(uint32_t *h, const uint8_t *p) {
  uint32_t w[80];
  for (int i = 0; i < 16; i++) w[i] = (uint32_t)p[4 * i] << 24 | (uint32_t)p[4 * i + 1] << 16 | (uint32_t)p[4 * i + 2] << 8 | p[4 * i + 3];
  for (int i = 16; i < 80; i++) w[i] = fsh_rotl(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);
  uint32_t a = h[0], b = h[1], c = h[2], d = h[3], e = h[4];
  for (int i = 0; i < 80; i++) {
    uint32_t f, k;
    if (i < 20) f = (b & c) | (~b & d), k = 0x5A827999;
    else if (i < 40) f = b ^ c ^ d, k = 0x6ED9EBA1;
    else if (i < 60) f = (b & c) | (b & d) | (c & d), k = 0x8F1BBCDC;
    else f = b ^ c ^ d, k = 0xCA62C1D6;
    uint32_t t = fsh_rotl(a, 5) + f + e + k + w[i];
    e = d, d = c, c = fsh_rotl(b, 30), b = a, a = t;
  }
  h[0] += a, h[1] += b, h[2] += c, h[3] += d, h[4] += e;
}

static const uint32_t fsh_sha256_k[64] = {
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
};

static void fsh_sha256_block(uint32_t *h, const uint8_t *p) {
  uint32_t w[64];
  for (int i = 0; i < 16; i++) w[i] = (uint32_t)p[4 * i] << 24 | (uint32_t)p[4 * i + 1] << 16 | (uint32_t)p[4 * i + 2] << 8 | p[4 * i + 3];
  for (int i = 16; i < 64; i++) {
    uint32_t s0 = fsh_rotr(w[i - 15], 7) ^ fsh_rotr(w[i - 15], 18) ^ (w[i - 15] >> 3);
    uint32_t s1 = fsh_rotr(w[i - 2], 17) ^ fsh_rotr(w[i - 2], 19) ^ (w[i - 2] >> 10);
    w[i] = w[i - 16] + s0 + w[i - 7] + s1;
  }
  uint32_t a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7];
  for (int i = 0; i < 64; i++) {
    uint32_t t1 = hh + (fsh_rotr(e, 6) ^ fsh_rotr(e, 11) ^ fsh_rotr(e, 25)) + ((e & f) ^ (~e & g)) + fsh_sha256_k[i] + w[i];
    uint32_t t2 = (fsh_rotr(a, 2) ^ fsh_rotr(a, 13) ^ fsh_rotr(a, 22)) + ((a & b) ^ (a & c) ^ (b & c));
    hh = g, g = f, f = e, e = d + t1, d = c, c = b, b = a, a = t1 + t2;
  }
  h[0] += a, h[1] += b, h[2] += c, h[3] += d, h[4] += e, h[5] += f, h[6] += g, h[7] += hh;
}

static uint64_t fsh_rotr64(uint64_t x, int n) { return (x >> n) | (x << (64 - n)); }

static const uint64_t fsh_sha512_k[80] = {
  0x428a2f98d728ae22, 0x7137449123ef65cd, 0xb5c0fbcfec4d3b2f, 0xe9b5dba58189dbbc, 0x3956c25bf348b538, 0x59f111f1b605d019, 0x923f82a4af194f9b, 0xab1c5ed5da6d8118,
  0xd807aa98a3030242, 0x12835b0145706fbe, 0x243185be4ee4b28c, 0x550c7dc3d5ffb4e2, 0x72be5d74f27b896f, 0x80deb1fe3b1696b1, 0x9bdc06a725c71235, 0xc19bf174cf692694,
  0xe49b69c19ef14ad2, 0xefbe4786384f25e3, 0x0fc19dc68b8cd5b5, 0x240ca1cc77ac9c65, 0x2de92c6f592b0275, 0x4a7484aa6ea6e483, 0x5cb0a9dcbd41fbd4, 0x76f988da831153b5,
  0x983e5152ee66dfab, 0xa831c66d2db43210, 0xb00327c898fb213f, 0xbf597fc7beef0ee4, 0xc6e00bf33da88fc2, 0xd5a79147930aa725, 0x06ca6351e003826f, 0x142929670a0e6e70,
  0x27b70a8546d22ffc, 0x2e1b21385c26c926, 0x4d2c6dfc5ac42aed, 0x53380d139d95b3df, 0x650a73548baf63de, 0x766a0abb3c77b2a8, 0x81c2c92e47edaee6, 0x92722c851482353b,
  0xa2bfe8a14cf10364, 0xa81a664bbc423001, 0xc24b8b70d0f89791, 0xc76c51a30654be30, 0xd192e819d6ef5218, 0xd69906245565a910, 0xf40e35855771202a, 0x106aa07032bbd1b8,
  0x19a4c116b8d2d0c8, 0x1e376c085141ab53, 0x2748774cdf8eeb99, 0x34b0bcb5e19b48a8, 0x391c0cb3c5c95a63, 0x4ed8aa4ae3418acb, 0x5b9cca4f7763e373, 0x682e6ff3d6b2b8a3,
  0x748f82ee5defb2fc, 0x78a5636f43172f60, 0x84c87814a1f0ab72, 0x8cc702081a6439ec, 0x90befffa23631e28, 0xa4506cebde82bde9, 0xbef9a3f7b2c67915, 0xc67178f2e372532b,
  0xca273eceea26619c, 0xd186b8c721c0c207, 0xeada7dd6cde0eb1e, 0xf57d4f7fee6ed178, 0x06f067aa72176fba, 0x0a637dc5a2c898a6, 0x113f9804bef90dae, 0x1b710b35131c471b,
  0x28db77f523047d84, 0x32caab7b40c72493, 0x3c9ebe0a15c9bebc, 0x431d67c49c100d4c, 0x4cc5d4becb3e42b6, 0x597f299cfc657e2a, 0x5fcb6fab3ad6faec, 0x6c44198c4a475817,
};

static void fsh_sha512_block(uint64_t *h, const uint8_t *p) {
  uint64_t w[80];
  for (int i = 0; i < 16; i++) {
    w[i] = 0;
    for (int j = 0; j < 8; j++) w[i] = w[i] << 8 | p[8 * i + j];
  }
  for (int i = 16; i < 80; i++) {
    uint64_t s0 = fsh_rotr64(w[i - 15], 1) ^ fsh_rotr64(w[i - 15], 8) ^ (w[i - 15] >> 7);
    uint64_t s1 = fsh_rotr64(w[i - 2], 19) ^ fsh_rotr64(w[i - 2], 61) ^ (w[i - 2] >> 6);
    w[i] = w[i - 16] + s0 + w[i - 7] + s1;
  }
  uint64_t a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7];
  for (int i = 0; i < 80; i++) {
    uint64_t t1 = hh + (fsh_rotr64(e, 14) ^ fsh_rotr64(e, 18) ^ fsh_rotr64(e, 41)) + ((e & f) ^ (~e & g)) + fsh_sha512_k[i] + w[i];
    uint64_t t2 = (fsh_rotr64(a, 28) ^ fsh_rotr64(a, 34) ^ fsh_rotr64(a, 39)) + ((a & b) ^ (a & c) ^ (b & c));
    hh = g, g = f, f = e, e = d + t1, d = c, c = b, b = a, a = t1 + t2;
  }
  h[0] += a, h[1] += b, h[2] += c, h[3] += d, h[4] += e, h[5] += f, h[6] += g, h[7] += hh;
}

// FIPS 180-4's SHA-1 (which 1, 20 bytes out), SHA-256 (256, 32 bytes), SHA-384 (384, 48 bytes) or
// SHA-512 (512, 64 bytes), taken in pieces: the state words, the bytes past the last whole block,
// and the length so far. Kept here rather than in OpenSSL so that hashing links nothing and can't
// fail.
typedef struct { union { uint32_t w[8]; uint64_t d[8]; } h; uint8_t tail[128]; int64_t length; int64_t which; } fsh_sha_state;
_Static_assert(sizeof(fsh_sha_state) == 208, "std's Hash holds a SHA state in 208 bytes");

static int64_t fsh_sha_block_size(int64_t which) { return which >= 384 ? 128 : 64; }

static void fsh_sha_block(int64_t which, void *h, const uint8_t *p) {
  if (which == 1) fsh_sha1_block(h, p);
  else if (which == 256) fsh_sha256_block(h, p);
  else fsh_sha512_block(h, p);
}

static void fsh_sha_start(fsh_sha_state *s, int64_t which) {
  static const uint32_t h256[8] = {0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19};
  static const uint32_t h1[5] = {0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0};
  static const uint64_t h384[8] = {0xcbbb9d5dc1059ed8, 0x629a292a367cd507, 0x9159015a3070dd17, 0x152fecd8f70e5939, 0x67332667ffc00b31, 0x8eb44a8768581511, 0xdb0c2e0d64f98fa7, 0x47b5481dbefa4fa4};
  static const uint64_t h512[8] = {0x6a09e667f3bcc908, 0xbb67ae8584caa73b, 0x3c6ef372fe94f82b, 0xa54ff53a5f1d36f1, 0x510e527fade682d1, 0x9b05688c2b3e6c1f, 0x1f83d9abfb41bd6b, 0x5be0cd19137e2179};
  memset(s, 0, sizeof *s);
  if (which == 1) memcpy(s->h.w, h1, sizeof h1);
  else if (which == 256) memcpy(s->h.w, h256, sizeof h256);
  else memcpy(s->h.d, which == 384 ? h384 : h512, sizeof h512);
  s->which = which;
}

static void fsh_sha_feed(fsh_sha_state *s, const uint8_t *data, int64_t length) {
  int64_t size = fsh_sha_block_size(s->which);
  int64_t have = s->length % size;
  s->length += length;
  if (have > 0) {
    int64_t take = size - have < length ? size - have : length;
    memcpy(s->tail + have, data, (size_t)take);
    data += take;
    length -= take;
    if (have + take < size) return;
    fsh_sha_block(s->which, &s->h, s->tail);
  }
  for (; length >= size; data += size, length -= size) fsh_sha_block(s->which, &s->h, data);
  memcpy(s->tail, data, (size_t)length);
}

// The length goes in the last 8 bytes of the final block, or the last 16 for SHA-384 and SHA-512.
static void fsh_sha_end(const fsh_sha_state *s, uint8_t *out) {
  fsh_sha_state h = *s;
  int64_t size = fsh_sha_block_size(s->which);
  uint8_t tail[256] = {0};
  int64_t rest = s->length % size;
  memcpy(tail, s->tail, (size_t)rest);
  tail[rest] = 0x80;
  int64_t end = rest < size - size / 8 ? size : 2 * size;
  uint64_t bits = (uint64_t)s->length * 8;
  for (int i = 0; i < 8; i++) tail[end - 1 - i] = (uint8_t)(bits >> (8 * i));
  if (size == 128) tail[end - 9] = (uint8_t)((uint64_t)s->length >> 61);
  for (int64_t i = 0; i < end; i += size) fsh_sha_block(s->which, &h.h, tail + i);
  if (s->which <= 256) {
    int words = s->which == 1 ? 5 : 8;
    for (int i = 0; i < words; i++)
      for (int j = 0; j < 4; j++) out[4 * i + j] = (uint8_t)(h.h.w[i] >> (24 - 8 * j));
  } else {
    int words = s->which == 384 ? 6 : 8;
    for (int i = 0; i < words; i++)
      for (int j = 0; j < 8; j++) out[8 * i + j] = (uint8_t)(h.h.d[i] >> (56 - 8 * j));
  }
}

void fsh_rt_sha(int64_t which, const uint8_t *data, int64_t length, uint8_t *out) {
  fsh_sha_state s;
  fsh_sha_start(&s, which);
  fsh_sha_feed(&s, data, length);
  fsh_sha_end(&s, out);
}

// The same, over a state std keeps as 208 bytes of its own, copied in and out since nothing
// aligns those bytes for the words.
void fsh_rt_sha_start(int64_t which, uint8_t *state) {
  fsh_sha_state s;
  fsh_sha_start(&s, which);
  memcpy(state, &s, sizeof s);
}

void fsh_rt_sha_feed(uint8_t *state, const uint8_t *data, int64_t length) {
  fsh_sha_state s;
  memcpy(&s, state, sizeof s);
  fsh_sha_feed(&s, data, length);
  memcpy(state, &s, sizeof s);
}

void fsh_rt_sha_end(const uint8_t *state, uint8_t *out) {
  fsh_sha_state s;
  memcpy(&s, state, sizeof s);
  fsh_sha_end(&s, out);
}

// CRC-32 as zlib, zip and gzip compute it, over the reflected polynomial 0xEDB88320, continuing
// from crc, the value of the bytes before these.
static const uint32_t fsh_crc32_table[256] = {
  0x00000000, 0x77073096, 0xee0e612c, 0x990951ba, 0x076dc419, 0x706af48f, 0xe963a535, 0x9e6495a3,
  0x0edb8832, 0x79dcb8a4, 0xe0d5e91e, 0x97d2d988, 0x09b64c2b, 0x7eb17cbd, 0xe7b82d07, 0x90bf1d91,
  0x1db71064, 0x6ab020f2, 0xf3b97148, 0x84be41de, 0x1adad47d, 0x6ddde4eb, 0xf4d4b551, 0x83d385c7,
  0x136c9856, 0x646ba8c0, 0xfd62f97a, 0x8a65c9ec, 0x14015c4f, 0x63066cd9, 0xfa0f3d63, 0x8d080df5,
  0x3b6e20c8, 0x4c69105e, 0xd56041e4, 0xa2677172, 0x3c03e4d1, 0x4b04d447, 0xd20d85fd, 0xa50ab56b,
  0x35b5a8fa, 0x42b2986c, 0xdbbbc9d6, 0xacbcf940, 0x32d86ce3, 0x45df5c75, 0xdcd60dcf, 0xabd13d59,
  0x26d930ac, 0x51de003a, 0xc8d75180, 0xbfd06116, 0x21b4f4b5, 0x56b3c423, 0xcfba9599, 0xb8bda50f,
  0x2802b89e, 0x5f058808, 0xc60cd9b2, 0xb10be924, 0x2f6f7c87, 0x58684c11, 0xc1611dab, 0xb6662d3d,
  0x76dc4190, 0x01db7106, 0x98d220bc, 0xefd5102a, 0x71b18589, 0x06b6b51f, 0x9fbfe4a5, 0xe8b8d433,
  0x7807c9a2, 0x0f00f934, 0x9609a88e, 0xe10e9818, 0x7f6a0dbb, 0x086d3d2d, 0x91646c97, 0xe6635c01,
  0x6b6b51f4, 0x1c6c6162, 0x856530d8, 0xf262004e, 0x6c0695ed, 0x1b01a57b, 0x8208f4c1, 0xf50fc457,
  0x65b0d9c6, 0x12b7e950, 0x8bbeb8ea, 0xfcb9887c, 0x62dd1ddf, 0x15da2d49, 0x8cd37cf3, 0xfbd44c65,
  0x4db26158, 0x3ab551ce, 0xa3bc0074, 0xd4bb30e2, 0x4adfa541, 0x3dd895d7, 0xa4d1c46d, 0xd3d6f4fb,
  0x4369e96a, 0x346ed9fc, 0xad678846, 0xda60b8d0, 0x44042d73, 0x33031de5, 0xaa0a4c5f, 0xdd0d7cc9,
  0x5005713c, 0x270241aa, 0xbe0b1010, 0xc90c2086, 0x5768b525, 0x206f85b3, 0xb966d409, 0xce61e49f,
  0x5edef90e, 0x29d9c998, 0xb0d09822, 0xc7d7a8b4, 0x59b33d17, 0x2eb40d81, 0xb7bd5c3b, 0xc0ba6cad,
  0xedb88320, 0x9abfb3b6, 0x03b6e20c, 0x74b1d29a, 0xead54739, 0x9dd277af, 0x04db2615, 0x73dc1683,
  0xe3630b12, 0x94643b84, 0x0d6d6a3e, 0x7a6a5aa8, 0xe40ecf0b, 0x9309ff9d, 0x0a00ae27, 0x7d079eb1,
  0xf00f9344, 0x8708a3d2, 0x1e01f268, 0x6906c2fe, 0xf762575d, 0x806567cb, 0x196c3671, 0x6e6b06e7,
  0xfed41b76, 0x89d32be0, 0x10da7a5a, 0x67dd4acc, 0xf9b9df6f, 0x8ebeeff9, 0x17b7be43, 0x60b08ed5,
  0xd6d6a3e8, 0xa1d1937e, 0x38d8c2c4, 0x4fdff252, 0xd1bb67f1, 0xa6bc5767, 0x3fb506dd, 0x48b2364b,
  0xd80d2bda, 0xaf0a1b4c, 0x36034af6, 0x41047a60, 0xdf60efc3, 0xa867df55, 0x316e8eef, 0x4669be79,
  0xcb61b38c, 0xbc66831a, 0x256fd2a0, 0x5268e236, 0xcc0c7795, 0xbb0b4703, 0x220216b9, 0x5505262f,
  0xc5ba3bbe, 0xb2bd0b28, 0x2bb45a92, 0x5cb36a04, 0xc2d7ffa7, 0xb5d0cf31, 0x2cd99e8b, 0x5bdeae1d,
  0x9b64c2b0, 0xec63f226, 0x756aa39c, 0x026d930a, 0x9c0906a9, 0xeb0e363f, 0x72076785, 0x05005713,
  0x95bf4a82, 0xe2b87a14, 0x7bb12bae, 0x0cb61b38, 0x92d28e9b, 0xe5d5be0d, 0x7cdcefb7, 0x0bdbdf21,
  0x86d3d2d4, 0xf1d4e242, 0x68ddb3f8, 0x1fda836e, 0x81be16cd, 0xf6b9265b, 0x6fb077e1, 0x18b74777,
  0x88085ae6, 0xff0f6a70, 0x66063bca, 0x11010b5c, 0x8f659eff, 0xf862ae69, 0x616bffd3, 0x166ccf45,
  0xa00ae278, 0xd70dd2ee, 0x4e048354, 0x3903b3c2, 0xa7672661, 0xd06016f7, 0x4969474d, 0x3e6e77db,
  0xaed16a4a, 0xd9d65adc, 0x40df0b66, 0x37d83bf0, 0xa9bcae53, 0xdebb9ec5, 0x47b2cf7f, 0x30b5ffe9,
  0xbdbdf21c, 0xcabac28a, 0x53b39330, 0x24b4a3a6, 0xbad03605, 0xcdd70693, 0x54de5729, 0x23d967bf,
  0xb3667a2e, 0xc4614ab8, 0x5d681b02, 0x2a6f2b94, 0xb40bbe37, 0xc30c8ea1, 0x5a05df1b, 0x2d02ef8d,
};

int64_t fsh_rt_crc32(int64_t crc, const uint8_t *data, int64_t length) {
  uint32_t c = ~(uint32_t)crc;
  for (int64_t i = 0; i < length; i++) c = fsh_crc32_table[(c ^ data[i]) & 255] ^ (c >> 8);
  return (int64_t)(uint32_t)~c;
}

// xxHash's XXH32 and XXH64, as its reference implementation computes them, reading input
// little-endian whatever the host.
static const uint32_t FSH_XXP32[5] = {0x9E3779B1U, 0x85EBCA77U, 0xC2B2AE3DU, 0x27D4EB2FU, 0x165667B1U};
static const uint64_t FSH_XXP64[5] = {0x9E3779B185EBCA87ULL, 0xC2B2AE3D27D4EB4FULL, 0x165667B19E3779F9ULL, 0x85EBCA77C2B2AE63ULL, 0x27D4EB2F165667C5ULL};

static uint32_t fsh_le32(const uint8_t *p) { return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24; }
static uint64_t fsh_le64(const uint8_t *p) { return (uint64_t)fsh_le32(p) | (uint64_t)fsh_le32(p + 4) << 32; }
static uint32_t fsh_xx32_round(uint32_t acc, uint32_t lane) { return fsh_rotl(acc + lane * FSH_XXP32[1], 13) * FSH_XXP32[0]; }
static uint64_t fsh_rotl64(uint64_t x, int n) { return (x << n) | (x >> (64 - n)); }
static uint64_t fsh_xx64_round(uint64_t acc, uint64_t lane) { return fsh_rotl64(acc + lane * FSH_XXP64[1], 31) * FSH_XXP64[0]; }
static uint64_t fsh_xx64_merge(uint64_t acc, uint64_t v) { return (acc ^ fsh_xx64_round(0, v)) * FSH_XXP64[0] + FSH_XXP64[3]; }

int64_t fsh_rt_xxhash32(int64_t seed64, const uint8_t *p, int64_t length) {
  uint32_t seed = (uint32_t)seed64, h;
  const uint8_t *end = p + length;
  if (length >= 16) {
    uint32_t v1 = seed + FSH_XXP32[0] + FSH_XXP32[1], v2 = seed + FSH_XXP32[1], v3 = seed, v4 = seed - FSH_XXP32[0];
    for (; end - p >= 16; p += 16) {
      v1 = fsh_xx32_round(v1, fsh_le32(p));
      v2 = fsh_xx32_round(v2, fsh_le32(p + 4));
      v3 = fsh_xx32_round(v3, fsh_le32(p + 8));
      v4 = fsh_xx32_round(v4, fsh_le32(p + 12));
    }
    h = fsh_rotl(v1, 1) + fsh_rotl(v2, 7) + fsh_rotl(v3, 12) + fsh_rotl(v4, 18);
  } else {
    h = seed + FSH_XXP32[4];
  }
  h += (uint32_t)length;
  for (; end - p >= 4; p += 4) h = fsh_rotl(h + fsh_le32(p) * FSH_XXP32[2], 17) * FSH_XXP32[3];
  for (; p < end; p++) h = fsh_rotl(h + *p * FSH_XXP32[4], 11) * FSH_XXP32[0];
  h ^= h >> 15, h *= FSH_XXP32[1], h ^= h >> 13, h *= FSH_XXP32[2], h ^= h >> 16;
  return (int64_t)h;
}

uint64_t fsh_rt_xxhash64(uint64_t seed, const uint8_t *p, int64_t length) {
  uint64_t h;
  const uint8_t *end = p + length;
  if (length >= 32) {
    uint64_t v1 = seed + FSH_XXP64[0] + FSH_XXP64[1], v2 = seed + FSH_XXP64[1], v3 = seed, v4 = seed - FSH_XXP64[0];
    for (; end - p >= 32; p += 32) {
      v1 = fsh_xx64_round(v1, fsh_le64(p));
      v2 = fsh_xx64_round(v2, fsh_le64(p + 8));
      v3 = fsh_xx64_round(v3, fsh_le64(p + 16));
      v4 = fsh_xx64_round(v4, fsh_le64(p + 24));
    }
    h = fsh_rotl64(v1, 1) + fsh_rotl64(v2, 7) + fsh_rotl64(v3, 12) + fsh_rotl64(v4, 18);
    h = fsh_xx64_merge(h, v1), h = fsh_xx64_merge(h, v2), h = fsh_xx64_merge(h, v3), h = fsh_xx64_merge(h, v4);
  } else {
    h = seed + FSH_XXP64[4];
  }
  h += (uint64_t)length;
  for (; end - p >= 8; p += 8) h = fsh_rotl64(h ^ fsh_xx64_round(0, fsh_le64(p)), 27) * FSH_XXP64[0] + FSH_XXP64[3];
  if (end - p >= 4) h = fsh_rotl64(h ^ (uint64_t)fsh_le32(p) * FSH_XXP64[0], 23) * FSH_XXP64[1] + FSH_XXP64[2], p += 4;
  for (; p < end; p++) h = fsh_rotl64(h ^ *p * FSH_XXP64[4], 11) * FSH_XXP64[0];
  h ^= h >> 33, h *= FSH_XXP64[1], h ^= h >> 29, h *= FSH_XXP64[2], h ^= h >> 32;
  return h;
}

// Standard input, read on the blocking pool: a pipe, a terminal and a redirected file all read
// alike, and stdin's flags stay as they are, since a terminal shares them with the shell and
// O_NONBLOCK on it would break the shell after the program exits. Every reader takes from one
// buffer, so lines and whole-input reads interleave without losing bytes. The unread bytes are
// those from start to len, the first scanned of them known to hold no newline. One thread at a
// time reads, with the lock let go, so what is buffered can be taken meanwhile; reads counts them.
static pthread_mutex_t fsh_stdin_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t fsh_stdin_read = PTHREAD_COND_INITIALIZER;
static uint8_t *fsh_stdin_buf = NULL;
static size_t fsh_stdin_start = 0, fsh_stdin_len = 0, fsh_stdin_cap = 0, fsh_stdin_scanned = 0;
static int64_t fsh_stdin_reads = 0, fsh_stdin_taken = 0;
static int fsh_stdin_reading = 0, fsh_stdin_eof = 0;

// Adds one more chunk to the buffer, or waits for the one another thread is reading. Called with
// the lock held, and lets it go while it waits. An error reading ends the input.
static void fsh_stdin_more(void) {
  if (fsh_stdin_reading) {
    int64_t seen = fsh_stdin_reads;
    while (fsh_stdin_reads == seen) pthread_cond_wait(&fsh_stdin_read, &fsh_stdin_lock);
    return;
  }
  if (fsh_stdin_start > 0) {
    memmove(fsh_stdin_buf, fsh_stdin_buf + fsh_stdin_start, fsh_stdin_len - fsh_stdin_start);
    fsh_stdin_len -= fsh_stdin_start;
    fsh_stdin_start = 0;
  }
  if (fsh_stdin_cap - fsh_stdin_len < 65536) {
    fsh_stdin_cap = fsh_stdin_cap * 2 + 65536;
    fsh_stdin_buf = fsh_xrealloc(fsh_stdin_buf, fsh_stdin_cap);
  }
  // Only a reading thread moves the buffer or writes past len, so this place stays its own.
  uint8_t *at = fsh_stdin_buf + fsh_stdin_len;
  size_t room = fsh_stdin_cap - fsh_stdin_len;
  fsh_stdin_reading = 1;
  pthread_mutex_unlock(&fsh_stdin_lock);
  ssize_t got;
  for (;;) {
    got = read(0, at, room);
    if (got < 0 && errno == EINTR) continue;
    // A stdin some other process left non-blocking: wait for it rather than spin.
    if (got < 0 && errno == EAGAIN) {
      struct pollfd p = { .fd = 0, .events = POLLIN };
      poll(&p, 1, -1);
      continue;
    }
    break;
  }
  pthread_mutex_lock(&fsh_stdin_lock);
  if (got > 0) fsh_stdin_len += (size_t)got;
  else fsh_stdin_eof = 1;
  fsh_stdin_reading = 0;
  fsh_stdin_reads++;
  pthread_cond_broadcast(&fsh_stdin_read);
}

static void fsh_stdin_drop(size_t n) {
  fsh_stdin_start += n;
  fsh_stdin_taken += (int64_t)n;
  if (n > 0) fsh_stdin_scanned = 0;
  if (fsh_stdin_start == fsh_stdin_len && !fsh_stdin_reading) {
    fsh_stdin_start = 0;
    fsh_stdin_len = 0;
    if (fsh_stdin_cap > 65536) {
      free(fsh_stdin_buf);
      fsh_stdin_buf = NULL;
      fsh_stdin_cap = 0;
    }
  }
}

// The next line's length with its newline, with whole 1 everything left, and with whole 2 what
// has arrived, waiting for a read when nothing has; -1 when nothing is left. Its bytes are copied
// to at and taken only when they fit in cap, so a caller whose buffer is too small asks again
// with one of the length given; whole 3 is 2 with the bytes left for fsh_rt_stdin_skip to take.
// Without wait it never blocks: when that takes another read, it gives -2 less the reads made so
// far, for fsh_rt_stdin_fill.
int64_t fsh_rt_stdin_take(uint8_t *at, int64_t cap, int64_t whole, int32_t wait) {
  pthread_mutex_lock(&fsh_stdin_lock);
  size_t n = 0;
  for (;;) {
    size_t left = fsh_stdin_len - fsh_stdin_start;
    if (whole >= 2 && left > 0) {
      n = left;
      break;
    }
    if (whole == 0 && left > fsh_stdin_scanned) {
      uint8_t *from = fsh_stdin_buf + fsh_stdin_start;
      uint8_t *nl = memchr(from + fsh_stdin_scanned, '\n', left - fsh_stdin_scanned);
      if (nl) {
        n = (size_t)(nl - from) + 1;
        break;
      }
      fsh_stdin_scanned = left;
    }
    if (fsh_stdin_eof) {
      n = left;
      break;
    }
    if (!wait) {
      int64_t asked = -2 - fsh_stdin_reads;
      pthread_mutex_unlock(&fsh_stdin_lock);
      return asked;
    }
    fsh_stdin_more();
  }
  int64_t result = n == 0 ? -1 : (int64_t)n;
  if (n > 0 && (int64_t)n <= cap) {
    memcpy(at, fsh_stdin_buf + fsh_stdin_start, n);
    if (whole != 3) fsh_stdin_drop(n);
  }
  pthread_mutex_unlock(&fsh_stdin_lock);
  return result;
}

// Takes n bytes a reader has looked at, unless something has been taken since the count given; the
// bytes taken so far, or -1. With n 0 and a count below 0, only that.
int64_t fsh_rt_stdin_skip(int64_t n, int64_t taken) {
  pthread_mutex_lock(&fsh_stdin_lock);
  int64_t result = -1;
  if (taken < 0 || taken == fsh_stdin_taken) {
    fsh_stdin_drop((size_t)n);
    result = fsh_stdin_taken;
  }
  pthread_mutex_unlock(&fsh_stdin_lock);
  return result;
}

// Waits for the read after the first `reads`, taking nothing: at once when it is already made.
void fsh_rt_stdin_fill(int64_t reads) {
  pthread_mutex_lock(&fsh_stdin_lock);
  if (fsh_stdin_reads == reads && !fsh_stdin_eof) fsh_stdin_more();
  pthread_mutex_unlock(&fsh_stdin_lock);
}

// Math.random(): 53 random bits as a double in [0, 1), from words each thread reads in bulk.
static _Thread_local uint64_t fsh_random_words[64];
static _Thread_local int32_t fsh_random_left = 0;

double fsh_rt_math_random(void) {
  if (fsh_random_left == 0) {
    fsh_rt_random_fill((uint8_t *)fsh_random_words, sizeof fsh_random_words);
    fsh_random_left = 64;
  }
  return (double)(fsh_random_words[--fsh_random_left] >> 11) * 0x1.0p-53;
}

// performance.now(): milliseconds, with fractions, since the program started, from a clock that
// only goes forward.
static struct timespec fsh_started;
static struct timespec fsh_started_wall;

__attribute__((constructor)) static void fsh_start_clock(void) {
  clock_gettime(CLOCK_MONOTONIC, &fsh_started);
  clock_gettime(CLOCK_REALTIME, &fsh_started_wall);
}

// performance.timeOrigin: the Unix time in milliseconds, with fractions, performance.now() counts
// from.
double fsh_rt_performance_time_origin(void) {
  fsh_sim_init();
  if (FSH_VIRTUAL) return (double)FSH_SIM_EPOCH_MS;
  return (double)fsh_started_wall.tv_sec * 1e3 + (double)fsh_started_wall.tv_nsec / 1e6;
}

double fsh_rt_performance_now(void) {
  fsh_sim_init();
  if (FSH_VIRTUAL) return (double)fsh_sim_now_ns / 1e6;
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return (double)(t.tv_sec - fsh_started.tv_sec) * 1e3 + (double)(t.tv_nsec - fsh_started.tv_nsec) / 1e6;
}

// process.hrtime(): nanoseconds from the same clock, counted from an arbitrary point, as Node's are.
int64_t fsh_rt_hrtime(void) {
  fsh_sim_init();
  if (FSH_VIRTUAL) return fsh_sim_now_ns;
  return fsh_mono_ns();
}

#if !defined(_WIN32) && !defined(__wasi__)
#include <sys/resource.h>
#endif
#ifdef __APPLE__
#include <mach/mach.h>
#include <malloc/malloc.h>
#elif defined(__GLIBC__)
#include <malloc.h>
#endif

// process.ppid; 0 where there are no processes.
int64_t fsh_rt_ppid(void) {
#if defined(_WIN32) || defined(__wasi__)
  return 0;
#else
  return (int64_t)getppid();
#endif
}

// process.memoryUsage(): out[0] the process footprint (phys_footprint on macOS so compressed pages
// are counted, resident set size elsewhere), out[1] the bytes malloc holds from the system and
// out[2] those in use, as Node's rss, heapTotal and heapUsed. Fish has no separate heap, so
// malloc's is the one reported; where it can't be read, both are 0.
void fsh_rt_memory_usage(int64_t *out) {
  out[0] = out[1] = out[2] = 0;
#ifdef __APPLE__
  task_vm_info_data_t vm;
  mach_msg_type_number_t vm_count = TASK_VM_INFO_COUNT;
  if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vm, &vm_count) == KERN_SUCCESS) {
    out[0] = (int64_t)vm.phys_footprint;
  } else {
    struct mach_task_basic_info info;
    mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
    if (task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info, &count) == KERN_SUCCESS) out[0] = (int64_t)info.resident_size;
  }
  malloc_statistics_t stats;
  malloc_zone_statistics(NULL, &stats);
  out[1] = (int64_t)stats.size_allocated;
  out[2] = (int64_t)stats.size_in_use;
#elif defined(__linux__)
  FILE *f = fsh_fopen_cloexec("/proc/self/statm", "r");
  long long pages = 0, resident = 0;
  if (f) {
    if (fscanf(f, "%lld %lld", &pages, &resident) == 2) out[0] = (int64_t)resident * (int64_t)sysconf(_SC_PAGESIZE);
    fclose(f);
  }
#if defined(__GLIBC__) && (__GLIBC__ > 2 || (__GLIBC__ == 2 && __GLIBC_MINOR__ >= 33))
  struct mallinfo2 m = mallinfo2();
  out[1] = (int64_t)(m.arena + m.hblkhd);
  out[2] = (int64_t)(m.uordblks + m.hblkhd);
#endif
#endif
}

// process.resourceUsage(): getrusage's 16 fields in Node's order and units, CPU times in
// microseconds and maxRSS in kilobytes, which macOS reports in bytes.
void fsh_rt_resource_usage(int64_t *out) {
  memset(out, 0, 16 * sizeof *out);
#if !defined(_WIN32) && !defined(__wasi__)
  struct rusage r;
  if (getrusage(RUSAGE_SELF, &r) != 0) return;
  out[0] = (int64_t)r.ru_utime.tv_sec * 1000000 + r.ru_utime.tv_usec;
  out[1] = (int64_t)r.ru_stime.tv_sec * 1000000 + r.ru_stime.tv_usec;
#ifdef __APPLE__
  out[2] = (int64_t)r.ru_maxrss / 1024;
#else
  out[2] = (int64_t)r.ru_maxrss;
#endif
  out[3] = r.ru_ixrss;
  out[4] = r.ru_idrss;
  out[5] = r.ru_isrss;
  out[6] = r.ru_minflt;
  out[7] = r.ru_majflt;
  out[8] = r.ru_nswap;
  out[9] = r.ru_inblock;
  out[10] = r.ru_oublock;
  out[11] = r.ru_msgsnd;
  out[12] = r.ru_msgrcv;
  out[13] = r.ru_nsignals;
  out[14] = r.ru_nvcsw;
  out[15] = r.ru_nivcsw;
#endif
}

#if !defined(_WIN32) && !defined(__wasi__)
#ifdef __APPLE__
#include <sys/sysctl.h>
#endif

// The soft open-file limit raised to the hard one before main, as Go does, so a server isn't
// held to the 256 or 1024 descriptors a shell hands it. macOS refuses a soft limit above
// kern.maxfilesperproc, which an unlimited hard limit is. A refusal leaves the limit as it was.
__attribute__((constructor)) static void fsh_raise_nofile(void) {
  struct rlimit l;
  if (getrlimit(RLIMIT_NOFILE, &l) != 0 || l.rlim_cur == l.rlim_max) return;
  rlim_t want = l.rlim_max;
#ifdef __APPLE__
  int most = 0;
  size_t size = sizeof most;
  if (sysctlbyname("kern.maxfilesperproc", &most, &size, NULL, 0) == 0 && most > 0 && want > (rlim_t)most) want = (rlim_t)most;
#endif
  if (want <= l.rlim_cur) return;
  l.rlim_cur = want;
  setrlimit(RLIMIT_NOFILE, &l);
}

// std:process's ResourceName, by its index there.
static const int fsh_rlimit_resources[] = {RLIMIT_CORE, RLIMIT_CPU, RLIMIT_DATA, RLIMIT_FSIZE, RLIMIT_NOFILE, RLIMIT_STACK, RLIMIT_AS, RLIMIT_NPROC, RLIMIT_MEMLOCK};

static int64_t fsh_rlimit_out(rlim_t v) {
  return v == RLIM_INFINITY || v > (rlim_t)INT64_MAX ? INT64_MAX : (int64_t)v;
}

static rlim_t fsh_rlimit_in(int64_t v) {
  return v == INT64_MAX ? RLIM_INFINITY : (rlim_t)v;
}
#endif

// process.getResourceLimit: out[0] the soft limit, out[1] the hard, unlimited as INT64_MAX. 0, or
// the errno.
int64_t fsh_rt_get_rlimit(int64_t resource, int64_t *out) {
#if defined(_WIN32) || defined(__wasi__)
  (void)resource;
  out[0] = out[1] = INT64_MAX;
  return 0;
#else
  struct rlimit l;
  if (getrlimit(fsh_rlimit_resources[resource], &l) != 0) return errno;
  out[0] = fsh_rlimit_out(l.rlim_cur);
  out[1] = fsh_rlimit_out(l.rlim_max);
  return 0;
#endif
}

// process.setResourceLimit: 0, or the errno setrlimit failed with.
int64_t fsh_rt_set_rlimit(int64_t resource, int64_t soft, int64_t hard) {
#if defined(_WIN32) || defined(__wasi__)
  (void)resource;
  (void)soft;
  (void)hard;
  return ENOSYS;
#else
  struct rlimit l = {fsh_rlimit_in(soft), fsh_rlimit_in(hard)};
  return setrlimit(fsh_rlimit_resources[resource], &l) == 0 ? 0 : errno;
#endif
}

// On-demand process health queries for std:metrics; zero cost when metrics are not scraped.
int64_t fsh_rt_metrics_resident_memory_bytes(void) {
#ifdef __APPLE__
  struct mach_task_basic_info info;
  mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
  if (task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info, &count) == KERN_SUCCESS) {
    return (int64_t)info.resident_size;
  }
  return 0;
#elif defined(__linux__)
  FILE *f = fsh_fopen_cloexec("/proc/self/statm", "r");
  if (f) {
    long long pages = 0, resident = 0;
    int got = fscanf(f, "%lld %lld", &pages, &resident);
    fclose(f);
    if (got == 2 && resident >= 0) {
      long page_size = sysconf(_SC_PAGESIZE);
      if (page_size > 0) return (int64_t)resident * (int64_t)page_size;
    }
  }
  struct rusage r;
  if (getrusage(RUSAGE_SELF, &r) == 0 && r.ru_maxrss > 0) {
    return (int64_t)r.ru_maxrss * 1024;
  }
  return 0;
#else
  return 0;
#endif
}

double fsh_rt_metrics_cpu_seconds(void) {
#if !defined(_WIN32) && !defined(__wasi__)
  struct rusage r;
  if (getrusage(RUSAGE_SELF, &r) != 0) return 0.0;
  double user = (double)r.ru_utime.tv_sec + (double)r.ru_utime.tv_usec / 1e6;
  double sys = (double)r.ru_stime.tv_sec + (double)r.ru_stime.tv_usec / 1e6;
  return user + sys;
#else
  return 0.0;
#endif
}

int64_t fsh_rt_metrics_open_fds(void) {
#if defined(__APPLE__) || defined(__linux__)
#ifdef __APPLE__
  const char *path = "/dev/fd";
#else
  const char *path = "/proc/self/fd";
#endif
  DIR *d = opendir(path);
  if (!d) return -1;
  int dfd = dirfd(d);
  int64_t count = 0;
  struct dirent *ent;
  while ((ent = readdir(d)) != NULL) {
    if (ent->d_name[0] < '0' || ent->d_name[0] > '9') continue;
    if (dfd >= 0) {
      char *end = NULL;
      long fd = strtol(ent->d_name, &end, 10);
      if (end && *end == '\0' && fd == (long)dfd) continue;
    }
    count++;
  }
  closedir(d);
  return count;
#else
  return -1;
#endif
}

int64_t fsh_rt_metrics_max_fds(void) {
#if !defined(_WIN32) && !defined(__wasi__)
  struct rlimit l;
  if (getrlimit(RLIMIT_NOFILE, &l) != 0) return 0;
  if (l.rlim_cur == RLIM_INFINITY || l.rlim_cur > (rlim_t)INT64_MAX) return 0;
  return (int64_t)l.rlim_cur;
#else
  return 0;
#endif
}

double fsh_rt_metrics_start_time_seconds(void) {
  fsh_sim_init();
  if (FSH_VIRTUAL) return (double)FSH_SIM_EPOCH_MS / 1e3;
  return (double)fsh_started_wall.tv_sec + (double)fsh_started_wall.tv_nsec / 1e9;
}

// process.exitCode: the status a normal end of main, or process.exit() with no code, exits with.
static int fsh_exit_code_set = 0;
static int64_t fsh_exit_code = 0;

void fsh_rt_exit_code_set(int64_t set, int64_t code) {
  fsh_exit_code_set = set != 0;
  fsh_exit_code = set != 0 ? code : 0;
}

int64_t fsh_rt_exit_code_is_set(void) { return fsh_exit_code_set; }

int32_t fsh_rt_exit_code(void) { return (int32_t)fsh_exit_code; }

// process.on("exit") and "beforeExit": each listener's callable, a block and its vtable, run once
// at a normal exit with the code in hand, then dropped. Listeners run outside the lock, so one
// may register another, which runs in its turn.
typedef struct { void *block; void **vtable; int32_t before; } fsh_exit_hook;
static pthread_mutex_t fsh_exit_hooks_lock = PTHREAD_MUTEX_INITIALIZER;
static fsh_exit_hook *fsh_exit_hooks = NULL;
static int64_t fsh_exit_hook_count = 0, fsh_exit_hook_capacity = 0;
// Set once a thread starts on the exit listeners, and on that thread, so process.exit() inside one
// exits at once.
static int32_t fsh_exit_hooks_running = 0;
static _Thread_local int32_t fsh_in_exit_hooks = 0;
// Set once an async main's own exit code was taken, before its beforeExit listeners ran.
static int32_t fsh_exit_code_given = 0;

// Drops the listeners no exit ran, unrun.
static void fsh_exit_hooks_drop(void) {
  for (int64_t at = 0; at < fsh_exit_hook_count; at++) ((void (*)(void *))fsh_exit_hooks[at].vtable[0])(fsh_exit_hooks[at].block);
  fsh_exit_hook_count = 0;
  free(fsh_exit_hooks);
  fsh_exit_hooks = NULL;
  fsh_exit_hook_capacity = 0;
}

void fsh_rt_exit_hook(void *block, void **vtable, int32_t before) {
  pthread_mutex_lock(&fsh_exit_hooks_lock);
  fsh_exit_hooks_end = fsh_exit_hooks_drop;
  if (fsh_exit_hook_count == fsh_exit_hook_capacity) {
    fsh_exit_hook_capacity = fsh_exit_hook_capacity ? fsh_exit_hook_capacity * 2 : 4;
    fsh_exit_hooks = fsh_xrealloc(fsh_exit_hooks, fsh_exit_hook_capacity * sizeof(fsh_exit_hook));
  }
  fsh_exit_hooks[fsh_exit_hook_count++] = (fsh_exit_hook){ block, vtable, before };
  pthread_mutex_unlock(&fsh_exit_hooks_lock);
}

// Whether a beforeExit listener is waiting to run.
static int fsh_before_exit_waits(void) {
  pthread_mutex_lock(&fsh_exit_hooks_lock);
  int64_t at = 0;
  while (at < fsh_exit_hook_count && !fsh_exit_hooks[at].before) at++;
  int waits = at < fsh_exit_hook_count;
  pthread_mutex_unlock(&fsh_exit_hooks_lock);
  return waits;
}

// Runs and drops the first listener of the kind wanted, giving 0 once none is left.
static int fsh_exit_hook_next(int32_t before) {
  pthread_mutex_lock(&fsh_exit_hooks_lock);
  int64_t at = 0;
  while (at < fsh_exit_hook_count && fsh_exit_hooks[at].before != before) at++;
  if (at == fsh_exit_hook_count) return pthread_mutex_unlock(&fsh_exit_hooks_lock), 0;
  fsh_exit_hook h = fsh_exit_hooks[at];
  memmove(&fsh_exit_hooks[at], &fsh_exit_hooks[at + 1], (fsh_exit_hook_count - at - 1) * sizeof(fsh_exit_hook));
  fsh_exit_hook_count--;
  pthread_mutex_unlock(&fsh_exit_hooks_lock);
  ((void (*)(void *, int64_t))h.vtable[3])(h.block, fsh_exit_code);
  ((void (*)(void *))h.vtable[0])(h.block);
  return 1;
}

_Noreturn void fsh_rt_exit(int64_t code);

// What the threads process.exit() stopped for good never let go of: their tokens, which mark the
// locks, the JS engine and the lazy values they hold, and the RwLocks they read, which carry none.
static pthread_mutex_t fsh_halted_lock = PTHREAD_MUTEX_INITIALIZER;
static int32_t *fsh_halted_tokens = NULL;
static int64_t fsh_halted_token_count = 0;
static int32_t **fsh_halted_reads = NULL;
static int64_t fsh_halted_read_count = 0;
static int32_t fsh_halted_any = 0;
// The token this thread had when it called process.exit(), whose listeners run under another.
static _Thread_local int32_t fsh_exit_token = 0;

static void fsh_halt(void) {
  if (!fsh_token) return;
  pthread_mutex_lock(&fsh_halted_lock);
  fsh_halted_tokens = fsh_xrealloc(fsh_halted_tokens, (fsh_halted_token_count + 1) * sizeof(int32_t));
  fsh_halted_tokens[fsh_halted_token_count++] = fsh_token;
  if (fsh_reading_count > 0) {
    fsh_halted_reads = fsh_xrealloc(fsh_halted_reads, (fsh_halted_read_count + fsh_reading_count) * sizeof(int32_t *));
    memcpy(fsh_halted_reads + fsh_halted_read_count, fsh_reading, fsh_reading_count * sizeof(int32_t *));
    fsh_halted_read_count += fsh_reading_count;
  }
  __atomic_store_n(&fsh_halted_any, 1, __ATOMIC_SEQ_CST);
  pthread_mutex_unlock(&fsh_halted_lock);
  fsh_lock_wake_all();
}

// Whether a wait on word can never end: holder, its token or 0 for readers, was stopped for good.
static int fsh_halted(int32_t *word, int32_t holder) {
  if (!__atomic_load_n(&fsh_halted_any, __ATOMIC_SEQ_CST)) return 0;
  pthread_mutex_lock(&fsh_halted_lock);
  int found = 0;
  if (holder) for (int64_t i = 0; i < fsh_halted_token_count && !found; i++) found = fsh_halted_tokens[i] == holder;
  else for (int64_t i = 0; i < fsh_halted_read_count && !found; i++) found = fsh_halted_reads[i] == word;
  pthread_mutex_unlock(&fsh_halted_lock);
  return found;
}

// Another thread already running the exit listeners ends the process when they are done, so one
// that would end it meanwhile, cutting them short, waits here for that instead.
static void fsh_exit_elsewhere(void) {
  if (!fsh_in_exit_hooks && __atomic_load_n(&fsh_exit_hooks_running, __ATOMIC_ACQUIRE)) fsh_halt();
  struct timespec hour = { 3600, 0 };
  while (!fsh_in_exit_hooks && __atomic_load_n(&fsh_exit_hooks_running, __ATOMIC_ACQUIRE)) nanosleep(&hour, NULL);
}

static void fsh_exit_begin(void) {
  if (__atomic_exchange_n(&fsh_exit_hooks_running, 1, __ATOMIC_ACQ_REL)) fsh_exit_elsewhere();
  fsh_in_exit_hooks = 1;
  fsh_halt();
  fsh_exit_token = fsh_token;
  fsh_token = 0;
}

// A wait that can never end: in an exit listener the program ends without the listeners left, and
// any other thread stops here, which ends the waits for what it holds in turn.
static void fsh_exit_give_up(void) {
  if (fsh_in_exit_hooks) fsh_rt_exit(fsh_exit_code);
  fsh_exit_elsewhere();
}

// A normal end of main: a main giving an i32 (returned) sets process.exitCode to it, beforeExit's
// listeners run and then exit's, each given the code, and the code process.exitCode then holds,
// which a listener may have changed, is the one to exit with.
int32_t fsh_rt_exiting(int32_t returned, int32_t code) {
  fsh_exit_elsewhere();
  if (returned && !fsh_exit_code_given) fsh_rt_exit_code_set(1, code);
  while (fsh_exit_hook_next(1)) {}
  fsh_exit_begin();
  while (fsh_exit_hook_next(0)) {}
  return (int32_t)fsh_exit_code;
}

// process.exit: exit's listeners run with the code, unless one is calling it, then output is
// flushed and the process ended at once, so what is still alive isn't reported as leaked. The
// workers start no other poll meanwhile, as nothing else runs in Node.
__attribute__((noinline)) _Noreturn void fsh_rt_exit(int64_t code) {
  if (!fsh_in_exit_hooks) {
    fsh_exit_begin();
    fsh_exit_frame = __builtin_frame_address(0);
    // A listener's panic unwinds no further than this call, so to no JS frame that led to it.
    fsh_in_js = 0;
    __atomic_store_n(&fsh_stopping, 1, __ATOMIC_SEQ_CST);
    fsh_rt_exit_code_set(1, code);
    while (fsh_exit_hook_next(0)) {}
    code = fsh_exit_code;
  }
  fflush(NULL);
  fsh_abandoned = 1;
  exit((int)code);
}

// A value to print as Node's util.inspect prints it: a tree codegen builds, laid out here by
// a port of Node's formatValue, reduceToSingleString and groupArrayElements, with its defaults:
// depth 2, a break length of 80, compact 3, 100 elements and 10000 characters at most.
enum { FSH_INSP_TEXT, FSH_INSP_STRING, FSH_INSP_OBJECT, FSH_INSP_ARRAY, FSH_INSP_MAP, FSH_INSP_SET, FSH_INSP_VARIANT };

typedef struct fsh_insp {
  int32_t kind;
  // A number's text, set once it is a number, as an array's grouping pads them to the right.
  int32_t numeric;
  // TEXT: what it prints as; STRING: its bytes, quoted where it isn't printed on its own;
  // OBJECT: a class's name, or empty; VARIANT: the member's name.
  char *text;
  int64_t length;
  // The fields' keys, for an OBJECT, and their lengths, as a dictionary's key may hold a NUL.
  char **keys;
  int64_t *lengths;
  // The parts: fields, elements, members, a Map's keys and values in turn, a member's values.
  struct fsh_insp **items;
  int64_t count, room;
  // An ARRAY's, Map's or Set's size, of which the first 100 are kept.
  int64_t size;
  // An Error's OBJECT, its text the bracketed header printed in place of its stack, and
  // what it is past the depth, its class's name bracketed.
  int32_t error;
  // An OBJECT whose bracketed keys are written as they are, unquoted and unescaped.
  int32_t shown;
  char *cut;
} fsh_insp;

static fsh_insp *fsh_insp_new(int32_t kind, const char *text, int64_t length) {
  fsh_insp *v = fsh_rt_alloc(sizeof(fsh_insp));
  memset(v, 0, sizeof *v);
  v->kind = kind;
  v->text = fsh_rt_alloc(length + 1);
  memcpy(v->text, text, length);
  v->text[length] = 0;
  v->length = length;
  return v;
}

static void fsh_insp_add_n(fsh_insp *v, fsh_insp *item, const char *key, int64_t n) {
  if (v->count == v->room) {
    int64_t room = v->room ? v->room * 2 : 4;
    fsh_insp **items = fsh_rt_alloc(room * sizeof(fsh_insp *));
    char **keys = fsh_rt_alloc(room * sizeof(char *));
    int64_t *lengths = fsh_rt_alloc(room * sizeof(int64_t));
    if (v->count) {
      memcpy(items, v->items, v->count * sizeof(fsh_insp *));
      memcpy(keys, v->keys, v->count * sizeof(char *));
      memcpy(lengths, v->lengths, v->count * sizeof(int64_t));
    }
    fsh_rt_free(v->items);
    fsh_rt_free(v->keys);
    fsh_rt_free(v->lengths);
    v->items = items;
    v->keys = keys;
    v->lengths = lengths;
    v->room = room;
  }
  v->items[v->count] = item;
  v->keys[v->count] = NULL;
  v->lengths[v->count] = 0;
  if (key) {
    v->keys[v->count] = fsh_rt_alloc(n + 1);
    memcpy(v->keys[v->count], key, n);
    v->keys[v->count][n] = 0;
    v->lengths[v->count] = n;
  }
  v->count++;
}

static void fsh_insp_add(fsh_insp *v, fsh_insp *item, const char *key) {
  fsh_insp_add_n(v, item, key, key ? (int64_t)strlen(key) : 0);
}

static void fsh_insp_free(fsh_insp *v) {
  for (int64_t i = 0; i < v->count; i++) {
    fsh_insp_free(v->items[i]);
    fsh_rt_free(v->keys[i]);
  }
  fsh_rt_free(v->items);
  fsh_rt_free(v->keys);
  fsh_rt_free(v->lengths);
  fsh_rt_free(v->text);
  fsh_rt_free(v->cut);
  fsh_rt_free(v);
}

fsh_insp *fsh_rt_insp_text(const char *text) {
  return fsh_insp_new(FSH_INSP_TEXT, text, strlen(text));
}

// A bigint as console.log shows one, its digits then 'n'.
fsh_insp *fsh_rt_insp_bigint(const struct fsh_big *n) {
  fsh_str *digits = fsh_rt_big_text(n, 10);
  FSH_OPEN(digits);
  char *text = fsh_rt_alloc(digits->length + 2);
  memcpy(text, digits->bytes, digits->length);
  text[digits->length] = 'n';
  fsh_insp *v = fsh_insp_new(FSH_INSP_TEXT, text, digits->length + 1);
  v->numeric = 1;
  fsh_rt_free(text);
  fsh_rt_str_release(digits);
  return v;
}

fsh_insp *fsh_rt_insp_i128(__int128 n) {
  char text[41];
  fsh_insp *v = fsh_insp_new(FSH_INSP_TEXT, text, fsh_i128_digits(n, text));
  v->numeric = 1;
  return v;
}

fsh_insp *fsh_rt_insp_u128(unsigned __int128 n) {
  char text[41];
  fsh_insp *v = fsh_insp_new(FSH_INSP_TEXT, text, fsh_digits128(n, 0, text));
  v->numeric = 1;
  return v;
}

fsh_insp *fsh_rt_insp_i64(int64_t n) {
  char text[24];
  fsh_insp *v = fsh_insp_new(FSH_INSP_TEXT, text, snprintf(text, sizeof text, "%lld", (long long)n));
  v->numeric = 1;
  return v;
}

fsh_insp *fsh_rt_insp_u64(uint64_t n) {
  char text[24];
  fsh_insp *v = fsh_insp_new(FSH_INSP_TEXT, text, snprintf(text, sizeof text, "%llu", (unsigned long long)n));
  v->numeric = 1;
  return v;
}

// A float as String(x) writes it, and -0 as -0.
fsh_insp *fsh_rt_insp_f64(double x, int32_t single) {
  char text[40];
  if (x == 0 && signbit(x)) strcpy(text, "-0");
  else fsh_format(x, single, text);
  fsh_insp *v = fsh_insp_new(FSH_INSP_TEXT, text, strlen(text));
  v->numeric = 1;
  return v;
}

fsh_insp *fsh_rt_insp_string(fsh_str *s) {
  FSH_OPEN(s);
  return fsh_insp_new(FSH_INSP_STRING, s->bytes, s->length);
}

// Text printed as it is, unquoted, which it takes over.
fsh_insp *fsh_rt_insp_raw(fsh_str *s) {
  FSH_OPEN(s);
  fsh_insp *v = fsh_insp_new(FSH_INSP_TEXT, s->bytes, s->length);
  fsh_rt_str_release(s);
  return v;
}

fsh_insp *fsh_rt_insp_object(const char *name) {
  return fsh_insp_new(FSH_INSP_OBJECT, name, strlen(name));
}

void fsh_rt_insp_field(fsh_insp *object, const char *key, fsh_insp *value) {
  fsh_insp_add(object, value, key);
}


// std:cli's terminal modes. The settings standard input's terminal had before the first change are
// kept and put back by fsh_rt_tty_restore, which also runs at exit, a panic's included, and on a
// signal that would end the program, so the terminal is never left without echo.
#if defined(_WIN32) || defined(__wasi__)
int64_t fsh_rt_tty_set(int64_t mode) {
  (void)mode;
  return -1;
}
void fsh_rt_tty_restore(void) {}
#else
#include <termios.h>
static struct termios fsh_tty_saved;
static volatile sig_atomic_t fsh_tty_changed = 0;

void fsh_rt_tty_restore(void) {
  if (!fsh_tty_changed) return;
  tcsetattr(0, TCSANOW, &fsh_tty_saved);
  fsh_tty_changed = 0;
}

static void fsh_tty_signal(int sig) {
  fsh_rt_tty_restore();
  signal(sig, SIG_DFL);
  raise(sig);
}

// Signals that end the program by default get a handler that restores the terminal first; one a
// program or the runtime handles already keeps its own.
static void fsh_tty_hook(void) {
  static int hooked = 0;
  if (hooked) return;
  hooked = 1;
  atexit(fsh_rt_tty_restore);
  const int signals[] = {SIGHUP, SIGINT, SIGQUIT, SIGTERM};
  for (size_t i = 0; i < sizeof signals / sizeof signals[0]; i++) {
    struct sigaction was;
    if (sigaction(signals[i], NULL, &was) == 0 && was.sa_handler == SIG_DFL) signal(signals[i], fsh_tty_signal);
  }
}

// Mode 0 is raw: bytes as typed, no echo, no line editing, and keys like ^C read rather than
// signalling; output still turns "\n" into "\r\n", so printed lines stay whole. Mode 1 only stops
// the echo. -1 when standard input isn't a terminal. Changes take effect at once, keeping what was typed ahead.
int64_t fsh_rt_tty_set(int64_t mode) {
  struct termios t;
  if (!isatty(0) || tcgetattr(0, &t) != 0) return -1;
  if (!fsh_tty_changed) {
    fsh_tty_saved = t;
    fsh_tty_changed = 1;
    fsh_tty_hook();
  }
  if (mode == 0) {
    t.c_iflag &= ~(tcflag_t)(BRKINT | ICRNL | INPCK | ISTRIP | IXON);
    t.c_lflag &= ~(tcflag_t)(ECHO | ICANON | IEXTEN | ISIG);
    t.c_cflag |= CS8;
    t.c_cc[VMIN] = 1;
    t.c_cc[VTIME] = 0;
  } else {
    t.c_lflag &= ~(tcflag_t)ECHO;
  }
  return tcsetattr(0, TCSANOW, &t) == 0 ? 0 : -1;
}
#endif

// Whether fd refers to a terminal: 1 when it does, 0 otherwise, under simulation, or when fd is
// out of signed 32-bit range.
int64_t fsh_rt_isatty(int64_t fd) {
  if (FSH_VIRTUAL) return 0;
  if (fd < 0 || fd > 2147483647) return 0;
  return isatty((int)fd) != 0 ? 1 : 0;
}

// Terminal dimensions for fd: writes columns and rows and returns 0 when fd is a terminal with
// positive dimensions; -1 otherwise or under simulation.
#if defined(_WIN32)
int64_t fsh_rt_tty_size(int64_t fd, int64_t *cols, int64_t *rows) {
  if (FSH_VIRTUAL) return -1;
  if (!cols || !rows) return -1;
  if (fd < 0 || fd > 2147483647) return -1;
  HANDLE h = (HANDLE)_get_osfhandle((int)fd);
  if (h == INVALID_HANDLE_VALUE) return -1;
  CONSOLE_SCREEN_BUFFER_INFO info;
  if (!GetConsoleScreenBufferInfo(h, &info)) return -1;
  int64_t c = (int64_t)(info.srWindow.Right - info.srWindow.Left + 1);
  int64_t r = (int64_t)(info.srWindow.Bottom - info.srWindow.Top + 1);
  if (c <= 0 || r <= 0) return -1;
  *cols = c;
  *rows = r;
  return 0;
}
#elif defined(__wasi__)
int64_t fsh_rt_tty_size(int64_t fd, int64_t *cols, int64_t *rows) {
  if (FSH_VIRTUAL) return -1;
  if (!cols || !rows) return -1;
  (void)fd;
  return -1;
}
#else
int64_t fsh_rt_tty_size(int64_t fd, int64_t *cols, int64_t *rows) {
  if (FSH_VIRTUAL) return -1;
  if (!cols || !rows) return -1;
  if (fd < 0 || fd > 2147483647) return -1;
  if (isatty((int)fd) == 0) return -1;
  struct winsize ws;
  if (ioctl((int)fd, TIOCGWINSZ, &ws) != 0) return -1;
  if (ws.ws_col == 0 || ws.ws_row == 0) return -1;
  *cols = (int64_t)ws.ws_col;
  *rows = (int64_t)ws.ws_row;
  return 0;
}
#endif
