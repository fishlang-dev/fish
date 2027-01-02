// A new block holding room for length bytes of its own, its UTF-16 length not yet known. Code
// that fills it may leave a short string in a block; fsh_str_done makes that small.
static fsh_str *fsh_str_new(int64_t length) {
  int64_t size = 0;
  if (length < 0 || __builtin_add_overflow(length, (int64_t)sizeof(fsh_str), &size)) fsh_rt_panic("capacity overflow\n");
  fsh_str *s = fsh_rt_alloc(size);
  s->count = 1;
  s->length = length;
  s->bytes = s->own;
  s->base = NULL;
  s->units = -1;
  s->crumbs = NULL;
  s->capacity = length;
  return s;
}

static fsh_str *fsh_str_of(const char *bytes, int64_t length) {
  if (length <= FSH_SMALL) return fsh_small_of(bytes, length);
  fsh_str *s = fsh_str_new(length);
  memcpy(s->own, bytes, length);
  return s;
}

// A block just filled, made small when it is short enough.
static fsh_str *fsh_str_done(fsh_str *s) {
  if (s->length > FSH_SMALL) return s;
  fsh_str *small = fsh_small_of(s->bytes, s->length);
  fsh_rt_free(s);
  return small;
}

// Text is WTF-8: UTF-8, plus a lone surrogate in its 3-byte form, as JavaScript strings may
// hold one. A surrogate's 3-byte form starts ED A0 to ED BF; a high one ED A0 to ED AF.
static int fsh_high_at(const unsigned char *p) { return p[0] == 0xED && p[1] >= 0xA0 && p[1] <= 0xAF; }
static int fsh_low_at(const unsigned char *p) { return p[0] == 0xED && p[1] >= 0xB0 && p[1] <= 0xBF; }
static uint32_t fsh_three(const unsigned char *p) { return (p[0] & 0x0F) << 12 | (p[1] & 0x3F) << 6 | (p[2] & 0x3F); }

// The code point at byte at in s, as a new string, moving at past it; NULL past the end. A
// lone surrogate's 3-byte form is a code point of its own, as JavaScript's iterator gives one.
fsh_str *fsh_rt_str_next(fsh_str *s, int64_t *at) {
  FSH_OPEN(s);
  if (*at >= s->length) return NULL;
  const unsigned char *p = (const unsigned char *)s->bytes + *at;
  int64_t n = p[0] < 0x80 ? 1 : p[0] < 0xE0 ? 2 : p[0] < 0xF0 ? 3 : 4;
  if (*at + n > s->length) n = s->length - *at;
  *at += n;
  return fsh_str_of((const char *)p, n);
}

// Joins strings. Where a lone high surrogate meets a lone low one, the two become the pair's
// 4-byte form, as joining them in JavaScript makes one character.
fsh_str *fsh_rt_str_join(fsh_str **parts, int64_t n) {
  int64_t length = 0, units = 0;
  for (int64_t i = 0; i < n; i++) {
    if (__builtin_add_overflow(length, fsh_len(parts[i]), &length)) fsh_rt_panic("capacity overflow\n");
    int64_t known = fsh_known_units(parts[i]);
    units = units < 0 || known < 0 ? -1 : units + known;
  }
  // Joining only ever shortens at a pair, so a short total is built on the stack.
  char small[FSH_SMALL + 1];
  fsh_str *s = length <= FSH_SMALL ? NULL : fsh_str_new(length);
  unsigned char *own = s ? (unsigned char *)s->own : (unsigned char *)small;
  unsigned char *at = own;
  for (int64_t i = 0; i < n; i++) {
    fsh_str *part = parts[i];
    FSH_OPEN(part);
    const unsigned char *from = (const unsigned char *)part->bytes;
    int64_t size = part->length;
    if (size >= 3 && at - own >= 3 && fsh_high_at(at - 3) && fsh_low_at(from)) {
      uint32_t code = 0x10000 + ((fsh_three(at - 3) - 0xD800) << 10) + (fsh_three(from) - 0xDC00);
      at -= 3;
      *at++ = 0xF0 | code >> 18;
      *at++ = 0x80 | (code >> 12 & 0x3F);
      *at++ = 0x80 | (code >> 6 & 0x3F);
      *at++ = 0x80 | (code & 0x3F);
      from += 3;
      size -= 3;
    }
    memcpy(at, from, size);
    at += size;
  }
  if (!s) return fsh_small_of(small, at - own);
  s->length = at - own;
  s->units = units;
  return fsh_str_done(s);
}

fsh_str *fsh_rt_str_concat(fsh_str *a, fsh_str *b) {
  fsh_str *parts[2] = { a, b };
  return fsh_rt_str_join(parts, 2);
}

// `+=` on a string: appends b to the string *slot holds. When the slot holds the only count on a
// block, the bytes go on its end, into room it has or a block twice as big, so a loop of appends
// takes time linear in the result; no other holder can see the change. read is the target as
// read before the right side ran, with a count of its own, when that side might have changed it;
// NULL when it could not.
void fsh_rt_str_append(fsh_str **slot, fsh_str *read, fsh_str *b) {
  fsh_str *a = *slot;
  if (read) {
    // The right side gave the target a new value: JavaScript appends to the one read first.
    if (read != a) {
      *slot = fsh_rt_str_concat(read, b);
      fsh_rt_str_release(read);
      fsh_rt_str_release(a);
      return;
    }
    fsh_rt_str_release(read);
  }
  int64_t units = fsh_known_units(b);
  FSH_OPEN(b);
  int64_t length = 0, size = b->length, need = 0;
  int unique = !fsh_small(a) && a->base == NULL && __atomic_load_n(&a->count, __ATOMIC_RELAXED) == 1;
  if (unique) length = a->length;
  // A lone high surrogate meeting a lone low one is left to the join, which makes them one character.
  int pair = unique && size >= 3 && length >= 3 && fsh_high_at((unsigned char *)a->own + length - 3) && fsh_low_at((const unsigned char *)b->bytes);
  if (!unique || pair || __builtin_add_overflow(length, size, &need)) {
    *slot = fsh_rt_str_concat(a, b);
    fsh_rt_str_release(a);
    return;
  }
  units = a->units < 0 || units < 0 ? -1 : a->units + units;
  if (need > a->capacity) {
    fsh_str *grown = fsh_str_new(length > need / 2 ? length * 2 : need);
    memcpy(grown->own, a->own, length);
    memcpy(grown->own + length, b->bytes, size);
    grown->length = need;
    grown->units = units;
    fsh_rt_str_release(a);
    *slot = grown;
    return;
  }
  // b may be a itself, whose first length bytes the copy leaves as they were.
  memcpy(a->own + length, b->bytes, size);
  a->length = need;
  a->units = units;
  // Breadcrumbs are sized for the units the string had.
  fsh_rt_free(a->crumbs);
  a->crumbs = NULL;
}

// The pieces of an array's join, gathered so they are joined once, in time linear in the result.
typedef struct { fsh_str **parts; int64_t count, capacity; } fsh_joining;

void *fsh_rt_join_start(void) {
  return fsh_xcalloc(1, sizeof(fsh_joining));
}

void fsh_rt_join_push(fsh_joining *j, fsh_str *s) {
  if (j->count == j->capacity) {
    j->capacity = j->capacity > 0 ? j->capacity * 2 : 8;
    j->parts = fsh_xrealloc(j->parts, (size_t)j->capacity * sizeof(fsh_str *));
  }
  fsh_rt_str_retain(s);
  j->parts[j->count++] = s;
}

fsh_str *fsh_rt_join_end(fsh_joining *j) {
  fsh_str *s = fsh_rt_str_join(j->parts, j->count);
  for (int64_t i = 0; i < j->count; i++) fsh_rt_str_release(j->parts[i]);
  free(j->parts);
  free(j);
  return s;
}

// The UTF-16 unit at byte *at, moving past it. A 4-byte character is two units: its high
// surrogate, leaving *at on the character with *half set, then its low one.
static uint32_t fsh_next(const unsigned char *s, int64_t *at, int *half) {
  const unsigned char *p = s + *at;
  uint32_t c = p[0];
  if (c < 0x80) { *at += 1; return c; }
  if (c < 0xE0) { *at += 2; return (c & 0x1F) << 6 | (p[1] & 0x3F); }
  if (c < 0xF0) { *at += 3; return fsh_three(p); }
  uint32_t code = (c & 0x07) << 18 | (p[1] & 0x3F) << 12 | (p[2] & 0x3F) << 6 | (p[3] & 0x3F);
  if (!*half) { *half = 1; return 0xD800 + ((code - 0x10000) >> 10); }
  *half = 0;
  *at += 4;
  return 0xDC00 + ((code - 0x10000) & 0x3FF);
}

// The UTF-16 length, counted once and kept; a small string's is counted each time.
int64_t fsh_rt_str_units(fsh_str *s) {
  // A small string of ASCII bytes, the usual one, has a unit per byte.
  if (fsh_small(s) && ((uint64_t)(uintptr_t)s & 0x8080808080808000ull) == 0) return fsh_len(s);
  FSH_OPEN(s);
  int64_t known = __atomic_load_n(&s->units, __ATOMIC_ACQUIRE);
  if (known >= 0) return known;
  int64_t at = 0, n = 0;
  int half = 0;
  while (at < s->length) {
    fsh_next((const unsigned char *)s->bytes, &at, &half);
    n++;
  }
  __atomic_store_n(&s->units, n, __ATOMIC_RELEASE);
  return n;
}

static int64_t fsh_known_units(fsh_str *s) {
  return fsh_small(s) ? fsh_rt_str_units(s) : __atomic_load_n(&s->units, __ATOMIC_ACQUIRE);
}

// Breadcrumbs: where every 64th UTF-16 unit is, as its character's byte offset times two, plus
// one when the unit is a pair's second half. A literal's are made by the compiler.
#define FSH_STRIDE 64

// Two threads may build them at once; the first to finish installs its own, and the other
// frees what it built.
static void fsh_crumbs(fsh_str *s, int64_t units) {
  int64_t *crumbs = fsh_rt_alloc((units / FSH_STRIDE + 1) * sizeof(int64_t));
  int64_t at = 0;
  int half = 0;
  for (int64_t unit = 0; unit < units; unit++) {
    if (unit % FSH_STRIDE == 0) crumbs[unit / FSH_STRIDE] = at * 2 + half;
    fsh_next((const unsigned char *)s->bytes, &at, &half);
  }
  int64_t *none = NULL;
  if (!__atomic_compare_exchange_n(&s->crumbs, &none, crumbs, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) fsh_rt_free(crumbs);
}

// Where UTF-16 unit i is: the byte its character starts at, and whether it is the second half
// of a pair. All-ASCII text is indexed directly; other text walks on from the breadcrumb at
// or before i, at most 63 units.
static int64_t fsh_seek(fsh_str *s, int64_t i, int *half) {
  FSH_OPEN(s);
  *half = 0;
  int64_t units = fsh_rt_str_units(s);
  if (units == s->length) return i;
  if (i >= units) return s->length;
  int64_t at = 0, unit = 0;
  int64_t *crumbs = __atomic_load_n(&s->crumbs, __ATOMIC_ACQUIRE);
  if (!crumbs && __atomic_load_n(&s->count, __ATOMIC_RELAXED) >= 0 && units > FSH_STRIDE) {
    fsh_crumbs(s, units);
    crumbs = __atomic_load_n(&s->crumbs, __ATOMIC_ACQUIRE);
  }
  if (crumbs) {
    int64_t crumb = crumbs[i / FSH_STRIDE];
    at = crumb / 2;
    *half = crumb % 2;
    unit = i / FSH_STRIDE * FSH_STRIDE;
  }
  for (; unit < i; unit++) fsh_next((const unsigned char *)s->bytes, &at, half);
  return at;
}

uint16_t fsh_rt_str_unit(fsh_str *s, int64_t i) {
  FSH_OPEN(s);
  int half;
  int64_t at = fsh_seek(s, i, &half);
  return fsh_next((const unsigned char *)s->bytes, &at, &half);
}

// The one-unit string at UTF-16 unit i: a character's own bytes, or for half of a pair, that
// lone surrogate, as JavaScript gives.
fsh_str *fsh_rt_str_at(fsh_str *s, int64_t i) {
  uint32_t u = fsh_rt_str_unit(s, i);
  char bytes[3];
  int n = 0;
  if (u < 0x80) bytes[n++] = u;
  else if (u < 0x800) {
    bytes[n++] = 0xC0 | u >> 6;
    bytes[n++] = 0x80 | (u & 0x3F);
  } else {
    bytes[n++] = 0xE0 | u >> 12;
    bytes[n++] = 0x80 | (u >> 6 & 0x3F);
    bytes[n++] = 0x80 | (u & 0x3F);
  }
  return fsh_str_of(bytes, n);
}

// s.at(i): the one-unit string, a negative i counting from the end, or NULL past either end.
fsh_str *fsh_rt_str_at_or_null(fsh_str *s, int64_t i) {
  int64_t n = fsh_rt_str_units(s);
  if (i < 0) i += n;
  return i < 0 || i >= n ? NULL : fsh_rt_str_at(s, i);
}

// s.charAt(i): the one-unit string, or an empty one out of range.
fsh_str *fsh_rt_str_char_at(fsh_str *s, int64_t i) {
  if (i < 0 || i >= fsh_rt_str_units(s)) return fsh_str_of("", 0);
  return fsh_rt_str_at(s, i);
}

// s.codePointAt(i): the code point a pair starting at i makes, or the unit there, or -1 past
// the end.
int64_t fsh_rt_str_code_point_at(fsh_str *s, int64_t i) {
  int64_t n = fsh_rt_str_units(s);
  if (i < 0 || i >= n) return -1;
  uint16_t high = fsh_rt_str_unit(s, i);
  if (high < 0xD800 || high > 0xDBFF || i + 1 >= n) return high;
  uint16_t low = fsh_rt_str_unit(s, i + 1);
  if (low < 0xDC00 || low > 0xDFFF) return high;
  return 0x10000 + ((int64_t)(high - 0xD800) << 10) + (low - 0xDC00);
}

// Searching. A search with no lone surrogate matches whole characters, so it compares bytes;
// one holding a lone surrogate may match half of a pair, so it compares UTF-16 units.
static int fsh_has_lone(fsh_str *s) {
  FSH_OPEN(s);
  const unsigned char *p = (const unsigned char *)s->bytes;
  for (int64_t i = 0; i + 1 < s->length; i++) if (p[i] == 0xED && p[i + 1] >= 0xA0) return 1;
  return 0;
}

// The UTF-16 units of s, in a buffer the caller frees.
static uint16_t *fsh_utf16(fsh_str *s) {
  FSH_OPEN(s);
  uint16_t *units = fsh_rt_alloc((fsh_rt_str_units(s) + 1) * sizeof(uint16_t));
  int64_t at = 0, n = 0;
  int half = 0;
  while (at < s->length) units[n++] = fsh_next((const unsigned char *)s->bytes, &at, &half);
  return units;
}

static int64_t fsh_clamp(int64_t i, int64_t n) {
  return i < 0 ? 0 : i > n ? n : i;
}

// Where needle first occurs in s at or after unit from, by units, or -1.
static int64_t fsh_find_units(fsh_str *s, fsh_str *needle, int64_t from) {
  int64_t n = fsh_rt_str_units(s), m = fsh_rt_str_units(needle), found = -1;
  uint16_t *a = fsh_utf16(s), *b = fsh_utf16(needle);
  for (int64_t i = from; found < 0 && i + m <= n; i++) {
    if (memcmp(a + i, b, m * sizeof(uint16_t)) == 0) found = i;
  }
  fsh_rt_free(a);
  fsh_rt_free(b);
  return found;
}

// A match's unit is counted from where the search started, whose unit is known, so repeated
// searches along a string take linear time.
int64_t fsh_rt_str_index_of(fsh_str *s, fsh_str *needle, int64_t from) {
  FSH_OPEN(s);
  FSH_OPEN(needle);
  int64_t n = fsh_rt_str_units(s);
  from = fsh_clamp(from, n);
  if (needle->length == 0) return from;
  if (fsh_has_lone(needle)) return fsh_find_units(s, needle, from);
  int half;
  int64_t start = fsh_seek(s, from, &half);
  int64_t unit = from;
  if (half) {
    start += 4;
    unit++;
  }
  for (int64_t at = start; at + needle->length <= s->length; at++) {
    const char *first = memchr(s->bytes + at, needle->bytes[0], s->length - needle->length + 1 - at);
    if (!first) break;
    at = first - s->bytes;
    if (memcmp(s->bytes + at, needle->bytes, needle->length) != 0) continue;
    if (n == s->length) return at;
    int h = 0;
    for (int64_t i = start; i < at; unit++) fsh_next((const unsigned char *)s->bytes, &i, &h);
    return unit;
  }
  return -1;
}

// Where needle last occurs in s starting at or before unit from, by units, or -1.
int64_t fsh_rt_str_last_index_of(fsh_str *s, fsh_str *needle, int64_t from) {
  FSH_OPEN(s);
  FSH_OPEN(needle);
  int64_t n = fsh_rt_str_units(s), m = fsh_rt_str_units(needle);
  from = fsh_clamp(from, n);
  if (m > n) return -1;
  if (from > n - m) from = n - m;
  // By bytes, back from where unit from is, at each character's start; the unit a match is at
  // is its byte offset when every character is one byte, else counted up to it.
  if (needle->length == 0) return from;
  if (!fsh_has_lone(needle)) {
    int half;
    int64_t start = fsh_seek(s, from, &half);
    for (int64_t at = start; at >= 0; at--) {
      if ((((const unsigned char *)s->bytes)[at] & 0xc0) == 0x80) continue;
      if (at + needle->length > s->length || memcmp(s->bytes + at, needle->bytes, needle->length) != 0) continue;
      if (n == s->length) return at;
      int64_t unit = 0, i = 0;
      int h = 0;
      while (i < at) {
        fsh_next((const unsigned char *)s->bytes, &i, &h);
        unit++;
      }
      return unit;
    }
    return -1;
  }
  uint16_t *a = fsh_utf16(s), *b = fsh_utf16(needle);
  int64_t found = -1;
  for (int64_t i = from; found < 0 && i >= 0; i--) {
    if (memcmp(a + i, b, m * sizeof(uint16_t)) == 0) found = i;
  }
  fsh_rt_free(a);
  fsh_rt_free(b);
  return found;
}

int32_t fsh_rt_str_starts_with(fsh_str *s, fsh_str *needle, int64_t position) {
  FSH_OPEN(s);
  FSH_OPEN(needle);
  int64_t n = fsh_rt_str_units(s), m = fsh_rt_str_units(needle);
  position = fsh_clamp(position, n);
  if (m == 0) return 1;
  if (position + m > n) return 0;
  if (fsh_has_lone(needle)) return fsh_find_units(s, needle, position) == position;
  int half;
  int64_t at = fsh_seek(s, position, &half);
  return !half && at + needle->length <= s->length && memcmp(s->bytes + at, needle->bytes, needle->length) == 0;
}

int32_t fsh_rt_str_ends_with(fsh_str *s, fsh_str *needle, int64_t end) {
  FSH_OPEN(s);
  FSH_OPEN(needle);
  int64_t n = fsh_rt_str_units(s), m = fsh_rt_str_units(needle);
  end = fsh_clamp(end, n);
  if (m == 0) return 1;
  if (end - m < 0) return 0;
  if (fsh_has_lone(needle)) return fsh_find_units(s, needle, end - m) == end - m;
  int half;
  int64_t at = fsh_seek(s, end, &half);
  return !half && at - needle->length >= 0 && memcmp(s->bytes + at - needle->length, needle->bytes, needle->length) == 0;
}

// Writes UTF-16 unit u, below 0x10000, as WTF-8.
static int fsh_put(char *out, uint32_t u) {
  if (u < 0x80) {
    out[0] = u;
    return 1;
  }
  if (u < 0x800) {
    out[0] = 0xC0 | u >> 6;
    out[1] = 0x80 | (u & 0x3F);
    return 2;
  }
  out[0] = 0xE0 | u >> 12;
  out[1] = 0x80 | (u >> 6 & 0x3F);
  out[2] = 0x80 | (u & 0x3F);
  return 3;
}

// Bytes [a, b) of s, starting and ending at characters, sharing the block they live in,
// or copying into a compact block when slicing a small piece out of a large heap parent.
static fsh_str *fsh_share(fsh_str *s, int64_t a, int64_t b) {
  int64_t len = b - a;
  if (len <= FSH_SMALL) return fsh_small_of(s->bytes + a, len);
  fsh_str *base = s->base ? s->base : s;
  if (__atomic_load_n(&base->count, __ATOMIC_RELAXED) >= 0 && base->length > 1024 && len <= base->length / 4) {
    return fsh_str_of(s->bytes + a, len);
  }
  fsh_str *slice = fsh_rt_alloc(sizeof(fsh_str));
  slice->count = 1;
  slice->length = len;
  slice->bytes = s->bytes + a;
  slice->base = base;
  fsh_rt_str_retain(slice->base);
  slice->units = -1;
  slice->crumbs = NULL;
  slice->capacity = 0;
  return slice;
}

// UTF-16 units [from, to) of s, with 0 <= from <= to <= its length. The slice shares the bytes
// of the block they live in; an end that cuts a pair makes it a copy holding that half as a
// lone surrogate.
// ponytail: a slice keeps its whole base alive, as a Swift substring does; copy small slices
// if pinned memory shows up.
static fsh_str *fsh_sub(fsh_str *s, int64_t from, int64_t to) {
  if (from == to) return fsh_small_of("", 0);
  FSH_OPEN(s);
  int cut_start, cut_end;
  int64_t a = fsh_seek(s, from, &cut_start), b = fsh_seek(s, to, &cut_end);
  const unsigned char *bytes = (const unsigned char *)s->bytes;
  fsh_str *slice;
  if (!cut_start && !cut_end) {
    slice = fsh_share(s, a, b);
  } else {
    int64_t start = cut_start ? a + 4 : a;
    slice = fsh_str_new(3 + (b - start) + 3);
    char *out = slice->own;
    int half = 1;
    int64_t at = a;
    if (cut_start) out += fsh_put(out, fsh_next(bytes, &at, &half));
    memcpy(out, s->bytes + start, b - start);
    out += b - start;
    half = 0;
    at = b;
    if (cut_end) out += fsh_put(out, fsh_next(bytes, &at, &half));
    slice->length = out - slice->own;
    slice = fsh_str_done(slice);
  }
  if (!fsh_small(slice)) slice->units = to - from;
  return slice;
}

// JavaScript's slice: a negative bound counts from the end, bounds clamp to the length, and
// reversed bounds give the empty string.
fsh_str *fsh_rt_str_slice(fsh_str *s, int64_t start, int64_t end, int32_t ended) {
  int64_t n = fsh_rt_str_units(s);
  if (!ended) end = n;
  start = start < 0 ? (start + n < 0 ? 0 : start + n) : (start > n ? n : start);
  end = end < 0 ? (end + n < 0 ? 0 : end + n) : (end > n ? n : end);
  return fsh_sub(s, start, start < end ? end : start);
}

// JavaScript's substring: bounds clamp to 0 and the length, and reversed bounds swap.
fsh_str *fsh_rt_str_substring(fsh_str *s, int64_t start, int64_t end, int32_t ended) {
  int64_t n = fsh_rt_str_units(s);
  if (!ended) end = n;
  start = start < 0 ? 0 : start > n ? n : start;
  end = end < 0 ? 0 : end > n ? n : end;
  return start < end ? fsh_sub(s, start, end) : fsh_sub(s, end, start);
}

// Whether this build aborts on a panic; the program's IR defines it, and this default serves a
// program without one.
__attribute__((weak)) const int32_t fsh_panic_abort = 0;

// The stack of the process.exit() running exit's listeners on this thread, NULL outside one.
static _Thread_local char *fsh_exit_frame = NULL;

#ifndef __wasi__
// Guard for catching secondary panics during task frame drops on panic/abort.
static _Thread_local jmp_buf *fsh_drop_catch = NULL;
static _Thread_local char *fsh_drop_frame = NULL;
static _Unwind_Reason_Code fsh_unwound(int version, _Unwind_Action actions, _Unwind_Exception_Class kind,
                                       struct _Unwind_Exception *exception, struct _Unwind_Context *context, void *data) {
  (void)version, (void)kind, (void)exception, (void)data;
  if (fsh_drop_catch && fsh_drop_frame && (char *)_Unwind_GetCFA(context) > fsh_drop_frame) {
    longjmp(*fsh_drop_catch, 1);
  }
  // A panic that left an exit listener ends the program, as process.exit() has nothing to go back to.
  if (fsh_exit_frame && (char *)_Unwind_GetCFA(context) > fsh_exit_frame) {
    fsh_panic_began = fsh_abandoned = 1;
    exit(101);
  }
  if (actions & _UA_END_OF_STACK) {
    fsh_panic_began = 1;
    exit(101);
  }
  return _URC_NO_REASON;
}
#endif

// Every panic: the message, after what was already printed, then an abort, or an unwind that
// runs each frame's drops and exits with 101 once it reaches the end of the stack.
// Each thread's token, which marks the locks it holds. A panic leaves its locks held, and the
// thread takes a new token, so a task it runs next waits for them rather than seeing its own.
static int32_t fsh_tokens = 0;
static _Thread_local int32_t fsh_token = 0;
// Whether this thread is unwinding a panic, so a drop knows it from an ordinary one.
static _Thread_local int32_t fsh_unwinding = 0;

// A debug build's shadow stack: a frame for each of the program's own functions that is running,
// pushed on entry and popped on return by the program's IR, naming the function and the call it
// is making. A release build never touches it.
typedef struct fsh_frame { const char *site; const char *name; struct fsh_frame *prev; } fsh_frame;
_Thread_local fsh_frame *fsh_rt_frames = NULL;
#ifdef FSH_PROFILE
static int fsh_prof_register(void);
static void fsh_prof_unregister(int slot);
static int fsh_prof_is_active(void);
#endif
// Where the task this thread is polling was spawned, and the panic's "panicked at" line.
static _Thread_local const char *fsh_spawned_at = NULL;
static _Thread_local const char *fsh_panic_line = NULL;

// Allocation budget peak reporting (FISH_BUDGET_REPORT=1, set by `fishc test`).
typedef struct {
  const char *name;
  int64_t limit;
  int64_t peak;
} fsh_ab_peak;
static pthread_mutex_t fsh_ab_report_lock = PTHREAD_MUTEX_INITIALIZER;
static int32_t fsh_ab_report_on = 0;
static fsh_ab_peak *fsh_ab_peaks = NULL;
static int64_t fsh_ab_peak_count = 0;
static int64_t fsh_ab_peak_cap = 0;

__attribute__((constructor)) static void fsh_ab_report_start(void) {
  const char *asked = getenv("FISH_BUDGET_REPORT");
  if (!asked || asked[0] != '1') return;
  unsetenv("FISH_BUDGET_REPORT");
  fsh_ab_report_on = 1;
}

static void fsh_ab_record_peak(const char *name, int64_t limit, int64_t peak) {
  if (!fsh_ab_report_on || !name) return;
  pthread_mutex_lock(&fsh_ab_report_lock);
  for (int64_t i = 0; i < fsh_ab_peak_count; i++) {
    if (fsh_ab_peaks[i].limit == limit && strcmp(fsh_ab_peaks[i].name, name) == 0) {
      if (peak > fsh_ab_peaks[i].peak) fsh_ab_peaks[i].peak = peak;
      pthread_mutex_unlock(&fsh_ab_report_lock);
      return;
    }
  }
  if (fsh_ab_peak_count == fsh_ab_peak_cap) {
    int64_t cap = fsh_ab_peak_cap ? fsh_ab_peak_cap * 2 : 16;
    fsh_ab_peaks = fsh_xrealloc(fsh_ab_peaks, (size_t)cap * sizeof(fsh_ab_peak));
    fsh_ab_peak_cap = cap;
  }
  fsh_ab_peaks[fsh_ab_peak_count++] = (fsh_ab_peak){ name, limit, peak };
  pthread_mutex_unlock(&fsh_ab_report_lock);
}

// Per-future-frame map of active async `@budget` states, keyed by the pinned future frame pointer.
typedef struct {
  void *key;
  fsh_alloc_budget *budget;
} fsh_ab_async_entry;
static pthread_mutex_t fsh_ab_async_lock = PTHREAD_MUTEX_INITIALIZER;
static fsh_ab_async_entry *fsh_ab_async = NULL;
static int64_t fsh_ab_async_count = 0;
static int64_t fsh_ab_async_cap = 0;

void fsh_rt_alloc_budget_enter(fsh_alloc_budget *b, const char *name, int64_t limit) {
  b->name = name;
  b->limit = limit;
  b->current = 0;
  b->peak = 0;
  b->parent = fsh_alloc_budget_now;
  fsh_alloc_budget_now = b;
}

void fsh_rt_alloc_budget_exit(fsh_alloc_budget *b) {
  fsh_alloc_budget_now = b->parent;
  b->parent = NULL;
  fsh_ab_record_peak(b->name, b->limit, b->peak);
}

void fsh_rt_alloc_budget_resume(void *frame, const char *name, int64_t limit, int32_t state) {
  fsh_alloc_budget *b = NULL;
  pthread_mutex_lock(&fsh_ab_async_lock);
  for (int64_t i = 0; i < fsh_ab_async_count; i++) {
    if (fsh_ab_async[i].key == frame) {
      b = fsh_ab_async[i].budget;
      if (state == 0) {
        b->name = name;
        b->limit = limit;
        b->current = 0;
        b->peak = 0;
        b->parent = NULL;
      }
      break;
    }
  }
  if (!b) {
    b = fsh_xmalloc(sizeof(fsh_alloc_budget));
    b->name = name;
    b->limit = limit;
    b->current = 0;
    b->peak = 0;
    b->parent = NULL;
    if (fsh_ab_async_count == fsh_ab_async_cap) {
      int64_t cap = fsh_ab_async_cap ? fsh_ab_async_cap * 2 : 16;
      fsh_ab_async = fsh_xrealloc(fsh_ab_async, (size_t)cap * sizeof(fsh_ab_async_entry));
      fsh_ab_async_cap = cap;
    }
    fsh_ab_async[fsh_ab_async_count++] = (fsh_ab_async_entry){ frame, b };
  }
  pthread_mutex_unlock(&fsh_ab_async_lock);
  b->parent = fsh_alloc_budget_now;
  fsh_alloc_budget_now = b;
}

void fsh_rt_alloc_budget_leave(void *frame, int8_t tag) {
  fsh_alloc_budget *b = fsh_alloc_budget_now;
  if (b) {
    fsh_alloc_budget_now = b->parent;
    b->parent = NULL;
  }
  if (tag == 0) return;
  fsh_alloc_budget *done = NULL;
  pthread_mutex_lock(&fsh_ab_async_lock);
  for (int64_t i = 0; i < fsh_ab_async_count; i++) {
    if (fsh_ab_async[i].key == frame) {
      done = fsh_ab_async[i].budget;
      fsh_ab_async[i] = fsh_ab_async[--fsh_ab_async_count];
      break;
    }
  }
  pthread_mutex_unlock(&fsh_ab_async_lock);
  if (done) {
    fsh_ab_record_peak(done->name, done->limit, done->peak);
    free(done);
  }
}

void fsh_rt_alloc_budget_drop(void *frame) {
  fsh_alloc_budget *done = NULL;
  pthread_mutex_lock(&fsh_ab_async_lock);
  for (int64_t i = 0; i < fsh_ab_async_count; i++) {
    if (fsh_ab_async[i].key == frame) {
      done = fsh_ab_async[i].budget;
      fsh_ab_async[i] = fsh_ab_async[--fsh_ab_async_count];
      break;
    }
  }
  pthread_mutex_unlock(&fsh_ab_async_lock);
  if (done) {
    fsh_ab_record_peak(done->name, done->limit, done->peak);
    free(done);
  }
}

static void fsh_alloc_budget_charge(int64_t size, void *free_on_panic) {
  fsh_alloc_budget *over = NULL;
  for (fsh_alloc_budget *b = fsh_alloc_budget_now; b; b = b->parent) {
    int64_t next = 0;
    if (__builtin_add_overflow(b->current, size, &next)) next = INT64_MAX;
    b->current = next;
    if (next > b->peak) b->peak = next;
    if (!over && next > b->limit) over = b;
  }
  if (!over) return;
  if (free_on_panic) fsh_free(free_on_panic);
  fsh_ab_record_peak(over->name, over->limit, over->peak);
  const char *site = fsh_rt_frames && fsh_rt_frames->site ? fsh_rt_frames->site : NULL;
  const char *fn = fsh_rt_frames && fsh_rt_frames->name ? fsh_rt_frames->name : NULL;
  char reason[512];
  if (site && fn) {
    snprintf(
      reason,
      sizeof reason,
      "panicked at %s:\nallocation budget exceeded in '%s': %lld bytes live (limit %lld bytes) at %s (%s)\n",
      site,
      over->name,
      (long long)over->current,
      (long long)over->limit,
      fn,
      site
    );
  } else if (site) {
    snprintf(
      reason,
      sizeof reason,
      "panicked at %s:\nallocation budget exceeded in '%s': %lld bytes live (limit %lld bytes)\n",
      site,
      over->name,
      (long long)over->current,
      (long long)over->limit
    );
  } else {
    snprintf(
      reason,
      sizeof reason,
      "allocation budget exceeded in '%s': %lld bytes live (limit %lld bytes)\n",
      over->name,
      (long long)over->current,
      (long long)over->limit
    );
  }
  fsh_in_alloc_budget_panic = 1;
  fsh_alloc_budget_now = NULL;
  fsh_rt_panic(reason);
}

static void fsh_alloc_budget_uncharge(int64_t size) {
  for (fsh_alloc_budget *b = fsh_alloc_budget_now; b; b = b->parent) {
    if (b->current > size) b->current -= size;
    else b->current = 0;
  }
}

#ifdef FSH_LEAK_SITES
// A block's site: the innermost of the program's own frames, so a block std makes is charged to
// the program's call into std, and <runtime> when there is none.
static void fsh_site(fsh_block *b) {
  b->site = fsh_rt_frames ? fsh_rt_frames->site : NULL;
  b->name = fsh_rt_frames ? fsh_rt_frames->name : NULL;
}

typedef struct { const char *site; const char *name; int64_t count, bytes; } fsh_leak;

static int fsh_text_order(const char *a, const char *b) {
  return a == b ? 0 : !a ? -1 : !b ? 1 : strcmp(a, b);
}

// Sites are "file:line:col", ordered by file, then line, then column, as numbers.
static int fsh_site_order(const char *a, const char *b) {
  if (!a || !b) return fsh_text_order(a, b);
  const char *ca = strrchr(a, ':'), *cb = strrchr(b, ':');
  const char *la = ca, *lb = cb;
  while (la > a && la[-1] != ':') la--;
  while (lb > b && lb[-1] != ':') lb--;
  if (la == a || lb == b) return strcmp(a, b);
  size_t fa = la - 1 - a, fb = lb - 1 - b;
  int c = strncmp(a, b, fa < fb ? fa : fb);
  if (c || fa != fb) return c ? c : fa < fb ? -1 : 1;
  long long na = atoll(la), nb = atoll(lb);
  if (na != nb) return na < nb ? -1 : 1;
  na = atoll(ca + 1), nb = atoll(cb + 1);
  return na < nb ? -1 : na > nb;
}

static int fsh_by_site(const void *x, const void *y) {
  const fsh_leak *a = x, *b = y;
  int c = fsh_text_order(a->name, b->name);
  return c ? c : fsh_text_order(a->site, b->site);
}

#ifdef FSH_COPY_SITES
// A --copies build's count of what each place copies, a place being what fsh_site charges a block
// to: `bytes` in all, `cloned` of them into the blocks a clone makes, the rest structs stored.
typedef struct { const char *site; const char *name; int64_t count, bytes, cloned; int32_t used; } fsh_copy;
// ponytail: a fixed table, so a program with more places than this ends; grow it if one has them.
#define FSH_COPIES (1 << 20)
static fsh_copy fsh_copies[FSH_COPIES];
static int64_t fsh_copies_used = 0;
static pthread_mutex_t fsh_copies_lock = PTHREAD_MUTEX_INITIALIZER;

static int fsh_copy_by_site(const void *x, const void *y) {
  const fsh_copy *a = x, *b = y;
  int c = fsh_text_order(a->name, b->name);
  return c ? c : fsh_text_order(a->site, b->site);
}

// This place's row. Places hash by address; one whose text has two addresses has two rows, which
// the report sums.
static fsh_copy *fsh_copy_row(void) {
  static _Thread_local fsh_copy *last = NULL;
  fsh_frame *f = fsh_rt_frames;
  const char *site = f ? f->site : NULL, *name = f ? f->name : NULL;
  if (last && last->site == site && last->name == name) return last;
  uint64_t h = ((uint64_t)(uintptr_t)site * 0x9e3779b97f4a7c15ULL) ^ ((uint64_t)(uintptr_t)name * 0xc2b2ae3d27d4eb4fULL);
  h ^= h >> 32;
  pthread_mutex_lock(&fsh_copies_lock);
  fsh_copy *r;
  for (;; h++) {
    r = &fsh_copies[h & (FSH_COPIES - 1)];
    if (r->used && r->site == site && r->name == name) break;
    if (r->used) continue;
    if (++fsh_copies_used == FSH_COPIES) {
      fputs("fish: more places copy than a --copies build counts\n", stderr);
      abort();
    }
    r->site = site;
    r->name = name;
    r->used = 1;
    break;
  }
  pthread_mutex_unlock(&fsh_copies_lock);
  return last = r;
}

void fsh_rt_copied(int64_t bytes) {
  fsh_copy *r = fsh_copy_row();
  __atomic_fetch_add(&r->count, 1, __ATOMIC_RELAXED);
  __atomic_fetch_add(&r->bytes, bytes, __ATOMIC_RELAXED);
}

void fsh_rt_cloned(int64_t bytes) {
  fsh_rt_copied(bytes);
  __atomic_fetch_add(&fsh_copy_row()->cloned, bytes, __ATOMIC_RELAXED);
}
#endif

