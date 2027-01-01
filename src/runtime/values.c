// JavaScript's whitespace and line terminators, which trim removes.
static int fsh_space(uint32_t c) {
  return (c >= 0x09 && c <= 0x0D) || c == 0x20 || c == 0xA0 || c == 0x1680 || (c >= 0x2000 && c <= 0x200A) ||
         c == 0x2028 || c == 0x2029 || c == 0x202F || c == 0x205F || c == 0x3000 || c == 0xFEFF;
}

// Trims whitespace from the start (1), the end (2) or both (3), sharing what is left.
fsh_str *fsh_rt_str_trim(fsh_str *s, int32_t sides) {
  FSH_OPEN(s);
  const unsigned char *p = (const unsigned char *)s->bytes;
  int64_t a = 0, b = s->length;
  int half = 0;
  while (sides & 1 && a < b) {
    int64_t next = a;
    if (!fsh_space(fsh_next(p, &next, &half)) || half) break;
    a = next;
  }
  while (sides & 2 && b > a) {
    int64_t start = b - 1;
    while (start > a && (p[start] & 0xC0) == 0x80) start--;
    int64_t at = start;
    half = 0;
    if (!fsh_space(fsh_next(p, &at, &half)) || half) break;
    b = start;
  }
  return fsh_share(s, a, b);
}

// Joins parts, then releases them: what building a string from slices ends with.
static fsh_str *fsh_join_parts(fsh_str **parts, int64_t n) {
  fsh_str *joined = fsh_rt_str_join(parts, n);
  for (int64_t i = 0; i < n; i++) fsh_rt_str_release(parts[i]);
  return joined;
}

// Parts of a string being built, joined and released once all are in.
typedef struct {
  fsh_str **items;
  int64_t count, room;
} fsh_parts;

static void fsh_parts_add(fsh_parts *p, fsh_str *part) {
  if (p->count == p->room) {
    int64_t room = p->room ? p->room * 2 : 8;
    fsh_str **items = fsh_rt_alloc(room * sizeof(fsh_str *));
    if (p->count) memcpy(items, p->items, p->count * sizeof(fsh_str *));
    fsh_rt_free(p->items);
    p->items = items;
    p->room = room;
  }
  p->items[p->count++] = part;
}

static fsh_str *fsh_parts_join(fsh_parts *p) {
  fsh_str *joined = fsh_join_parts(p->items, p->count);
  fsh_rt_free(p->items);
  return joined;
}

// A string replacement for the match of s from unit at to end, n units long: in it $$ is $,
// $& the match, $ and a backtick (0x60) what comes before it, and $' what comes after, as
// JavaScript's replace and replaceAll with a string pattern read it.
static void fsh_replacement(fsh_parts *p, fsh_str *s, fsh_str *replacement, int64_t at, int64_t end, int64_t n) {
  FSH_OPEN(replacement);
  const char *r = replacement->bytes;
  int64_t from = 0;
  for (int64_t i = 0; i + 1 < replacement->length; i++) {
    if (r[i] != '$' || (r[i + 1] != '$' && r[i + 1] != '&' && r[i + 1] != 0x60 && r[i + 1] != '\'')) continue;
    fsh_parts_add(p, fsh_share(replacement, from, r[i + 1] == '$' ? i + 1 : i));
    if (r[i + 1] == '&') fsh_parts_add(p, fsh_sub(s, at, end));
    else if (r[i + 1] == 0x60) fsh_parts_add(p, fsh_sub(s, 0, at));
    else if (r[i + 1] == '\'') fsh_parts_add(p, fsh_sub(s, end, n));
    from = i + 2;
    i++;
  }
  fsh_parts_add(p, fsh_share(replacement, from, replacement->length));
}

// JavaScript's replace with a string pattern: the first match is replaced.
fsh_str *fsh_rt_str_replace(fsh_str *s, fsh_str *pattern, fsh_str *replacement) {
  int64_t at = fsh_rt_str_index_of(s, pattern, 0);
  if (at < 0) {
    fsh_rt_str_retain(s);
    return s;
  }
  int64_t n = fsh_rt_str_units(s), end = at + fsh_rt_str_units(pattern);
  fsh_parts p = { 0 };
  fsh_parts_add(&p, fsh_sub(s, 0, at));
  fsh_replacement(&p, s, replacement, at, end, n);
  fsh_parts_add(&p, fsh_sub(s, end, n));
  return fsh_parts_join(&p);
}

// JavaScript's replaceAll with a string pattern: every match, left to right and not
// overlapping; an empty pattern matches before every unit and at the end.
fsh_str *fsh_rt_str_replace_all(fsh_str *s, fsh_str *pattern, fsh_str *replacement) {
  int64_t n = fsh_rt_str_units(s), m = fsh_rt_str_units(pattern);
  fsh_parts p = { 0 };
  int64_t last = 0;
  if (m > 0 && fsh_has_lone(pattern)) {
    uint16_t *a = fsh_utf16(s), *b = fsh_utf16(pattern);
    for (int64_t i = 0; i + m <= n;) {
      if (memcmp(a + i, b, (size_t)m * sizeof(uint16_t)) == 0) {
        fsh_parts_add(&p, fsh_sub(s, last, i));
        fsh_replacement(&p, s, replacement, i, i + m, n);
        i += m;
        last = i;
      } else {
        i++;
      }
    }
    fsh_rt_free(a);
    fsh_rt_free(b);
  } else {
    for (int64_t at = fsh_rt_str_index_of(s, pattern, 0); at >= 0 && at <= n;) {
      fsh_parts_add(&p, fsh_sub(s, last, at));
      fsh_replacement(&p, s, replacement, at, at + m, n);
      last = at + m;
      if (m == 0 && at == n) break;
      at = fsh_rt_str_index_of(s, pattern, m == 0 ? at + 1 : at + m);
    }
  }
  fsh_parts_add(&p, fsh_sub(s, last, n));
  return fsh_parts_join(&p);
}

// One code point's UTF-8, a surrogate's as the 3-byte form Fish keeps a lone one in.
static int fsh_put_point(char *out, uint32_t c) {
  if (c < 0x80) { out[0] = c; return 1; }
  if (c < 0x800) { out[0] = 0xC0 | c >> 6; out[1] = 0x80 | (c & 0x3F); return 2; }
  if (c < 0x10000) { out[0] = 0xE0 | c >> 12; out[1] = 0x80 | (c >> 6 & 0x3F); out[2] = 0x80 | (c & 0x3F); return 3; }
  out[0] = 0xF0 | c >> 18; out[1] = 0x80 | (c >> 12 & 0x3F); out[2] = 0x80 | (c >> 6 & 0x3F); out[3] = 0x80 | (c & 0x3F);
  return 4;
}

// Code points as UTF-8, a high and a low surrogate side by side joining into their
// character, as they do in JavaScript's UTF-16; the units they make are counted.
static fsh_str *fsh_from_points(const uint32_t *points, int64_t n) {
  int64_t byte_len = 0, units = 0;
  for (int64_t i = 0; i < n; i++) {
    uint32_t c = points[i];
    if (c >= 0xD800 && c <= 0xDBFF && i + 1 < n && points[i + 1] >= 0xDC00 && points[i + 1] <= 0xDFFF) {
      c = 0x10000 + ((c - 0xD800) << 10) + (points[++i] - 0xDC00);
    }
    units += c >= 0x10000 ? 2 : 1;
    byte_len += c < 0x80 ? 1 : c < 0x800 ? 2 : c < 0x10000 ? 3 : 4;
  }
  fsh_str *s = fsh_str_new(byte_len);
  char *at = (char *)s->own;
  for (int64_t i = 0; i < n; i++) {
    uint32_t c = points[i];
    if (c >= 0xD800 && c <= 0xDBFF && i + 1 < n && points[i + 1] >= 0xDC00 && points[i + 1] <= 0xDFFF) {
      c = 0x10000 + ((c - 0xD800) << 10) + (points[++i] - 0xDC00);
    }
    at += fsh_put_point(at, c);
  }
  s->length = at - (char *)s->own;
  s->units = units;
  return fsh_str_done(s);
}

// String.fromCharCode: UTF-16 units.
fsh_str *fsh_rt_str_from_units(const uint16_t *units, int64_t n) {
  uint32_t *points = fsh_rt_alloc((n + 1) * sizeof(uint32_t));
  for (int64_t i = 0; i < n; i++) points[i] = units[i];
  fsh_str *s = fsh_from_points(points, n);
  fsh_rt_free(points);
  return s;
}

// String.fromCodePoint: one past 0x10FFFF is a panic, as JavaScript throws a RangeError for it.
fsh_str *fsh_rt_str_from_points(const uint32_t *points, int64_t n, const char *where) {
  for (int64_t i = 0; i < n; i++) {
    if (points[i] <= 0x10FFFF) continue;
    fsh_panic_at(where);
    char reason[64];
    snprintf(reason, sizeof reason, "invalid code point %u\n", points[i]);
    fsh_rt_panic(reason);
  }
  return fsh_from_points(points, n);
}

// The most bytes a string made by repeating may hold. Past it, making one panics, as
// JavaScript throws a RangeError; a usize count past i64's range arrives negative.
#define FSH_MAX_BYTES ((int64_t)1 << 40)

static _Noreturn void fsh_too_long(const char *at) {
  fsh_panic_at(at);
  fsh_rt_panic("invalid string length\n");
}

fsh_str *fsh_rt_str_repeat(fsh_str *s, int64_t count, const char *at) {
  if (count < 0) fsh_too_long(at);
  FSH_OPEN(s);
  if (count == 0 || s->length == 0) return fsh_small_of("", 0);
  if (count > FSH_MAX_BYTES / s->length) fsh_too_long(at);
  const unsigned char *b = (const unsigned char *)s->bytes;
  // A string ending in a lone high surrogate and starting with a lone low one joins a pair at
  // each seam, which joining does; at least six bytes each, the parts are no more than the text.
  if (s->length >= 6 && fsh_high_at(b + s->length - 3) && fsh_low_at(b)) {
    fsh_str **parts = fsh_rt_alloc(count * sizeof(fsh_str *));
    for (int64_t i = 0; i < count; i++) {
      fsh_rt_str_retain(s);
      parts[i] = s;
    }
    fsh_str *result = fsh_join_parts(parts, count);
    fsh_rt_free(parts);
    return result;
  }
  fsh_str *result = fsh_str_new(s->length * count);
  for (int64_t i = 0; i < count; i++) memcpy(result->own + i * s->length, s->bytes, s->length);
  int64_t known = __atomic_load_n(&s->units, __ATOMIC_ACQUIRE);
  result->units = known >= 0 ? known * count : -1;
  return fsh_str_done(result);
}

// JavaScript's padStart (start) or padEnd: the fill, a space by default, repeated and cut to
// make the string length units long.
fsh_str *fsh_rt_str_pad(fsh_str *s, int64_t length, fsh_str *fill, int32_t start, const char *at) {
  int64_t n = fsh_rt_str_units(s);
  fsh_str *space = fill ? NULL : fsh_str_of(" ", 1);
  if (!fill) fill = space;
  int64_t m = fsh_rt_str_units(fill);
  // An empty fill leaves the string as it is, however long it was asked to be. A length too
  // long to make panics before anything is held, so the unwind has nothing here to drop.
  if (m > 0 && (length < 0 || (length > n && (length - n) / m > FSH_MAX_BYTES / fsh_len(fill)))) {
    fsh_rt_str_release(space);
    fsh_too_long(at);
  }
  if (length <= n || m == 0) {
    fsh_rt_str_release(space);
    fsh_rt_str_retain(s);
    return s;
  }
  int64_t missing = length - n;
  fsh_rt_str_retain(s);
  fsh_str *body = fsh_rt_str_repeat(fill, missing / m, at), *rest = fsh_sub(fill, 0, missing % m);
  fsh_str *parts[3] = { s, body, rest };
  if (start) {
    parts[0] = body;
    parts[1] = rest;
    parts[2] = s;
  }
  fsh_str *result = fsh_join_parts(parts, 3);
  fsh_rt_str_release(space);
  return result;
}

// An index past the end panics as Rust's does; at is the "panicked at" line.
_Noreturn void fsh_rt_panic_bounds(const char *at, int64_t length, int64_t index) {
  char reason[96];
  snprintf(reason, sizeof reason, "index out of bounds: the len is %lld but the index is %llu\n", (long long)length, (unsigned long long)index);
  fsh_panic_at(at);
  fsh_rt_panic(reason);
}

// The same for an index that counts back from the end when negative, shown as written.
_Noreturn void fsh_rt_panic_index(const char *at, int64_t length, int64_t index) {
  char reason[96];
  snprintf(reason, sizeof reason, "index out of bounds: the len is %lld but the index is %lld\n", (long long)length, (long long)index);
  fsh_panic_at(at);
  fsh_rt_panic(reason);
}

// An assertion's panic, its message the reason; at is the "panicked at" line. The message is
// released here, as the panic unwinds past the statement that would release it.
_Noreturn void fsh_rt_panic_assert(const char *at, fsh_str *message) {
  fsh_str *text = message ? message : fsh_small_of("", 0);
  FSH_OPEN(text);
  size_t length = text->length;
  fsh_panic_at(at);
  if (length > 0) fsh_panic_write(text->bytes, length);
  fsh_panic_reason(length > 0 ? text->bytes : "", length);
  fsh_rt_str_release(message);
  fsh_rt_panic("\n");
}

// A Rust panic's message, which may hold NULs.
typedef struct { size_t length; char bytes[]; } fsh_rust_message;

// A panic a Rust function's shim caught: its message, kept where the call that raises it reads it.
void fsh_rt_rust_panicked(fsh_rust_message **out, const char *message, size_t length) {
  fsh_rust_message *copy = fsh_xmalloc(sizeof(fsh_rust_message) + length);
  copy->length = length;
  memcpy(copy->bytes, message, length);
  *out = copy;
}

// The Fish panic a Rust panic becomes at its call; at is the "panicked at" line.
_Noreturn void fsh_rt_panic_rust(const char *at, fsh_rust_message *reason) {
  fsh_panic_at(at);
  fsh_panic_write(reason->bytes, reason->length);
  fsh_panic_reason(reason->bytes, reason->length);
  fsh_rt_panic("\n");
}

// A Fish string's bytes for Rust to read, WTF-8, a lone surrogate in its 3-byte form. Rust reads
// a small string's bytes from its word itself, so s is a block.
const char *fsh_rt_rust_str_bytes(fsh_str *s, int64_t *length) {
  *length = s ? s->length : 0;
  return s ? s->bytes : "";
}

// A string Rust gives Fish, its bytes UTF-8, copied into a Fish string.
fsh_str *fsh_rt_rust_str(const char *bytes, int64_t length) {
  return fsh_str_of(bytes, length);
}

// After a Rust value's drop: a panic in it, which the shim handed back, raised as a Fish panic.
void fsh_rt_rust_dropped(fsh_rust_message **caught, const char *at) {
  if (*caught) fsh_rt_panic_rust(at, *caught);
}

// a < b, a === b and a > b as -1, 0 and 1, by UTF-16 code units as JavaScript orders strings.
// Past the bytes they share, both are read unit by unit from the character they differ in.
int32_t fsh_rt_str_compare(fsh_str *a, fsh_str *b) {
  if (a == b) return 0;
  FSH_OPEN(a);
  FSH_OPEN(b);
  int64_t n = a->length < b->length ? a->length : b->length;
  int64_t i = 0;
  while (i < n && a->bytes[i] == b->bytes[i]) i++;
  while (i > 0 && i < n && ((unsigned char)a->bytes[i] & 0xC0) == 0x80) i--;
  int64_t x = i, y = i;
  int hx = 0, hy = 0;
  while (x < a->length && y < b->length) {
    uint32_t u = fsh_next((const unsigned char *)a->bytes, &x, &hx), v = fsh_next((const unsigned char *)b->bytes, &y, &hy);
    if (u != v) return u < v ? -1 : 1;
  }
  return x < a->length ? 1 : y < b->length ? -1 : 0;
}

// FNV-1a over the first 16 UTF-16 units from seed, as the compiler's stringHash computes it for
// the strings a many-armed switch or match tests.
uint32_t fsh_rt_str_hash(fsh_str *s, uint32_t seed) {
  FSH_OPEN(s);
  uint32_t h = 2166136261u ^ seed;
  int64_t at = 0;
  int half = 0;
  for (int n = 0; n < 16 && at < s->length; n++) h = (h ^ fsh_next((const unsigned char *)s->bytes, &at, &half)) * 16777619u;
  return h;
}

static void fsh_print_bytes(FILE *out, const char *bytes, size_t n);

// A lone surrogate prints as U+FFFD, as a terminal shows one JavaScript prints.
void fsh_rt_str_print(int32_t stream, fsh_str *s) {
  FILE *out = stream == 2 ? stderr : stdout;
  FSH_OPEN(s);
  const unsigned char *p = (const unsigned char *)s->bytes, *end = p + s->length, *from = p;
  for (; p + 2 < end; p++) {
    if (!fsh_high_at(p) && !fsh_low_at(p)) continue;
    fsh_print_bytes(out, (const char *)from, p - from);
    fsh_print_bytes(out, "\xEF\xBF\xBD", 3);
    from = p + 3;
    p += 2;
  }
  fsh_print_bytes(out, (const char *)from, end - from);
}

// A NUL-terminated copy of a string's bytes for C, freed with fsh_rt_free; NULL when the string
// holds a NUL, which C would take for its end.
char *fsh_rt_str_cstring(fsh_str *s) {
  FSH_OPEN(s);
  if (memchr(s->bytes, 0, s->length)) return NULL;
  char *c = fsh_rt_alloc(s->length + 1);
  memcpy(c, s->bytes, s->length);
  c[s->length] = 0;
  return c;
}

// A string of n bytes of UTF-8, decoded as the web's TextDecoder does: each byte that can't
// start a sequence, and each longest start of one that is cut short or broken, becomes U+FFFD.
static fsh_str *fsh_from_utf8(const unsigned char *p, size_t n) {
  size_t out_len = 0;
  int valid = 1;
  for (size_t i = 0; i < n;) {
    unsigned char b = p[i];
    if (b < 0x80) {
      out_len++;
      i++;
      continue;
    }
    int need = b >= 0xC2 && b <= 0xDF ? 1 : b >= 0xE0 && b <= 0xEF ? 2 : b >= 0xF0 && b <= 0xF4 ? 3 : -1;
    // The second byte's range rules out overlong forms, surrogates and what is past U+10FFFF.
    unsigned char low = b == 0xE0 ? 0xA0 : b == 0xF0 ? 0x90 : 0x80, high = b == 0xED ? 0x9F : b == 0xF4 ? 0x8F : 0xBF;
    int k = 1;
    while (need > 0 && k <= need && i + k < n && p[i + k] >= (k == 1 ? low : 0x80) && p[i + k] <= (k == 1 ? high : 0xBF)) k++;
    if (need > 0 && k > need) {
      out_len += (size_t)(need + 1);
      i += (size_t)(need + 1);
    } else {
      valid = 0;
      out_len += 3;
      i += (size_t)(need < 0 ? 1 : k);
    }
  }
  if (valid) return fsh_str_of((const char *)p, (int64_t)n);
  if (out_len > (size_t)INT64_MAX) fsh_rt_panic("capacity overflow\n");
  fsh_str *s = fsh_str_new((int64_t)out_len);
  unsigned char *at = (unsigned char *)s->own;
  for (size_t i = 0; i < n;) {
    unsigned char b = p[i];
    int need = b < 0x80 ? 0 : b >= 0xC2 && b <= 0xDF ? 1 : b >= 0xE0 && b <= 0xEF ? 2 : b >= 0xF0 && b <= 0xF4 ? 3 : -1;
    // The second byte's range rules out overlong forms, surrogates and what is past U+10FFFF.
    unsigned char low = b == 0xE0 ? 0xA0 : b == 0xF0 ? 0x90 : 0x80, high = b == 0xED ? 0x9F : b == 0xF4 ? 0x8F : 0xBF;
    int k = 1;
    while (need > 0 && k <= need && i + k < n && p[i + k] >= (k == 1 ? low : 0x80) && p[i + k] <= (k == 1 ? high : 0xBF)) k++;
    if (need >= 0 && k > need) {
      memcpy(at, p + i, (size_t)(need + 1));
      at += need + 1;
      i += (size_t)(need + 1);
    } else {
      *at++ = 0xEF;
      *at++ = 0xBF;
      *at++ = 0xBD;
      i += (size_t)(need < 0 ? 1 : k);
    }
  }
  s->length = at - (unsigned char *)s->own;
  return fsh_str_done(s);
}

// A string of a C string's bytes up to its NUL.
fsh_str *fsh_rt_str_from_cstring(const char *c) {
  return fsh_from_utf8((const unsigned char *)c, strlen(c));
}

// 'new TextDecoder().decode(bytes)'.
// A leading byte order mark is dropped, as the web's decoder does by default.
fsh_str *fsh_rt_utf8_decode(fsh_array *bytes) {
  const unsigned char *p = (const unsigned char *)bytes->data;
  int bom = bytes->length >= 3 && p[0] == 0xEF && p[1] == 0xBB && p[2] == 0xBF;
  return fsh_from_utf8(p + (bom ? 3 : 0), bytes->length - (bom ? 3 : 0));
}

// A shared Dyn's block: its count sits 16 bytes before the value, which keeps its alignment.
void *fsh_rt_dyn_alloc(int64_t size) {
  char *raw = fsh_rt_alloc(size + 16);
  *(int64_t *)raw = 1;
  return raw + 16;
}

void *fsh_rt_dyn_retain(char *p) {
  __atomic_add_fetch((int64_t *)(p - 16), 1, __ATOMIC_RELAXED);
  return p;
}

// Whether this was the last count, so the value is dropped and the block freed.
_Bool fsh_rt_dyn_release(char *p) {
  return __atomic_sub_fetch((int64_t *)(p - 16), 1, __ATOMIC_ACQ_REL) == 0;
}

void fsh_rt_dyn_free(char *p) {
  fsh_rt_free(p - 16);
}

// Monotonic odd identity for closure values, so dynamic closures never collide with even-aligned
// per-function identity globals and never produce 0.
static uint64_t fsh_fn_id_counter = 1;

uint64_t fsh_rt_fn_next_id(void) {
  return __atomic_fetch_add(&fsh_fn_id_counter, 2, __ATOMIC_RELAXED);
}

// Milliseconds on the monotonic clock.
int64_t fsh_rt_now_ms(void) {
  fsh_sim_init();
  if (FSH_VIRTUAL) return fsh_sim_now_ns / 1000000;
  struct timespec now;
  clock_gettime(CLOCK_MONOTONIC, &now);
  return (int64_t)now.tv_sec * 1000 + now.tv_nsec / 1000000;
}

// The time now as an HTTP Date header writes it, like "Sun, 06 Nov 1994 08:49:37 GMT". Every
// response a server writes carries one, so each thread formats it once a second and keeps it.
static _Thread_local time_t fsh_date_second = -1;
static _Thread_local char fsh_date_text[64];

fsh_str *fsh_rt_http_date(void) {
  fsh_sim_init();
  time_t now = FSH_VIRTUAL ? (time_t)(FSH_SIM_EPOCH_MS / 1000 + fsh_sim_now_ns / 1000000000) : time(NULL);
  if (now != fsh_date_second) {
    struct tm at;
    gmtime_r(&now, &at);
    strftime(fsh_date_text, sizeof fsh_date_text, "%a, %d %b %Y %H:%M:%S GMT", &at);
    fsh_date_second = now;
  }
  return fsh_rt_str_from_cstring(fsh_date_text);
}

// 'new TextEncoder().encode(s)': its UTF-8 bytes, a lone surrogate becoming U+FFFD, whose
// encoding is as long.
void fsh_rt_utf8_encode(fsh_array *out, fsh_str *s) {
  FSH_OPEN(s);
  out->data = fsh_rt_array_alloc(s->length);
  out->length = out->capacity = s->length;
  if (!s->length) return;
  memcpy(out->data, s->bytes, s->length);
  unsigned char *p = (unsigned char *)out->data;
  for (int64_t i = 0; i + 2 < s->length; i++) {
    if (p[i] == 0xED && p[i + 1] >= 0xA0) {
      p[i] = 0xEF;
      p[i + 1] = 0xBF;
      p[i + 2] = 0xBD;
      i += 2;
    }
  }
}

// A number's decimal digits, written back from the end of text, with a minus when negative.
static char *fsh_decimal(uint64_t v, int negative, char *end) {
  char *at = end;
  do *--at = (char)('0' + v % 10); while ((v /= 10) != 0);
  if (negative) *--at = '-';
  return at;
}

fsh_str *fsh_rt_str_from_i64(int64_t v) {
  char text[24], *at = fsh_decimal(v < 0 ? 0 - (uint64_t)v : (uint64_t)v, v < 0, text + sizeof text);
  return fsh_str_of(at, text + sizeof text - at);
}

fsh_str *fsh_rt_str_from_u64(uint64_t v) {
  char text[24], *at = fsh_decimal(v, 0, text + sizeof text);
  return fsh_str_of(at, text + sizeof text - at);
}

static char *fsh_format(double x, int single, char *out) {
  if (isnan(x)) return strcpy(out, "NaN");
  if (isinf(x)) return strcpy(out, x < 0 ? "-Infinity" : "Infinity");
  if (x == 0) return strcpy(out, "0");
  char sci[40];
  for (int p = 1; p <= 17; p++) {
    snprintf(sci, sizeof sci, "%.*e", p - 1, x);
    if (single ? strtof(sci, NULL) == (float)x : strtod(sci, NULL) == x) break;
  }
  // sci is [-]d[.ddd]e(+|-)XX: gather the digits, without trailing zeros, and the exponent.
  char digits[24];
  int k = 0;
  const char *s = sci;
  int negative = *s == '-';
  if (negative) s++;
  for (; *s != 'e'; s++) if (*s != '.') digits[k++] = *s;
  while (k > 1 && digits[k - 1] == '0') k--;
  digits[k] = 0;
  int n = atoi(s + 1) + 1;
  char *o = out;
  if (negative) *o++ = '-';
  if (k <= n && n <= 21) {
    memcpy(o, digits, k);
    o += k;
    for (int i = k; i < n; i++) *o++ = '0';
  } else if (0 < n && n <= 21) {
    memcpy(o, digits, n);
    o += n;
    *o++ = '.';
    memcpy(o, digits + n, k - n);
    o += k - n;
  } else if (-6 < n && n <= 0) {
    *o++ = '0';
    *o++ = '.';
    for (int i = 0; i < -n; i++) *o++ = '0';
    memcpy(o, digits, k);
    o += k;
  } else {
    *o++ = digits[0];
    if (k > 1) {
      *o++ = '.';
      memcpy(o, digits + 1, k - 1);
      o += k - 1;
    }
    o += sprintf(o, "e%c%d", n - 1 < 0 ? '-' : '+', abs(n - 1));
  }
  *o = 0;
  return out;
}

// User-created symbols: each symbol is a unique 1-based 64-bit id indexing into a process-wide
// table of descriptions and global registry flags. Uses raw heap (fsh_xmalloc/fsh_xrealloc) so
// process-lifetime symbols are not reported by FISH_LEAKS.
typedef struct {
  char *desc;
  int64_t len;
  int32_t has_desc;
  int32_t is_global;
} fsh_symbol_entry;

static pthread_mutex_t fsh_symbols_lock = PTHREAD_MUTEX_INITIALIZER;
static fsh_symbol_entry *fsh_symbols = NULL;
static int64_t fsh_symbols_count = 0;
static int64_t fsh_symbols_cap = 0;
static int64_t *fsh_sym_reg_slots = NULL;
static int64_t fsh_sym_reg_cap = 0;
static int64_t fsh_sym_reg_count = 0;

static uint64_t fsh_sym_hash(const char *bytes, int64_t len) {
  uint64_t h = 14695981039346656037ULL;
  for (int64_t i = 0; i < len; i++) {
    h ^= (unsigned char)bytes[i];
    h *= 1099511628211ULL;
  }
  return h;
}

static int64_t fsh_sym_append_locked(char *desc, int64_t len, int32_t has_desc, int32_t is_global) {
  if (fsh_symbols_count == fsh_symbols_cap) {
    int64_t next = fsh_symbols_cap ? fsh_symbols_cap * 2 : 32;
    fsh_symbols = fsh_xrealloc(fsh_symbols, (size_t)next * sizeof(fsh_symbol_entry));
    fsh_symbols_cap = next;
  }
  int64_t idx = fsh_symbols_count++;
  fsh_symbols[idx].desc = desc;
  fsh_symbols[idx].len = len;
  fsh_symbols[idx].has_desc = has_desc;
  fsh_symbols[idx].is_global = is_global;
  return idx + 1;
}

static void fsh_sym_reg_grow_locked(void) {
  int64_t next = fsh_sym_reg_cap ? fsh_sym_reg_cap * 2 : 32;
  int64_t *slots = fsh_xmalloc((size_t)next * sizeof(int64_t));
  memset(slots, 0, (size_t)next * sizeof(int64_t));
  uint64_t mask = (uint64_t)(next - 1);
  for (int64_t i = 0; i < fsh_sym_reg_cap; i++) {
    int64_t id = fsh_sym_reg_slots[i];
    if (id == 0) continue;
    const fsh_symbol_entry *e = &fsh_symbols[id - 1];
    uint64_t slot = fsh_sym_hash(e->desc, e->len) & mask;
    while (slots[slot] != 0) slot = (slot + 1) & mask;
    slots[slot] = id;
  }
  free(fsh_sym_reg_slots);
  fsh_sym_reg_slots = slots;
  fsh_sym_reg_cap = next;
}

int64_t fsh_rt_symbol_new(int32_t has_desc, fsh_str *desc) {
  char *copy = NULL;
  int64_t len = 0;
  if (has_desc && desc != NULL) {
    FSH_OPEN(desc);
    len = desc->length;
    copy = fsh_xmalloc((size_t)len + 1);
    if (len > 0) memcpy(copy, desc->bytes, (size_t)len);
    copy[len] = 0;
  } else {
    has_desc = 0;
  }
  pthread_mutex_lock(&fsh_symbols_lock);
  int64_t id = fsh_sym_append_locked(copy, len, has_desc, 0);
  pthread_mutex_unlock(&fsh_symbols_lock);
  return id;
}

int64_t fsh_rt_symbol_for(fsh_str *key) {
  FSH_OPEN(key);
  const char *bytes = key->bytes;
  int64_t len = key->length;
  uint64_t hash = fsh_sym_hash(bytes, len);
  pthread_mutex_lock(&fsh_symbols_lock);
  if (fsh_sym_reg_cap > 0) {
    uint64_t mask = (uint64_t)(fsh_sym_reg_cap - 1);
    uint64_t slot = hash & mask;
    while (fsh_sym_reg_slots[slot] != 0) {
      int64_t id = fsh_sym_reg_slots[slot];
      const fsh_symbol_entry *e = &fsh_symbols[id - 1];
      if (e->len == len && (len == 0 || memcmp(e->desc, bytes, (size_t)len) == 0)) {
        pthread_mutex_unlock(&fsh_symbols_lock);
        return id;
      }
      slot = (slot + 1) & mask;
    }
  }
  if ((fsh_sym_reg_count + 1) * 2 > fsh_sym_reg_cap) fsh_sym_reg_grow_locked();
  char *copy = fsh_xmalloc((size_t)len + 1);
  if (len > 0) memcpy(copy, bytes, (size_t)len);
  copy[len] = 0;
  int64_t id = fsh_sym_append_locked(copy, len, 1, 1);
  uint64_t mask = (uint64_t)(fsh_sym_reg_cap - 1);
  uint64_t slot = hash & mask;
  while (fsh_sym_reg_slots[slot] != 0) slot = (slot + 1) & mask;
  fsh_sym_reg_slots[slot] = id;
  fsh_sym_reg_count++;
  pthread_mutex_unlock(&fsh_symbols_lock);
  return id;
}

fsh_str *fsh_rt_symbol_description(int64_t id) {
  const char *d = NULL;
  int64_t len = 0;
  int32_t has = 0;
  pthread_mutex_lock(&fsh_symbols_lock);
  if (id >= 1 && id <= fsh_symbols_count) {
    const fsh_symbol_entry *e = &fsh_symbols[id - 1];
    d = e->desc;
    len = e->len;
    has = e->has_desc;
  }
  pthread_mutex_unlock(&fsh_symbols_lock);
  if (!has) return NULL;
  return fsh_str_of(d, len);
}

fsh_str *fsh_rt_symbol_key_for(int64_t id) {
  const char *d = NULL;
  int64_t len = 0;
  int32_t found = 0;
  pthread_mutex_lock(&fsh_symbols_lock);
  if (id >= 1 && id <= fsh_symbols_count) {
    const fsh_symbol_entry *e = &fsh_symbols[id - 1];
    if (e->is_global) {
      d = e->desc;
      len = e->len;
      found = 1;
    }
  }
  pthread_mutex_unlock(&fsh_symbols_lock);
  if (!found) return NULL;
  return fsh_str_of(d, len);
}

fsh_str *fsh_rt_symbol_to_string(int64_t id) {
  const char *d = NULL;
  int64_t len = 0;
  int32_t has = 0;
  pthread_mutex_lock(&fsh_symbols_lock);
  if (id >= 1 && id <= fsh_symbols_count) {
    const fsh_symbol_entry *e = &fsh_symbols[id - 1];
    d = e->desc;
    len = e->len;
    has = e->has_desc;
  }
  pthread_mutex_unlock(&fsh_symbols_lock);
  if (!has) return fsh_str_of("Symbol()", 8);
  char *buf = fsh_xmalloc((size_t)len + 9);
  memcpy(buf, "Symbol(", 7);
  if (len > 0) memcpy(buf + 7, d, (size_t)len);
  buf[7 + len] = ')';
  fsh_str *out = fsh_str_of(buf, len + 8);
  free(buf);
  return out;
}

