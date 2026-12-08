// A stack overflow is reported as Rust reports one and ends the program as a panic does, with
// 101, where it would otherwise die of a bare SIGSEGV. Each thread that runs a program's code
// keeps an alternate stack for the handler, since the fault leaves none on its own, and the low
// end of its stack; a fault below that end is the overflow, and any other gets the action that
// was there before, and repeats as it would have.
#if defined(_WIN32) || defined(__wasi__)
static void fsh_stack_guard(const char *name) {}
#else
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

static void fsh_stack_guard(const char *name) {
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
#ifdef __APPLE__
  pthread_t self = pthread_self();
  fsh_stack_low = (uintptr_t)pthread_get_stackaddr_np(self) - pthread_get_stacksize_np(self);
#else
  pthread_attr_t attr;
  void *low;
  size_t size;
  if (pthread_getattr_np(pthread_self(), &attr) != 0) return;
  if (pthread_attr_getstack(&attr, &low, &size) == 0) fsh_stack_low = (uintptr_t)low;
  pthread_attr_destroy(&attr);
#endif
  fsh_stack_name = name;
}
#endif

// The program's arguments, kept from main for process.argv, which holds the runtime's
// path, the script's, then the arguments; a Fish program is both, so its path comes twice.
static int32_t fsh_argc = 0;
static char **fsh_argv = NULL;
static char fsh_exe[PATH_MAX];

void fsh_rt_args(int32_t argc, char **argv) {
  fsh_stack_guard("main");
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

// The working directory, in the calling thread's buffer, as path.resolve starts from it. One the
// system can't give, deleted or too long, is a panic.
const char *fsh_rt_cwd(void) {
  if (getcwd(fsh_os_text, sizeof fsh_os_text)) return fsh_os_text;
  char message[256];
  snprintf(message, sizeof message, "the working directory can't be read: %s\n", strerror(errno));
  fsh_rt_panic(message);
  return NULL;
}

// For process.chdir: 0, or -errno for the IoError.
int64_t fsh_rt_chdir(const char *path) {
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
      fsh_env_value = realloc(fsh_env_value, size);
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
  fsh_env_entries = malloc((n + 1) * sizeof(char *));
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

// FIPS 180-4's SHA-1 (which 1, 20 bytes out) or SHA-256 (which 256, 32 bytes), taken in pieces:
// the state words, the bytes past the last whole block, and the length so far. Kept here rather
// than in OpenSSL so that hashing links nothing and can't fail.
typedef struct { uint32_t h[8]; uint8_t tail[64]; int64_t length; int64_t which; } fsh_sha_state;
_Static_assert(sizeof(fsh_sha_state) == 112, "std's Hash holds a SHA state in 112 bytes");

static void fsh_sha_start(fsh_sha_state *s, int64_t which) {
  static const uint32_t h256[8] = {0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19};
  static const uint32_t h1[5] = {0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0};
  memset(s, 0, sizeof *s);
  if (which == 1) memcpy(s->h, h1, sizeof h1);
  else memcpy(s->h, h256, sizeof h256);
  s->which = which;
}

static void fsh_sha_feed(fsh_sha_state *s, const uint8_t *data, int64_t length) {
  void (*block)(uint32_t *, const uint8_t *) = s->which == 1 ? fsh_sha1_block : fsh_sha256_block;
  int64_t have = s->length % 64;
  s->length += length;
  if (have > 0) {
    int64_t take = 64 - have < length ? 64 - have : length;
    memcpy(s->tail + have, data, (size_t)take);
    data += take;
    length -= take;
    if (have + take < 64) return;
    block(s->h, s->tail);
  }
  for (; length >= 64; data += 64, length -= 64) block(s->h, data);
  memcpy(s->tail, data, (size_t)length);
}

static void fsh_sha_end(const fsh_sha_state *s, uint8_t *out) {
  uint32_t h[8];
  memcpy(h, s->h, sizeof h);
  void (*block)(uint32_t *, const uint8_t *) = s->which == 1 ? fsh_sha1_block : fsh_sha256_block;
  uint8_t tail[128] = {0};
  int64_t rest = s->length % 64;
  memcpy(tail, s->tail, (size_t)rest);
  tail[rest] = 0x80;
  int64_t end = rest < 56 ? 64 : 128;
  uint64_t bits = (uint64_t)s->length * 8;
  for (int i = 0; i < 8; i++) tail[end - 1 - i] = (uint8_t)(bits >> (8 * i));
  for (int64_t i = 0; i < end; i += 64) block(h, tail + i);
  int words = s->which == 1 ? 5 : 8;
  for (int i = 0; i < words; i++) {
    out[4 * i] = (uint8_t)(h[i] >> 24);
    out[4 * i + 1] = (uint8_t)(h[i] >> 16);
    out[4 * i + 2] = (uint8_t)(h[i] >> 8);
    out[4 * i + 3] = (uint8_t)h[i];
  }
}

void fsh_rt_sha(int64_t which, const uint8_t *data, int64_t length, uint8_t *out) {
  fsh_sha_state s;
  fsh_sha_start(&s, which);
  fsh_sha_feed(&s, data, length);
  fsh_sha_end(&s, out);
}

// The same, over a state std keeps as 112 bytes of its own, copied in and out since nothing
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

// Standard input, read on the blocking pool: a pipe, a terminal and a redirected file all read
// alike, and stdin's flags stay as they are, since a terminal shares them with the shell and
// O_NONBLOCK on it would break the shell after the program exits. Every reader takes from one
// buffer, so lines and whole-input reads interleave without losing bytes. The unread bytes are
// those from start to len.
static pthread_mutex_t fsh_stdin_lock = PTHREAD_MUTEX_INITIALIZER;
static uint8_t *fsh_stdin_buf = NULL;
static size_t fsh_stdin_start = 0, fsh_stdin_len = 0, fsh_stdin_cap = 0;
static int fsh_stdin_eof = 0;

// Reads one more chunk onto the buffer; 0 once input has ended. An error reading ends it too.
static int fsh_stdin_fill(void) {
  if (fsh_stdin_eof) return 0;
  if (fsh_stdin_start > 0) {
    memmove(fsh_stdin_buf, fsh_stdin_buf + fsh_stdin_start, fsh_stdin_len - fsh_stdin_start);
    fsh_stdin_len -= fsh_stdin_start;
    fsh_stdin_start = 0;
  }
  if (fsh_stdin_cap - fsh_stdin_len < 65536) {
    fsh_stdin_cap = fsh_stdin_cap * 2 + 65536;
    fsh_stdin_buf = realloc(fsh_stdin_buf, fsh_stdin_cap);
    if (!fsh_stdin_buf) fsh_rt_panic("out of memory reading standard input\n");
  }
  for (;;) {
    // Reading under the stdin lock is meant: the lock is what orders the readers of the one stdin.
    ssize_t got;
    FSH_ANALYZER_MEANT got = read(0, fsh_stdin_buf + fsh_stdin_len, fsh_stdin_cap - fsh_stdin_len);
    if (got < 0 && errno == EINTR) continue;
    // A stdin some other process left non-blocking: wait for it rather than spin.
    if (got < 0 && errno == EAGAIN) {
      struct pollfd p = { .fd = 0, .events = POLLIN };
      poll(&p, 1, -1);
      continue;
    }
    if (got <= 0) {
      fsh_stdin_eof = 1;
      return 0;
    }
    fsh_stdin_len += (size_t)got;
    return 1;
  }
}

// The next line's length with its newline, with whole 1 everything left, and with whole 2 what
// has arrived, waiting for a read when nothing has; -1 when nothing is left. Its bytes are copied
// to at and taken only when they fit in cap, so a caller whose buffer is too small asks again
// with one of the length given.
int64_t fsh_rt_stdin_take(uint8_t *at, int64_t cap, int64_t whole) {
  pthread_mutex_lock(&fsh_stdin_lock);
  size_t n = 0, seen = 0;
  for (;;) {
    if (whole == 2 && fsh_stdin_len > fsh_stdin_start) {
      n = fsh_stdin_len - fsh_stdin_start;
      break;
    }
    if (whole == 0) {
      uint8_t *from = fsh_stdin_buf + fsh_stdin_start;
      size_t left = fsh_stdin_len - fsh_stdin_start - seen;
      uint8_t *nl = left > 0 ? memchr(from + seen, '\n', left) : NULL;
      if (nl) {
        n = (size_t)(nl - from) + 1;
        break;
      }
      seen = fsh_stdin_len - fsh_stdin_start;
    }
    if (!fsh_stdin_fill()) {
      n = fsh_stdin_len - fsh_stdin_start;
      break;
    }
  }
  int64_t result = n == 0 ? -1 : (int64_t)n;
  if (n > 0 && (int64_t)n <= cap) {
    memcpy(at, fsh_stdin_buf + fsh_stdin_start, n);
    fsh_stdin_start += n;
  }
  pthread_mutex_unlock(&fsh_stdin_lock);
  return result;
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

__attribute__((constructor)) static void fsh_start_clock(void) {
  clock_gettime(CLOCK_MONOTONIC, &fsh_started);
}

double fsh_rt_performance_now(void) {
  fsh_sim_init();
  if (FSH_VIRTUAL) return (double)fsh_sim_now_ns / 1e6;
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return (double)(t.tv_sec - fsh_started.tv_sec) * 1e3 + (double)(t.tv_nsec - fsh_started.tv_nsec) / 1e6;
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

// process.memoryUsage(): out[0] the resident set size, out[1] the bytes malloc holds from the
// system and out[2] those in use, as Node's rss, heapTotal and heapUsed. Fish has no separate
// heap, so malloc's is the one reported; where it can't be read, both are 0.
void fsh_rt_memory_usage(int64_t *out) {
  out[0] = out[1] = out[2] = 0;
#ifdef __APPLE__
  struct mach_task_basic_info info;
  mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
  if (task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info, &count) == KERN_SUCCESS) out[0] = (int64_t)info.resident_size;
  malloc_statistics_t stats;
  malloc_zone_statistics(NULL, &stats);
  out[1] = (int64_t)stats.size_allocated;
  out[2] = (int64_t)stats.size_in_use;
#elif defined(__linux__)
  FILE *f = fopen("/proc/self/statm", "r");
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

// process.exit: output flushed and the process ended at once, so what is still
// alive isn't reported as leaked.
_Noreturn void fsh_rt_exit(int64_t code) {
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

