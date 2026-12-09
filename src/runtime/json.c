// ponytail: a fixed nesting limit keeps hostile input from overflowing the stack; make it an
// option if real data nests deeper
#define FSH_JSON_DEPTH 512

fsh_json_in *fsh_rt_json_in(fsh_str *s) {
  fsh_json_in *r = fsh_rt_alloc(sizeof(fsh_json_in));
  // A small string's view ends with this call, so the reader keeps its own copy of the bytes.
  FSH_OPEN(s);
  if (s == &s_view.s) memcpy(r->small, s_view.own, sizeof r->small);
  r->p = s == &s_view.s ? (const unsigned char *)r->small : (const unsigned char *)s->bytes;
  r->n = s->length;
  r->at = 0;
  r->depth = 0;
  r->path_room = 64;
  r->path = fsh_rt_alloc(r->path_room);
  r->path[0] = '$';
  r->path_length = 1;
  r->error = NULL;
  r->error_at = -1;
  r->weak = 0;
  return r;
}

// The error's message, or NULL when there was none, with the reader freed.
fsh_str *fsh_rt_json_close(fsh_json_in *r) {
  fsh_str *message = r->error ? fsh_str_of(r->error, strlen(r->error)) : NULL;
  fsh_rt_free(r->error);
  fsh_rt_free(r->path);
  fsh_rt_free(r);
  return message;
}

static void fsh_json_path(fsh_json_in *r, const char *p, int64_t n) {
  if (r->path_length + n > r->path_room) {
    int64_t room = r->path_room * 2;
    while (room < r->path_length + n) room *= 2;
    char *path = fsh_rt_alloc(room);
    memcpy(path, r->path, r->path_length);
    fsh_rt_free(r->path);
    r->path = path;
    r->path_room = room;
  }
  memcpy(r->path + r->path_length, p, n);
  r->path_length += n;
}

// The path's length before a field's name or an element's index goes on it, to go back to.
int64_t fsh_rt_json_field_path(fsh_json_in *r, fsh_str *key) {
  FSH_OPEN(key);
  int64_t mark = r->path_length;
  fsh_json_path(r, ".", 1);
  fsh_json_path(r, key->bytes, key->length);
  return mark;
}

int64_t fsh_rt_json_index_path(fsh_json_in *r, int64_t i) {
  int64_t mark = r->path_length;
  char text[24];
  fsh_json_path(r, text, snprintf(text, sizeof text, "[%lld]", (long long)i));
  return mark;
}

void fsh_rt_json_back(fsh_json_in *r, int64_t mark) {
  r->path_length = mark;
}

// Where reading is, so a union may try another member from the same place.
void fsh_rt_json_save(fsh_json_in *r, int64_t *mark) {
  mark[0] = r->at;
  mark[1] = r->path_length;
  mark[2] = r->depth;
}

void fsh_rt_json_restore(fsh_json_in *r, int64_t *mark) {
  r->at = mark[0];
  r->path_length = mark[1];
  r->depth = mark[2];
}

// Drops the errors of a union's members once one of them was read.
void fsh_rt_json_forget(fsh_json_in *r) {
  fsh_rt_free(r->error);
  r->error = NULL;
  r->error_at = -1;
}

// Keeps an error made at the reading position, unless one from further on is kept. A weak
// error, a value of another kind than wanted, gives way to another at the same place.
static int32_t fsh_json_kept(fsh_json_in *r, char *message, int32_t weak) {
  if (!r->error || r->at > r->error_at || (r->at == r->error_at && r->weak && !weak)) {
    fsh_rt_free(r->error);
    r->error = message;
    r->error_at = r->at;
    r->weak = weak;
  } else fsh_rt_free(message);
  return 0;
}

static int32_t fsh_json_error(fsh_json_in *r, char *message) {
  return fsh_json_kept(r, message, 0);
}

// Text that isn't JSON, in JavaScript's words.
static int32_t fsh_json_syntax(fsh_json_in *r) {
  char *message = fsh_rt_alloc(96);
  if (r->at >= r->n) snprintf(message, 96, "Unexpected end of JSON input");
  else {
    unsigned char c = r->p[r->at];
    int64_t width = c < 0x80 ? 1 : c < 0xE0 ? 2 : c < 0xF0 ? 3 : 4;
    if (r->at + width > r->n) width = r->n - r->at;
    snprintf(message, 96, "Unexpected token %.*s in JSON at position %lld", (int)width, (const char *)r->p + r->at, (long long)r->at);
  }
  return fsh_json_error(r, message);
}

static int32_t fsh_json_expected(fsh_json_in *r, const char *what, int32_t weak) {
  int64_t size = strlen(what) + r->path_length + 16;
  char *message = fsh_rt_alloc(size);
  snprintf(message, size, "expected %s at %.*s", what, (int)r->path_length, r->path);
  return fsh_json_kept(r, message, weak);
}

// A value of the wrong shape, with where it sits.
int32_t fsh_rt_json_expected(fsh_json_in *r, const char *what) {
  return fsh_json_expected(r, what, 0);
}

// A value of another kind, or another literal, than the one wanted.
int32_t fsh_rt_json_unlike(fsh_json_in *r, const char *what) {
  return fsh_json_expected(r, what, 1);
}

int32_t fsh_rt_json_missing(fsh_json_in *r, const char *name) {
  int64_t size = strlen(name) + r->path_length + 24;
  char *message = fsh_rt_alloc(size);
  snprintf(message, size, "missing field '%s' at %.*s", name, (int)r->path_length, r->path);
  return fsh_json_error(r, message);
}

static void fsh_json_space(fsh_json_in *r) {
  while (r->at < r->n && (r->p[r->at] == ' ' || r->p[r->at] == '\t' || r->p[r->at] == '\n' || r->p[r->at] == '\r')) r->at++;
}

// The next byte after white space, or -1 at the end.
int32_t fsh_rt_json_peek(fsh_json_in *r) {
  fsh_json_space(r);
  return r->at < r->n ? r->p[r->at] : -1;
}

static int fsh_json_word(fsh_json_in *r, const char *word, int64_t n) {
  if (r->n - r->at < n || memcmp(r->p + r->at, word, n) != 0) return 0;
  r->at += n;
  return 1;
}

// A value of another kind than the one wanted is a wrong shape; anything else isn't JSON.
static int32_t fsh_json_wrong(fsh_json_in *r, const char *what) {
  int32_t c = fsh_rt_json_peek(r);
  int starts = c == '{' || c == '[' || c == '"' || c == '-' || (c >= '0' && c <= '9') || c == 't' || c == 'f' || c == 'n';
  return starts ? fsh_rt_json_unlike(r, what) : fsh_json_syntax(r);
}

// After every member of a union failed: when none got past the value's start, one error
// naming the union says more than the last member's.
void fsh_rt_json_settle(fsh_json_in *r, int64_t *mark, const char *what) {
  fsh_rt_json_restore(r, mark);
  fsh_rt_json_peek(r);
  if (!r->error || !r->weak || r->error_at != r->at) return;
  fsh_rt_free(r->error);
  r->error = NULL;
  fsh_json_expected(r, what, 1);
}

int32_t fsh_rt_json_null(fsh_json_in *r) {
  if (fsh_rt_json_peek(r) == 'n' && fsh_json_word(r, "null", 4)) return 1;
  return fsh_json_wrong(r, "null");
}

int32_t fsh_rt_json_bool(fsh_json_in *r, int32_t *out) {
  int32_t c = fsh_rt_json_peek(r);
  if (c == 't' && fsh_json_word(r, "true", 4)) return *out = 1;
  if (c == 'f' && fsh_json_word(r, "false", 5)) {
    *out = 0;
    return 1;
  }
  return fsh_json_wrong(r, "boolean");
}

static int fsh_json_digit(fsh_json_in *r, int64_t i) {
  return i < r->n && r->p[i] >= '0' && r->p[i] <= '9';
}

// The length of the number at the reading position, and whether it is written whole; 0 with
// bad set to where it stops being one.
static int64_t fsh_json_number(fsh_json_in *r, int *whole, int64_t *bad) {
  int64_t i = r->at;
  *whole = 1;
  if (i < r->n && r->p[i] == '-') i++;
  if (!fsh_json_digit(r, i)) return *bad = i, 0;
  if (r->p[i] == '0') i++;
  else
    while (fsh_json_digit(r, i)) i++;
  if (i < r->n && r->p[i] == '.') {
    i++;
    *whole = 0;
    if (!fsh_json_digit(r, i)) return *bad = i, 0;
    while (fsh_json_digit(r, i)) i++;
  }
  if (i < r->n && (r->p[i] == 'e' || r->p[i] == 'E')) {
    i++;
    *whole = 0;
    if (i < r->n && (r->p[i] == '+' || r->p[i] == '-')) i++;
    if (!fsh_json_digit(r, i)) return *bad = i, 0;
    while (fsh_json_digit(r, i)) i++;
  }
  return i - r->at;
}

// An integer of the given width: written whole, or as a whole number a double holds exactly,
// as JavaScript would read it.
int32_t fsh_rt_json_int(fsh_json_in *r, __int128 *out, int32_t bits, int32_t is_signed, const char *what) {
  int32_t c = fsh_rt_json_peek(r);
  if (c != '-' && !(c >= '0' && c <= '9')) return fsh_json_wrong(r, what);
  int whole;
  int64_t bad, length = fsh_json_number(r, &whole, &bad);
  if (length == 0) {
    r->at = bad;
    return fsh_json_syntax(r);
  }
  const unsigned char *p = r->p + r->at;
  int negative = p[0] == '-', over = 0;
  unsigned __int128 magnitude = 0, all = ~(unsigned __int128)0;
  if (whole) {
    for (int64_t i = negative; i < length; i++) {
      unsigned d = p[i] - '0';
      if (magnitude > (all - d) / 10) over = 1;
      else magnitude = magnitude * 10 + d;
    }
  } else {
    double x = fsh_js_strtod(p, length);
    if (x != floor(x) || fabs(x) > 9007199254740992.0) over = 1;
    else magnitude = (unsigned __int128)fabs(x);
  }
  unsigned __int128 one = 1, top = bits == 128 ? all : (one << bits) - 1;
  unsigned __int128 limit = is_signed ? (negative ? one << (bits - 1) : (one << (bits - 1)) - 1) : negative ? 0 : top;
  if (over || magnitude > limit) {
    int64_t size = strlen(what) + r->path_length + length + 32;
    char *message = fsh_rt_alloc(size);
    snprintf(message, size, "%.*s doesn't fit %s at %.*s", (int)length, (const char *)p, what, (int)r->path_length, r->path);
    return fsh_json_error(r, message);
  }
  *out = negative ? (__int128)(0 - magnitude) : (__int128)magnitude;
  r->at += length;
  return 1;
}

int32_t fsh_rt_json_float(fsh_json_in *r, double *out, const char *what) {
  int32_t c = fsh_rt_json_peek(r);
  if (c != '-' && !(c >= '0' && c <= '9')) return fsh_json_wrong(r, what);
  int whole;
  int64_t bad, length = fsh_json_number(r, &whole, &bad);
  if (length == 0) {
    r->at = bad;
    return fsh_json_syntax(r);
  }
  *out = fsh_js_strtod(r->p + r->at, length);
  r->at += length;
  return 1;
}

static int fsh_json_hex(fsh_json_in *r, int64_t i, uint32_t *out) {
  if (r->n - i < 4) return 0;
  uint32_t v = 0;
  for (int64_t k = i; k < i + 4; k++) {
    unsigned char c = r->p[k];
    int d = c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : c >= 'A' && c <= 'F' ? c - 'A' + 10 : -1;
    if (d < 0) return 0;
    v = v * 16 + d;
  }
  *out = v;
  return 1;
}

// A string with its escapes decoded. An escaped pair of surrogates is one character, and a
// lone one stays a lone surrogate, as a JavaScript string may hold one.
int32_t fsh_rt_json_text(fsh_json_in *r, fsh_str **out, const char *what) {
  if (fsh_rt_json_peek(r) != '"') return fsh_json_wrong(r, what);
  // Decoding never lengthens a string, so its raw extent bounds the buffer: sizing it by the rest
  // of the input made a document of many short strings allocate quadratically.
  int64_t end = r->at + 1;
  while (end < r->n && r->p[end] != '"') end += r->p[end] == '\\' ? 2 : 1;
  char *bytes = fsh_rt_alloc((end < r->n ? end : r->n) - r->at + 1);
  int64_t length = 0, i = r->at + 1;
  for (;;) {
    if (i >= r->n) {
      r->at = i;
      fsh_rt_free(bytes);
      return fsh_json_syntax(r);
    }
    unsigned char c = r->p[i];
    if (c == '"') break;
    if (c < 0x20) {
      r->at = i;
      fsh_rt_free(bytes);
      return fsh_json_syntax(r);
    }
    if (c != '\\') {
      bytes[length++] = c;
      i++;
      continue;
    }
    unsigned char e = i + 1 < r->n ? r->p[i + 1] : 0;
    const char *simple = strchr("\"\\/bfnrt", e);
    if (e && simple) {
      bytes[length++] = "\"\\/\b\f\n\r\t"[simple - "\"\\/bfnrt"];
      i += 2;
      continue;
    }
    uint32_t code, low;
    if (e != 'u' || !fsh_json_hex(r, i + 2, &code)) {
      r->at = i + 1;
      fsh_rt_free(bytes);
      return fsh_json_syntax(r);
    }
    i += 6;
    if (code >= 0xD800 && code <= 0xDBFF && i + 1 < r->n && r->p[i] == '\\' && r->p[i + 1] == 'u' && fsh_json_hex(r, i + 2, &low) && low >= 0xDC00 && low <= 0xDFFF) {
      code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00);
      i += 6;
      bytes[length++] = 0xF0 | code >> 18;
      bytes[length++] = 0x80 | (code >> 12 & 0x3F);
      bytes[length++] = 0x80 | (code >> 6 & 0x3F);
      bytes[length++] = 0x80 | (code & 0x3F);
    } else length += fsh_put(bytes + length, code);
  }
  *out = fsh_str_of(bytes, length);
  fsh_rt_free(bytes);
  r->at = i + 1;
  return 1;
}

// Whether a string read is the given text, as a key or an enum member's name.
int32_t fsh_rt_json_same(fsh_str *s, const char *text, int64_t n) {
  FSH_OPEN(s);
  return s->length == n && memcmp(s->bytes, text, n) == 0;
}

// Opens an array or an object, the bracket given.
int32_t fsh_rt_json_open(fsh_json_in *r, int32_t open, const char *what) {
  if (fsh_rt_json_peek(r) != open) return fsh_json_wrong(r, what);
  if (r->depth >= FSH_JSON_DEPTH) {
    char *message = fsh_rt_alloc(64);
    snprintf(message, 64, "JSON nested more than %d deep at position %lld", FSH_JSON_DEPTH, (long long)r->at);
    return fsh_json_error(r, message);
  }
  r->depth++;
  r->at++;
  return 1;
}

// Whether another element or field follows, past its comma when it isn't the first: 1 when
// one does, 0 when the closing bracket, now passed, ends it, and -1 on text that isn't JSON.
int32_t fsh_rt_json_more(fsh_json_in *r, int32_t close, int32_t first) {
  int32_t c = fsh_rt_json_peek(r);
  if (c == close && first) {
    r->at++;
    r->depth--;
    return 0;
  }
  if (!first) {
    if (c == close) {
      r->at++;
      r->depth--;
      return 0;
    }
    if (c != ',') return fsh_json_syntax(r) - 1;
    r->at++;
    if (fsh_rt_json_peek(r) == close) return fsh_json_syntax(r) - 1;
  }
  return 1;
}

// An object's key, with the colon after it.
int32_t fsh_rt_json_key(fsh_json_in *r, fsh_str **out) {
  if (fsh_rt_json_peek(r) != '"') return fsh_json_syntax(r);
  if (!fsh_rt_json_text(r, out, "a key")) return 0;
  if (fsh_rt_json_peek(r) != ':') {
    fsh_rt_str_release(*out);
    // The error helpers always give 0, which the analyzer can't see through; a caller that took
    // this for success would otherwise release the key twice.
    *out = NULL;
    return fsh_json_syntax(r);
  }
  r->at++;
  return 1;
}

// Passes over a value of any kind, as a key nothing reads is.
int32_t fsh_rt_json_skip(fsh_json_in *r) {
  int32_t c = fsh_rt_json_peek(r);
  if (c == '"') {
    // Set though a failed read leaves it unread, as the analyzer can't see failing always gives 0.
    fsh_str *s = NULL;
    if (!fsh_rt_json_text(r, &s, "a string")) return 0;
    fsh_rt_str_release(s);
    return 1;
  }
  if (c == '{' || c == '[') {
    int32_t close = c == '{' ? '}' : ']';
    if (!fsh_rt_json_open(r, c, "a value")) return 0;
    for (int32_t first = 1;; first = 0) {
      int32_t more = fsh_rt_json_more(r, close, first);
      if (more <= 0) return more + 1;
      if (c == '{') {
        fsh_str *key = NULL;
        if (!fsh_rt_json_key(r, &key)) return 0;
        fsh_rt_str_release(key);
      }
      if (!fsh_rt_json_skip(r)) return 0;
    }
  }
  if ((c == 't' && fsh_json_word(r, "true", 4)) || (c == 'f' && fsh_json_word(r, "false", 5)) || (c == 'n' && fsh_json_word(r, "null", 4))) return 1;
  if (c == '-' || (c >= '0' && c <= '9')) {
    int whole;
    // Every way to a length of 0 sets bad, past the analyzer's reach.
    int64_t bad = r->at, length = fsh_json_number(r, &whole, &bad);
    if (length == 0) {
      r->at = bad;
      return fsh_json_syntax(r);
    }
    r->at += length;
    return 1;
  }
  return fsh_json_syntax(r);
}

// Nothing but white space left after the value.
int32_t fsh_rt_json_end(fsh_json_in *r) {
  if (fsh_rt_json_peek(r) < 0) return 1;
  char *message = fsh_rt_alloc(96);
  snprintf(message, 96, "Unexpected non-whitespace character after JSON at position %lld", (long long)r->at);
  return fsh_json_error(r, message);
}

// The os module, over libc. Each string is written to a buffer of the calling thread's,
// which the Fish side copies at once.
static __thread char fsh_os_text[4096];

const char *fsh_rt_os_hostname(void) {
  if (gethostname(fsh_os_text, sizeof fsh_os_text) != 0) fsh_os_text[0] = 0;
  fsh_os_text[sizeof fsh_os_text - 1] = 0;
  return fsh_os_text;
}

const char *fsh_rt_getenv(const char *name);

// TMPDIR, TMP or TEMP, else /tmp, without a trailing slash.
const char *fsh_rt_os_tmpdir(void) {
  const char *names[] = {"TMPDIR", "TMP", "TEMP"};
  const char *dir = NULL;
  for (int i = 0; i < 3 && (!dir || !*dir); i++) dir = fsh_rt_getenv(names[i]);
  if (!dir || !*dir) dir = "/tmp";
  snprintf(fsh_os_text, sizeof fsh_os_text, "%s", dir);
  size_t n = strlen(fsh_os_text);
  if (n > 1 && fsh_os_text[n - 1] == '/') fsh_os_text[n - 1] = 0;
  return fsh_os_text;
}

// HOME, else the user's entry in the password database.
const char *fsh_rt_os_homedir(void) {
  const char *home = fsh_rt_getenv("HOME");
  if (home && *home) {
    snprintf(fsh_os_text, sizeof fsh_os_text, "%s", home);
    return fsh_os_text;
  }
  struct passwd entry, *found = NULL;
  char buffer[4096];
  fsh_os_text[0] = 0;
  if (getpwuid_r(getuid(), &entry, buffer, sizeof buffer, &found) == 0 && found) snprintf(fsh_os_text, sizeof fsh_os_text, "%s", found->pw_dir);
  return fsh_os_text;
}

const char *fsh_rt_os_platform(void) {
#ifdef __APPLE__
  return "darwin";
#else
  return "linux";
#endif
}

const char *fsh_rt_os_arch(void) {
#if defined(__aarch64__) || defined(__arm64__)
  return "arm64";
#else
  return "x64";
#endif
}

// The CPUs this process may run on, at least one.
int64_t fsh_rt_os_parallelism(void) {
#ifdef __linux__
  cpu_set_t set;
  if (sched_getaffinity(0, sizeof set, &set) == 0) {
    int n = CPU_COUNT(&set);
    if (n > 0) return n;
  }
#endif
  long n = sysconf(_SC_NPROCESSORS_ONLN);
  return n > 0 ? n : 1;
}

#if defined(__APPLE__) || defined(__linux__)
#include <sys/utsname.h>
#endif
#ifdef __APPLE__
#include <sys/sysctl.h>
#include <mach/mach.h>
#endif
#ifdef __linux__
#include <sys/sysinfo.h>
#endif

// os.type() and os.release(): uname's sysname, as "Darwin", for 0, and its release for 1.
const char *fsh_rt_os_uname(int64_t field) {
  fsh_os_text[0] = 0;
#if defined(__APPLE__) || defined(__linux__)
  struct utsname u;
  if (uname(&u) == 0) snprintf(fsh_os_text, sizeof fsh_os_text, "%s", field == 0 ? u.sysname : u.release);
#else
  (void)field;
#endif
  return fsh_os_text;
}

// os.totalmem() for 0, os.freemem() for 1, in bytes, as libuv reads them: free is Linux's
// MemAvailable and macOS's free pages. 0 where the system gives none.
int64_t fsh_rt_os_memory(int64_t free) {
#if defined(__APPLE__) || defined(__linux__)
  long page = sysconf(_SC_PAGESIZE);
  if (!free) {
    long pages = sysconf(_SC_PHYS_PAGES);
    return pages > 0 && page > 0 ? (int64_t)pages * page : 0;
  }
#endif
#ifdef __APPLE__
  vm_statistics64_data_t vm;
  mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
  if (host_statistics64(mach_host_self(), HOST_VM_INFO64, (host_info64_t)&vm, &count) != KERN_SUCCESS) return 0;
  return (int64_t)vm.free_count * page;
#elif defined(__linux__)
  FILE *f = fopen("/proc/meminfo", "r");
  if (f) {
    char line[256];
    long long kb = -1;
    while (fgets(line, sizeof line, f)) if (sscanf(line, "MemAvailable: %lld kB", &kb) == 1) break;
    fclose(f);
    if (kb >= 0) return (int64_t)kb * 1024;
  }
  long pages = sysconf(_SC_AVPHYS_PAGES);
  return pages > 0 && page > 0 ? (int64_t)pages * page : 0;
#else
  (void)free;
  return 0;
#endif
}

// os.uptime(): seconds since the system booted, 0 where it can't be read.
double fsh_rt_os_uptime(void) {
#ifdef __APPLE__
  struct timeval boot;
  size_t size = sizeof boot;
  int mib[2] = {CTL_KERN, KERN_BOOTTIME};
  struct timespec now;
  if (sysctl(mib, 2, &boot, &size, NULL, 0) != 0 || clock_gettime(CLOCK_REALTIME, &now) != 0) return 0;
  return (double)(now.tv_sec - boot.tv_sec) + (now.tv_nsec / 1000 - boot.tv_usec) / 1e6;
#elif defined(__linux__)
  struct timespec up;
  if (clock_gettime(CLOCK_BOOTTIME, &up) != 0) return 0;
  return (double)up.tv_sec + up.tv_nsec / 1e9;
#else
  return 0;
#endif
}

// os.userInfo()'s strings for the effective user: 0 its name, 1 its home directory, 2 its shell,
// empty where the password database has no entry. ids gets its uid and gid, -1 where there are none.
const char *fsh_rt_os_user(int64_t field, int64_t *ids) {
  fsh_os_text[0] = 0;
  ids[0] = -1;
  ids[1] = -1;
#if defined(__APPLE__) || defined(__linux__)
  ids[0] = geteuid();
  ids[1] = getegid();
  struct passwd entry, *found = NULL;
  char buffer[4096];
  if (getpwuid_r(geteuid(), &entry, buffer, sizeof buffer, &found) == 0 && found) snprintf(fsh_os_text, sizeof fsh_os_text, "%s", field == 0 ? found->pw_name : field == 1 ? found->pw_dir : found->pw_shell);
#else
  (void)field;
#endif
  return fsh_os_text;
}

// os.cpus(): each logical CPU's times in milliseconds, five to a CPU in times (user, nice, sys,
// idle, irq), for at most max CPUs; gives how many it wrote, 0 where it can't read them.
int64_t fsh_rt_os_cpu_times(int64_t *times, int64_t max) {
#ifdef __APPLE__
  natural_t n = 0;
  processor_info_array_t info;
  mach_msg_type_number_t count;
  if (host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &n, &info, &count) != KERN_SUCCESS) return 0;
  int64_t tick = 1000 / sysconf(_SC_CLK_TCK);
  int64_t written = 0;
  for (natural_t i = 0; i < n && (int64_t)i < max; i++, written++) {
    unsigned int *t = (unsigned int *)&info[i * CPU_STATE_MAX];
    times[i * 5 + 0] = (int64_t)t[CPU_STATE_USER] * tick;
    times[i * 5 + 1] = (int64_t)t[CPU_STATE_NICE] * tick;
    times[i * 5 + 2] = (int64_t)t[CPU_STATE_SYSTEM] * tick;
    times[i * 5 + 3] = (int64_t)t[CPU_STATE_IDLE] * tick;
    times[i * 5 + 4] = 0;
  }
  vm_deallocate(mach_task_self(), (vm_address_t)info, count * sizeof(integer_t));
  return written;
#elif defined(__linux__)
  FILE *f = fopen("/proc/stat", "r");
  if (!f) return 0;
  int64_t tick = 1000 / sysconf(_SC_CLK_TCK);
  char line[512];
  int64_t written = 0;
  while (written < max && fgets(line, sizeof line, f)) {
    unsigned long long user, nice, sys, idle, iowait, irq;
    int cpu;
    // Each CPU's line, as "cpu3 ...", after the "cpu " line totalling them.
    if (line[3] < '0' || line[3] > '9' || sscanf(line, "cpu%d %llu %llu %llu %llu %llu %llu", &cpu, &user, &nice, &sys, &idle, &iowait, &irq) != 7) continue;
    times[written * 5 + 0] = (int64_t)user * tick;
    times[written * 5 + 1] = (int64_t)nice * tick;
    times[written * 5 + 2] = (int64_t)sys * tick;
    times[written * 5 + 3] = (int64_t)idle * tick;
    times[written * 5 + 4] = (int64_t)irq * tick;
    written++;
  }
  fclose(f);
  return written;
#else
  (void)times;
  (void)max;
  return 0;
#endif
}

// os.cpus()'s model and speed in MHz, the same for every CPU: macOS's brand string and
// hw.cpufrequency, which Apple silicon doesn't give (0); Linux's first "model name" and "cpu MHz"
// in /proc/cpuinfo, which ARM's doesn't have ("unknown", 0).
const char *fsh_rt_os_cpu_model(int64_t *speed) {
  snprintf(fsh_os_text, sizeof fsh_os_text, "unknown");
  *speed = 0;
#ifdef __APPLE__
  size_t size = sizeof fsh_os_text;
  if (sysctlbyname("machdep.cpu.brand_string", fsh_os_text, &size, NULL, 0) != 0) snprintf(fsh_os_text, sizeof fsh_os_text, "unknown");
  uint64_t hz = 0;
  size = sizeof hz;
  if (sysctlbyname("hw.cpufrequency", &hz, &size, NULL, 0) == 0) *speed = (int64_t)(hz / 1000000);
#elif defined(__linux__)
  FILE *f = fopen("/proc/cpuinfo", "r");
  if (!f) return fsh_os_text;
  char line[512];
  int named = 0, timed = 0;
  while ((!named || !timed) && fgets(line, sizeof line, f)) {
    double mhz;
    char *colon = strchr(line, ':');
    if (!colon) continue;
    if (!named && strncmp(line, "model name", 10) == 0) {
      snprintf(fsh_os_text, sizeof fsh_os_text, "%s", colon + 2);
      fsh_os_text[strcspn(fsh_os_text, "\n")] = 0;
      named = 1;
    } else if (!timed && strncmp(line, "cpu MHz", 7) == 0 && sscanf(colon + 1, "%lf", &mhz) == 1) {
      *speed = (int64_t)mhz;
      timed = 1;
    }
  }
  fclose(f);
#endif
  return fsh_os_text;
}

