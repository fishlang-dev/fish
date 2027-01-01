// ponytail: a fixed nesting limit keeps hostile input from overflowing the stack; make it an
// option if real data nests deeper
#define FSH_JSON_DEPTH 512

int32_t fsh_rt_stack_short(void);

// An error's message, which every union it fails notes: a count of who holds it, then its text.
static char *fsh_json_message(int64_t size) {
  int64_t *block = fsh_rt_alloc(sizeof(int64_t) + size);
  *block = 1;
  return (char *)(block + 1);
}

static char *fsh_json_said(char *message) {
  ((int64_t *)message)[-1]++;
  return message;
}

static void fsh_json_unsaid(char *message) {
  if (message && --((int64_t *)message)[-1] == 0) fsh_rt_free((int64_t *)message - 1);
}

typedef struct fsh_json_issue {
  char *path;
  char *expected;
  char *message;
} fsh_json_issue;

static _Thread_local int64_t fsh_json_tls_limit = 0;
static _Thread_local fsh_json_issue *fsh_json_tls_issues = NULL;
static _Thread_local int64_t fsh_json_tls_count = 0;
static _Thread_local int32_t fsh_json_tls_truncated = 0;

static char *fsh_json_dup(const char *s, int64_t n) {
  char *out = fsh_rt_alloc(n + 1);
  if (n > 0) memcpy(out, s, (size_t)n);
  out[n] = '\0';
  return out;
}

static void fsh_json_free_issues(fsh_json_issue *issues, int64_t count) {
  if (!issues) return;
  for (int64_t i = 0; i < count; i++) {
    fsh_rt_free(issues[i].path);
    fsh_rt_free(issues[i].expected);
    fsh_rt_free(issues[i].message);
  }
  fsh_rt_free(issues);
}

static void fsh_json_strip_path(
    const char *path, int64_t len, const char **out_ptr, int64_t *out_len) {
  if (len <= 0) {
    *out_ptr = "";
    *out_len = 0;
  } else if (len == 1 && path[0] == '$') {
    *out_ptr = "";
    *out_len = 0;
  } else if (len >= 2 && path[0] == '$' && path[1] == '.') {
    *out_ptr = path + 2;
    *out_len = len - 2;
  } else if (len >= 2 && path[0] == '$' && path[1] == '[') {
    *out_ptr = path + 1;
    *out_len = len - 1;
  } else {
    *out_ptr = path;
    *out_len = len;
  }
}

static void fsh_json_record_issue(
    fsh_json_in *r,
    const char *path,
    int64_t path_len,
    const char *expected,
    const char *message) {
  if (r->collect_limit <= 0 || r->spent) return;
  if (r->issue_count >= r->collect_limit) {
    r->truncated = 1;
    return;
  }
  if (r->issue_count >= r->issue_cap) {
    int64_t next = r->issue_cap ? r->issue_cap * 2 : 8;
    fsh_json_issue *grown = fsh_rt_alloc(next * (int64_t)sizeof(fsh_json_issue));
    if (r->issues) {
      memcpy(grown, r->issues, (size_t)r->issue_count * sizeof(fsh_json_issue));
      fsh_rt_free(r->issues);
    }
    r->issues = grown;
    r->issue_cap = next;
  }
  r->issues[r->issue_count].path = fsh_json_dup(path, path_len);
  r->issues[r->issue_count].expected = fsh_json_dup(expected, (int64_t)strlen(expected));
  r->issues[r->issue_count].message = fsh_json_dup(message, (int64_t)strlen(message));
  r->issue_count++;
}

static void fsh_json_record_field_issue(
    fsh_json_in *r,
    const char *field,
    int64_t field_len,
    const char *expected,
    const char *message) {
  const char *parent = "";
  int64_t parent_len = 0;
  fsh_json_strip_path(r->path, r->path_length, &parent, &parent_len);
  if (parent_len == 0) {
    fsh_json_record_issue(r, field, field_len, expected, message);
    return;
  }
  int64_t full_len = parent_len + 1 + field_len;
  char *full = fsh_rt_alloc(full_len + 1);
  memcpy(full, parent, (size_t)parent_len);
  full[parent_len] = '.';
  memcpy(full + parent_len + 1, field, (size_t)field_len);
  full[full_len] = '\0';
  fsh_json_record_issue(r, full, full_len, expected, message);
  fsh_rt_free(full);
}

void fsh_rt_json_collect_begin(int64_t limit) {
  fsh_json_free_issues(fsh_json_tls_issues, fsh_json_tls_count);
  fsh_json_tls_issues = NULL;
  fsh_json_tls_count = 0;
  fsh_json_tls_truncated = 0;
  fsh_json_tls_limit = limit > 0 ? limit : 0;
}

void fsh_rt_json_collect_clear(void) {
  fsh_json_free_issues(fsh_json_tls_issues, fsh_json_tls_count);
  fsh_json_tls_issues = NULL;
  fsh_json_tls_count = 0;
  fsh_json_tls_truncated = 0;
  fsh_json_tls_limit = 0;
}

int64_t fsh_rt_json_collect_count(void) {
  return fsh_json_tls_count;
}

int32_t fsh_rt_json_collect_truncated(void) {
  return fsh_json_tls_truncated;
}

const char *fsh_rt_json_collect_path(int64_t i) {
  if (i < 0 || i >= fsh_json_tls_count || !fsh_json_tls_issues) return "";
  return fsh_json_tls_issues[i].path;
}

const char *fsh_rt_json_collect_expected(int64_t i) {
  if (i < 0 || i >= fsh_json_tls_count || !fsh_json_tls_issues) return "";
  return fsh_json_tls_issues[i].expected;
}

const char *fsh_rt_json_collect_message(int64_t i) {
  if (i < 0 || i >= fsh_json_tls_count || !fsh_json_tls_issues) return "";
  return fsh_json_tls_issues[i].message;
}

void fsh_rt_json_collect_push(
    const char *path, const char *expected, const char *message, int64_t limit) {
  if (limit <= 0) return;
  if (fsh_json_tls_count >= limit) {
    fsh_json_tls_truncated = 1;
    return;
  }
  fsh_json_issue *grown =
      fsh_rt_alloc((fsh_json_tls_count + 1) * (int64_t)sizeof(fsh_json_issue));
  if (fsh_json_tls_issues) {
    memcpy(grown, fsh_json_tls_issues,
           (size_t)fsh_json_tls_count * sizeof(fsh_json_issue));
    fsh_rt_free(fsh_json_tls_issues);
  }
  fsh_json_tls_issues = grown;
  fsh_json_tls_issues[fsh_json_tls_count].path =
      fsh_json_dup(path, (int64_t)strlen(path));
  fsh_json_tls_issues[fsh_json_tls_count].expected =
      fsh_json_dup(expected, (int64_t)strlen(expected));
  fsh_json_tls_issues[fsh_json_tls_count].message =
      fsh_json_dup(message, (int64_t)strlen(message));
  fsh_json_tls_count++;
}

int32_t fsh_rt_json_collecting(fsh_json_in *r) {
  return r->collect_limit > 0 && !r->quiet && r->unions == 0 && !r->spent &&
         !r->truncated && !r->syntax_err;
}

int64_t fsh_rt_json_pos(fsh_json_in *r) {
  return r->at;
}

int32_t fsh_rt_json_peek(fsh_json_in *r);
int32_t fsh_rt_json_skip(fsh_json_in *r);

int32_t fsh_rt_json_recover(fsh_json_in *r, int64_t start_at, int32_t close_delim) {
  if (r->syntax_err || r->spent || r->truncated) return 0;
  int32_t c = fsh_rt_json_peek(r);
  if (r->at > start_at && (c == ',' || c == close_delim)) return 1;
  r->at = start_at;
  r->quiet++;
  int32_t ok = fsh_rt_json_skip(r);
  r->quiet--;
  return ok;
}

fsh_json_in *fsh_rt_json_in(fsh_str *s) {
  fsh_json_in *r = fsh_rt_alloc(sizeof(fsh_json_in));
  // A small string's view ends with this call, so the reader keeps its own copy of the bytes.
  FSH_OPEN(s);
  if (s == &s_view.s) memcpy(r->small, s_view.own, sizeof r->small);
  r->p = s == &s_view.s ? (const unsigned char *)r->small : (const unsigned char *)s->bytes;
  r->src = s == &s_view.s ? NULL : s;
  r->n = s->length;
  r->exact = fsh_json_exactly();
  r->at = 0;
  r->depth = 0;
  r->path_room = 64;
  r->path = fsh_rt_alloc(r->path_room);
  r->path[0] = '$';
  r->path_length = 1;
  r->error = NULL;
  r->error_at = -1;
  r->lost = 0;
  r->weak = r->settled = r->forgot = r->quiet = r->unions = r->retried = r->dry = r->spent = 0;
  r->notes = NULL;
  r->noted = r->note_slots = 0;
  r->indices = NULL;
  r->collect_limit = fsh_json_tls_limit;
  fsh_json_tls_limit = 0;
  r->issues = NULL;
  r->issue_count = r->issue_cap = 0;
  r->truncated = 0;
  r->syntax_err = 0;
  return r;
}

// What was learned at a place in the text, so that reading it again costs nothing more: with no
// union, where the array or object starting there ends and how many values are in it; with a union,
// the member that reads there, where its value ends and what it lost, or that none does, with the
// error once it has been made. A union is known by its description's address, each having its own.
typedef struct fsh_json_note {
  int64_t at;
  const char *of;
  int64_t value, end, lost;
} fsh_json_note;

// A union's note is twice the member's index and one, FSH_JSON_NONE, or the address of one of these.
#define FSH_JSON_NONE 2
// A value's note with no union: found by its brackets alone, read as valid JSON, or no JSON, `end`
// being where it stops being it, or where it nests too deep.
enum { FSH_JSON_SEEN = 1, FSH_JSON_VALID = 3, FSH_JSON_BROKEN = 5, FSH_JSON_DEEP = 7 };
typedef struct {
  char *error;
  int64_t error_at;
  int32_t weak, settled, forgot;
} fsh_json_failure;

static fsh_json_note *fsh_json_noted(fsh_json_in *r, int64_t at, const char *of) {
  uint64_t i = fsh_sip_end(fsh_sip_word(fsh_sip_word(fsh_sip_start(), (uint64_t)at), (uint64_t)(uintptr_t)of)) & (r->note_slots - 1);
  while (r->notes[i].value && (r->notes[i].at != at || r->notes[i].of != of)) i = (i + 1) & (r->note_slots - 1);
  return &r->notes[i];
}

static fsh_json_note fsh_json_known(fsh_json_in *r, int64_t at, const char *of) {
  return r->noted ? *fsh_json_noted(r, at, of) : (fsh_json_note){0};
}

static fsh_json_note *fsh_json_note_down(fsh_json_in *r, int64_t at, const char *of, int64_t value, int64_t end) {
  if (r->noted * 2 >= r->note_slots) {
    fsh_json_note *old = r->notes;
    int64_t slots = r->note_slots;
    r->note_slots = slots ? slots * 2 : 16;
    r->notes = fsh_rt_alloc(r->note_slots * sizeof(fsh_json_note));
    memset(r->notes, 0, r->note_slots * sizeof(fsh_json_note));
    for (int64_t i = 0; i < slots; i++) if (old[i].value) *fsh_json_noted(r, old[i].at, old[i].of) = old[i];
    fsh_rt_free(old);
  }
  fsh_json_note *n = fsh_json_noted(r, at, of);
  if (!n->value) r->noted++;
  *n = (fsh_json_note){at, of, value, end, 0};
  return n;
}

static void fsh_json_free_indices(struct fsh_json_index *idx);

// The error's message, or NULL when there was none, with the reader freed.
fsh_str *fsh_rt_json_close(fsh_json_in *r) {
  fsh_str *message = r->error ? fsh_str_of(r->error, strlen(r->error)) : NULL;
  for (int64_t i = 0; i < r->note_slots; i++) {
    fsh_json_note *n = &r->notes[i];
    if (!n->of || n->value == FSH_JSON_NONE || n->value & 1) continue;
    fsh_json_failure *f = (fsh_json_failure *)(intptr_t)n->value;
    fsh_json_unsaid(f->error);
    fsh_rt_free(f);
  }
  fsh_rt_free(r->notes);
  fsh_json_free_indices(r->indices);
  if (r->collect_limit > 0) {
    fsh_json_free_issues(fsh_json_tls_issues, fsh_json_tls_count);
    fsh_json_tls_issues = r->issues;
    fsh_json_tls_count = r->issue_count;
    fsh_json_tls_truncated = r->truncated;
  } else {
    fsh_json_free_issues(r->issues, r->issue_count);
  }
  fsh_json_unsaid(r->error);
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
static void fsh_json_forget(fsh_json_in *r) {
  fsh_json_unsaid(r->error);
  r->error = NULL;
  r->error_at = -1;
  r->weak = r->settled = 0;
  r->forgot = 1;
}

// Keeps an error made at the reading position, unless one from further on is kept. A weak
// error, a value of another kind than wanted, gives way to another at the same place.
static int32_t fsh_json_kept(fsh_json_in *r, char *message, int32_t weak) {
  if (!r->spent && (!r->error || r->at > r->error_at || (r->at == r->error_at && r->weak && !weak))) {
    fsh_json_unsaid(r->error);
    r->error = message;
    r->error_at = r->at;
    r->weak = weak;
    r->settled = 0;
  } else fsh_json_unsaid(message);
  return 0;
}

static int32_t fsh_json_error(fsh_json_in *r, char *message) {
  return fsh_json_kept(r, message, 0);
}

// Text that isn't JSON, in JavaScript's words.
static int32_t fsh_json_syntax(fsh_json_in *r) {
  if (r->quiet) return 0;
  r->syntax_err = 1;
  char *message = fsh_json_message(96);
  if (r->at >= r->n) snprintf(message, 96, "Unexpected end of JSON input");
  else {
    unsigned char c = r->p[r->at];
    int64_t width = c < 0x80 ? 1 : c < 0xE0 ? 2 : c < 0xF0 ? 3 : 4;
    if (r->at + width > r->n) width = r->n - r->at;
    snprintf(message, 96, "Unexpected token %.*s in JSON at position %lld", (int)width, (const char *)r->p + r->at, (long long)r->at);
  }
  if (r->collect_limit > 0 && r->unions == 0) {
    const char *p = "";
    int64_t plen = 0;
    fsh_json_strip_path(r->path, r->path_length, &p, &plen);
    fsh_json_record_issue(r, p, plen, "valid JSON", message);
  }
  return fsh_json_error(r, message);
}

static int32_t fsh_json_expected(fsh_json_in *r, const char *what, int32_t weak) {
  if (r->quiet) return 0;
  int64_t size = strlen(what) + r->path_length + 16;
  char *message = fsh_json_message(size);
  snprintf(message, size, "expected %s at %.*s", what, (int)r->path_length, r->path);
  if (r->collect_limit > 0 && r->unions == 0) {
    const char *p = "";
    int64_t plen = 0;
    fsh_json_strip_path(r->path, r->path_length, &p, &plen);
    fsh_json_record_issue(r, p, plen, what, message);
  }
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

int32_t fsh_rt_json_missing_as(fsh_json_in *r, const char *name, const char *expected) {
  if (r->quiet) return 0;
  int64_t size = strlen(name) + r->path_length + 24;
  char *message = fsh_json_message(size);
  snprintf(message, size, "missing field '%s' at %.*s", name, (int)r->path_length, r->path);
  if (r->collect_limit > 0 && r->unions == 0) {
    fsh_json_record_field_issue(r, name, (int64_t)strlen(name), expected, message);
  }
  return fsh_json_error(r, message);
}

int32_t fsh_rt_json_missing(fsh_json_in *r, const char *name) {
  return fsh_rt_json_missing_as(r, name, "value");
}

static unsigned char fsh_json_ascii_lower(unsigned char c) {
  return (c >= 'A' && c <= 'Z') ? (unsigned char)(c + ('a' - 'A')) : c;
}

static int64_t fsh_json_edit_distance(
    const char *a, int64_t an, const char *b, int64_t bn, int64_t limit) {
  int64_t diff = an > bn ? an - bn : bn - an;
  if (diff > limit) return limit + 1;
  if (an == bn) {
    int same_ci = 1;
    for (int64_t i = 0; i < an; i++) {
      if (fsh_json_ascii_lower((unsigned char)a[i]) !=
          fsh_json_ascii_lower((unsigned char)b[i])) {
        same_ci = 0;
        break;
      }
    }
    if (same_ci) return 1;
  }
  if (bn > 128) return limit + 1;
  int64_t prev2[129];
  int64_t prev[129];
  int64_t curr[129];
  for (int64_t j = 0; j <= bn; j++) {
    prev[j] = j;
    prev2[j] = 0;
  }
  for (int64_t i = 1; i <= an; i++) {
    curr[0] = i;
    int64_t row_min = i;
    for (int64_t j = 1; j <= bn; j++) {
      int64_t cost = (a[i - 1] == b[j - 1]) ? 0 : 1;
      int64_t d = prev[j] + 1;
      if (curr[j - 1] + 1 < d) d = curr[j - 1] + 1;
      if (prev[j - 1] + cost < d) d = prev[j - 1] + cost;
      if (i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1]) {
        if (prev2[j - 2] + 1 < d) d = prev2[j - 2] + 1;
      }
      curr[j] = d;
      if (d < row_min) row_min = d;
    }
    if (row_min > limit) return limit + 1;
    for (int64_t j = 0; j <= bn; j++) {
      prev2[j] = prev[j];
      prev[j] = curr[j];
    }
  }
  return prev[bn];
}

int32_t fsh_rt_json_unexpected(
    fsh_json_in *r, fsh_str *key, const char *names, int64_t count) {
  if (r->quiet) return 0;
  FSH_OPEN(key);
  const char *best = NULL;
  int64_t best_dist = 3;
  const char *p = names;
  for (int64_t i = 0; i < count; i++) {
    int64_t n = (int64_t)strlen(p);
    int64_t max_len = key->length > n ? key->length : n;
    int64_t limit = max_len <= 1 ? 0 : (max_len <= 3 ? 1 : 2);
    if (limit > 0 && best_dist - 1 < limit) limit = best_dist - 1;
    if (limit > 0 || (key->length == 1 && n == 1)) {
      int64_t check_limit = limit > 0 ? limit : 1;
      int64_t d = fsh_json_edit_distance(key->bytes, key->length, p, n, check_limit);
      if (max_len == 1 && fsh_json_ascii_lower((unsigned char)key->bytes[0]) !=
                              fsh_json_ascii_lower((unsigned char)p[0]))
        d = check_limit + 1;
      if (d <= check_limit && d < best_dist) {
        best_dist = d;
        best = p;
      }
    }
    p += n + 1;
  }
  int64_t extra = best ? (int64_t)strlen(best) + 24 : 0;
  int64_t size = key->length + r->path_length + extra + 32;
  char *message = fsh_json_message(size);
  if (best) {
    snprintf(message, (size_t)size,
             "unexpected field '%.*s' at %.*s; did you mean '%s'?",
             (int)key->length, key->bytes,
             (int)r->path_length, r->path, best);
  } else {
    snprintf(message, (size_t)size,
             "unexpected field '%.*s' at %.*s",
             (int)key->length, key->bytes,
             (int)r->path_length, r->path);
  }
  if (r->collect_limit > 0 && r->unions == 0) {
    fsh_json_record_field_issue(r, key->bytes, key->length, "known field", message);
  }
  return fsh_json_error(r, message);
}

// Sixteen bytes at a time where the target has vectors (NEON on ARM64, SSE2 on x86-64), with a
// bit per byte to find the first that matters; a byte at a time on the rest and at the tail.
#if defined(__aarch64__) || defined(__arm64__)
#include <arm_neon.h>
#define FSH_JSON_SIMD 1
typedef uint8x16_t fsh_json_v;
static fsh_json_v fsh_json_load(const unsigned char *p) { return vld1q_u8(p); }
static fsh_json_v fsh_json_eq(fsh_json_v x, unsigned char c) { return vceqq_u8(x, vdupq_n_u8(c)); }
static fsh_json_v fsh_json_below(fsh_json_v x, unsigned char c) { return vcltq_u8(x, vdupq_n_u8(c)); }
static fsh_json_v fsh_json_or(fsh_json_v a, fsh_json_v b) { return vorrq_u8(a, b); }
static fsh_json_v fsh_json_not(fsh_json_v m) { return vmvnq_u8(m); }
// Four bits per byte from a narrowing shift, so the first match is the trailing zeros over four.
static int64_t fsh_json_first(fsh_json_v m) {
  uint64_t bits = vget_lane_u64(vreinterpret_u64_u8(vshrn_n_u16(vreinterpretq_u16_u8(m), 4)), 0);
  return bits ? __builtin_ctzll(bits) >> 2 : 16;
}
#elif defined(__SSE2__)
#include <emmintrin.h>
#define FSH_JSON_SIMD 1
typedef __m128i fsh_json_v;
static fsh_json_v fsh_json_load(const unsigned char *p) { return _mm_loadu_si128((const __m128i *)p); }
static fsh_json_v fsh_json_eq(fsh_json_v x, unsigned char c) { return _mm_cmpeq_epi8(x, _mm_set1_epi8((char)c)); }
// Unsigned x < c as min(x, c - 1) == x, as SSE2 compares only signed bytes.
static fsh_json_v fsh_json_below(fsh_json_v x, unsigned char c) { return _mm_cmpeq_epi8(_mm_min_epu8(x, _mm_set1_epi8((char)(c - 1))), x); }
static fsh_json_v fsh_json_or(fsh_json_v a, fsh_json_v b) { return _mm_or_si128(a, b); }
static fsh_json_v fsh_json_not(fsh_json_v m) { return _mm_xor_si128(m, _mm_set1_epi8(-1)); }
static int64_t fsh_json_first(fsh_json_v m) {
  int bits = _mm_movemask_epi8(m);
  return bits ? __builtin_ctz(bits) : 16;
}
#endif

// Where a string's plain bytes end from i: a quote, a backslash or a control character, else n.
static int64_t fsh_json_plain(const unsigned char *p, int64_t i, int64_t n) {
#ifdef FSH_JSON_SIMD
  for (; i + 16 <= n; i += 16) {
    fsh_json_v x = fsh_json_load(p + i);
    int64_t k = fsh_json_first(fsh_json_or(fsh_json_or(fsh_json_eq(x, '"'), fsh_json_eq(x, '\\')), fsh_json_below(x, 0x20)));
    if (k < 16) return i + k;
  }
#endif
  while (i < n && p[i] != '"' && p[i] != '\\' && p[i] >= 0x20) i++;
  return i;
}

static int fsh_json_blank(unsigned char c) {
  return c == ' ' || c == '\t' || c == '\n' || c == '\r';
}

static void fsh_json_space(fsh_json_in *r) {
  // Compact JSON has no white space between tokens, so one byte settles most calls.
  if (r->at >= r->n || !fsh_json_blank(r->p[r->at])) return;
  r->at++;
#ifdef FSH_JSON_SIMD
  for (; r->at + 16 <= r->n; r->at += 16) {
    fsh_json_v x = fsh_json_load(r->p + r->at);
    fsh_json_v blank = fsh_json_or(fsh_json_or(fsh_json_eq(x, ' '), fsh_json_eq(x, '\t')), fsh_json_or(fsh_json_eq(x, '\n'), fsh_json_eq(x, '\r')));
    int64_t k = fsh_json_first(fsh_json_not(blank));
    if (k < 16) {
      r->at += k;
      return;
    }
  }
#endif
  while (r->at < r->n && fsh_json_blank(r->p[r->at])) r->at++;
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
static void fsh_json_settle(fsh_json_in *r, const char *what) {
  if (!r->error || !r->weak || r->error_at != r->at) return;
  fsh_json_unsaid(r->error);
  r->error = NULL;
  fsh_json_expected(r, what, 1);
  r->settled = 1;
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

// What reading a value can lose: each value of a key nothing reads, or digits of a number, and,
// counting less than any of those, a field the value holds beside those the text has, or an empty one it leaves out.
#define FSH_JSON_LOST ((int64_t)1 << 32)

// An integer of the given width: written whole, or as a whole number a double holds exactly,
// as JavaScript would read it.
int32_t fsh_rt_json_int(fsh_json_in *r, __int128 *out, int32_t bits, int32_t is_signed, const char *what) {
  int32_t c = fsh_rt_json_peek(r);
  if (c != '-' && !(c >= '0' && c <= '9')) return fsh_json_wrong(r, what);
  int whole;
  // Every way to a length of 0 sets bad, past the analyzer's reach.
  int64_t bad = r->at, length = fsh_json_number(r, &whole, &bad);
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
    if (r->quiet) return 0;
    int64_t size = strlen(what) + r->path_length + length + 32;
    char *message = fsh_json_message(size);
    snprintf(message, size, "%.*s doesn't fit %s at %.*s", (int)length, (const char *)p, what, (int)r->path_length, r->path);
    return fsh_json_error(r, message);
  }
  *out = negative ? (__int128)(0 - magnitude) : (__int128)magnitude;
  if (r->retried && r->exact && (!whole || (negative && magnitude == 0))) r->lost += FSH_JSON_LOST;
  r->at += length;
  return 1;
}

// Whether a number is written as no value of its type is: an f64 only where a wider integer might
// hold it, and an f32 with digits it doesn't keep.
static int fsh_json_rounded(double x, const char *what, const unsigned char *p, int64_t length, int whole) {
  char out[400];
  if (what[1] == '3') return isfinite(x) && fsh_js_strtod((const unsigned char *)out, strlen(fsh_rt_format_f32((float)x, out))) != x;
  if (!whole || fabs(x) < 9007199254740992.0) return 0;
  fsh_format(x, 0, out);
  return (int64_t)strlen(out) != length || memcmp(out, p, length) != 0;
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
  if (r->exact && length == 5 && memcmp(r->p + r->at, "2e999", 5) == 0) *out = NAN;
  else *out = fsh_js_strtod(r->p + r->at, length);
  int neg_zero = length == 2 && r->p[r->at] == '-' && r->p[r->at + 1] == '0';
  if (r->retried && ((r->exact && whole && !neg_zero) || fsh_json_rounded(*out, what, r->p + r->at, length, whole))) r->lost += FSH_JSON_LOST;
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
  int64_t end = r->at + 1, control = -1;
  int escaped = 0;
  for (;;) {
    end = fsh_json_plain(r->p, end, r->n);
    if (end >= r->n || r->p[end] == '"') break;
    if (r->p[end] == '\\') {
      escaped = 1;
      end++;
    } else if (control < 0) control = end;
    end++;
  }
  // With no escape the string is its raw bytes, shared with the input rather than copied.
  if (!escaped && end < r->n && r->src) {
    if (control >= 0) {
      r->at = control;
      return fsh_json_syntax(r);
    }
    *out = fsh_share(r->src, r->at + 1, end);
    r->at = end + 1;
    return 1;
  }
  char *bytes = fsh_rt_alloc((end < r->n ? end : r->n) - r->at + 1);
  int64_t length = 0, i = r->at + 1;
  for (;;) {
    int64_t plain = fsh_json_plain(r->p, i, r->n);
    memcpy(bytes + length, r->p + i, plain - i);
    length += plain - i;
    i = plain;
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
    if (r->quiet) return 0;
    char *message = fsh_json_message(64);
    snprintf(message, 64, "JSON nested more than %d deep at position %lld", FSH_JSON_DEPTH, (long long)r->at);
    return fsh_json_error(r, message);
  }
  // A level of a type with many fields can take far more stack than the limit above allows for. A
  // union's smaller member might still fit and drop what the larger one holds, so reading ends here.
  if (fsh_rt_stack_short()) {
    if (r->spent) return 0;
    fsh_json_unsaid(r->error);
    r->error = fsh_json_message(80);
    snprintf(r->error, 80, "JSON nested too deep for the stack at position %lld", (long long)r->at);
    r->spent = 1;
    return 0;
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

// An array or object shorter than this is looked through again rather than noted.
#define FSH_JSON_SHORT 64

// Whether what is read now may be read again, so that noting it is worth its cost.
static int fsh_json_rereads(fsh_json_in *r) {
  return r->dry || (r->retried && !r->quiet);
}

// Passes over a value of any kind, adding to `values` how many it is, those in it included, or
// making it negative where the text nests too deep.
static int32_t fsh_json_skip(fsh_json_in *r, int64_t *values) {
  int32_t c = fsh_rt_json_peek(r);
  ++*values;
  if (c == '"') {
    // Set though a failed read leaves it unread, as the analyzer can't see failing always gives 0.
    fsh_str *s = NULL;
    if (!fsh_rt_json_text(r, &s, "a string")) return 0;
    fsh_rt_str_release(s);
    return 1;
  }
  if (c == '{' || c == '[') {
    int32_t close = c == '{' ? '}' : ']';
    int64_t start = r->at, in = 0;
    fsh_json_note known = fsh_json_known(r, start, NULL);
    if (known.value > FSH_JSON_SEEN) {
      r->at = known.end;
      *values += known.lost;
      if (known.value == FSH_JSON_VALID) return 1;
      if (known.value == FSH_JSON_BROKEN) return fsh_json_syntax(r);
      r->depth = FSH_JSON_DEPTH;
      *values = INT64_MIN;
      return fsh_rt_json_open(r, r->p[r->at], "a value");
    }
    int64_t deep = r->depth >= FSH_JSON_DEPTH;
    int32_t more = 1, ok = fsh_rt_json_open(r, c, "a value");
    if (deep) *values = INT64_MIN;
    if (!ok) return 0;
    for (int32_t first = 1; ok; first = 0) {
      more = fsh_rt_json_more(r, close, first);
      if (more <= 0) break;
      if (c == '{') {
        fsh_str *key = NULL;
        ok = fsh_rt_json_key(r, &key);
        if (ok) fsh_rt_str_release(key);
      }
      if (ok) ok = fsh_json_skip(r, &in);
    }
    ok = ok && more == 0;
    if (in < 0) *values = INT64_MIN;
    else *values += in;
    if (!r->spent && r->at - start >= FSH_JSON_SHORT && fsh_json_rereads(r))
      fsh_json_note_down(r, start, NULL, ok ? FSH_JSON_VALID : in < 0 ? FSH_JSON_DEEP : FSH_JSON_BROKEN, r->at)->lost = ok ? in : 0;
    return ok;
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

// Passes over the value of a key nothing reads, which loses every value in it: a member that reads
// more of the text is never passed over for one that drops it whole.
int32_t fsh_rt_json_skip(fsh_json_in *r) {
  int64_t values = 0;
  if (!fsh_json_skip(r, &values)) return 0;
  r->lost += FSH_JSON_LOST * values;
  return 1;
}

// A field the text doesn't have that its value would be written with, or, with `absent` 0, one about
// to be read that its value is written without when it is null.
void fsh_rt_json_empty(fsh_json_in *r, int32_t absent) {
  if (absent || fsh_rt_json_peek(r) == 'n') r->lost++;
}

// The kinds of value a byte can start, a bit each, as Rendering's jsonStarts in the compiler
// gives them.
enum { FSH_JSON_OBJECT = 1, FSH_JSON_ARRAY = 2, FSH_JSON_STRING = 4, FSH_JSON_NUMBER = 8, FSH_JSON_BOOL = 16, FSH_JSON_NULL = 32 };

static int32_t fsh_json_kind(int32_t c) {
  if (c == '-' || (c >= '0' && c <= '9')) return FSH_JSON_NUMBER;
  return c == '{' ? FSH_JSON_OBJECT : c == '[' ? FSH_JSON_ARRAY : c == '"' ? FSH_JSON_STRING : c == 't' || c == 'f' ? FSH_JSON_BOOL : c == 'n' ? FSH_JSON_NULL : 0;
}

// Where the string starting at i ends, past its quote; past the text's end when nothing closes it.
static int64_t fsh_json_past_string(fsh_json_in *r, int64_t i) {
  for (i = fsh_json_plain(r->p, i + 1, r->n); i < r->n && r->p[i] != '"'; i = fsh_json_plain(r->p, i, r->n)) i += r->p[i] == '\\' ? 2 : 1;
  return i + 1;
}

// How many of an array's or object's values its opening bracket at i tells of: one where it has any,
// each of the others being told of by a comma.
static int64_t fsh_json_any(fsh_json_in *r, int64_t i) {
  unsigned char close = r->p[i] == '{' ? '}' : ']';
  for (i++; i < r->n && fsh_json_blank(r->p[i]);) i++;
  return i < r->n && r->p[i] != close;
}

// Where the value starting at i ends, with how many values it is, those in it included. It need only
// be right for valid JSON: any member fails on text that isn't, whatever is made of it here. Where
// arrays and objects end is noted, so looking through a value and then through each value inside it
// reads the text once.
static int64_t fsh_json_past(fsh_json_in *r, int64_t i, int64_t *values) {
  *values = 1;
  if (i >= r->n) return i;
  if (r->p[i] == '"') return fsh_json_past_string(r, i);
  if (r->p[i] != '{' && r->p[i] != '[') {
    while (i < r->n && r->p[i] != ',' && r->p[i] != '}' && r->p[i] != ']' && !fsh_json_blank(r->p[i])) i++;
    return i;
  }
  fsh_json_note known = fsh_json_known(r, i, NULL);
  if (known.value) {
    *values += known.lost;
    return known.end;
  }
  int64_t starts[FSH_JSON_DEPTH], in[FSH_JSON_DEPTH];
  int32_t open = 1;
  in[0] = fsh_json_any(r, i);
  starts[0] = i++;
  while (i < r->n) {
    unsigned char c = r->p[i];
    if (c == '"') {
      i = fsh_json_past_string(r, i);
      continue;
    }
    if (c == ',') in[open - 1]++;
    if (c == '{' || c == '[') {
      if (open == FSH_JSON_DEPTH) break;
      in[open] = fsh_json_any(r, i);
      starts[open++] = i;
    }
    i++;
    if (c == '}' || c == ']') {
      open--;
      if (i - starts[open] >= FSH_JSON_SHORT) fsh_json_note_down(r, starts[open], NULL, FSH_JSON_SEEN, i)->lost = in[open];
      if (open == 0) {
        *values += in[0];
        return i;
      }
      in[open - 1] += in[open];
    }
  }
  while (open > 0) fsh_json_note_down(r, starts[--open], NULL, FSH_JSON_SEEN, r->n);
  return r->n;
}

// A union being read, in a slot of the reading function's: `start` is where its value starts, past
// the white space `mark` is before, and `cost` the least each member can lose, or -1 when it can't be
// the one.
// `best` is the member that read and lost the least of the text, `least`, its value ending at `end`;
// `before` is what was lost before the union. Once `settled_on`, the next member read is the one.
typedef struct {
  int64_t mark[3], start;
  char *error;
  int64_t error_at;
  int32_t weak, settled, forgot;
  int32_t members, member, left;
  int32_t loud, dry, retried, best, settled_on;
  int64_t before, least, end;
  int64_t cost[];
} fsh_json_union;
_Static_assert(sizeof(fsh_json_union) == 120, "Rendering.readMember reserves this many bytes and 8 for each member");

// A union's description, as Rendering.unionParts in the compiler writes it: how many members, then
// for each the kinds it starts with, the bytes its fields take, and its fields: how many, then for
// each the kinds it starts with, with FSH_JSON_NEEDED when it can't be left out, how many literals
// it must be one of, 0 for any value, its name, and each literal's kind and text.
#define FSH_JSON_NEEDED 64
#define FSH_JSON_OMIT 128
#define FSH_JSON_ABSENT 256

static int64_t fsh_json_count(const char **d) {
  int64_t n = 0;
  for (int shift = 0;; shift += 6) {
    char c = *(*d)++;
    n |= (int64_t)(c & 63) << shift;
    if (!(c & 64)) return n;
  }
}

// The kinds a member starts with, its fields passed over.
static int32_t fsh_json_kinds(const char **d) {
  int32_t kinds = fsh_json_count(d);
  int64_t size = fsh_json_count(d);
  *d += size;
  return kinds;
}

// Whether the described text comes next, passed over either way.
static int fsh_json_named(const char **d, const char *text, int64_t length) {
  int64_t n = fsh_json_count(d);
  const char *name = *d;
  *d += n;
  return n == length && memcmp(name, text, n) == 0;
}

// The text of the string at i, decoded in a block of its own when it has escapes; NULL for one
// that isn't JSON.
static const char *fsh_json_string(fsh_json_in *r, int64_t i, int64_t end, int64_t *length, char **block) {
  *block = NULL;
  if (end > r->n) return NULL;
  *length = end - i - 2;
  if (!memchr(r->p + i, '\\', end - i)) return (const char *)r->p + i + 1;
  fsh_str *read = NULL;
  r->at = i;
  if (!fsh_rt_json_text(r, &read, "string")) return NULL;
  fsh_str *s = read;
  FSH_OPEN(s);
  *length = s->length;
  *block = fsh_rt_alloc(s->length + 1);
  memcpy(*block, s->bytes, s->length);
  fsh_rt_str_release(read);
  return *block;
}

// Whether the value at i, of a kind a field may start with, is one of the field's literals, which d
// is moved past.
static int fsh_json_literal(fsh_json_in *r, const char **d, int64_t literals, int64_t i, int32_t kind) {
  char number[24], *block = NULL;
  const char *text = NULL;
  int64_t length = 0;
  __int128 whole = 0;
  r->at = i;
  if (kind == FSH_JSON_NULL) text = "null", length = 4;
  else if (kind == FSH_JSON_BOOL) text = r->p[i] == 't' ? "true" : "false", length = r->p[i] == 't' ? 4 : 5;
  else if (kind == FSH_JSON_STRING) text = fsh_json_string(r, i, fsh_json_past_string(r, i), &length, &block);
  else if (fsh_rt_json_int(r, &whole, 64, 1, "i64")) text = number, length = snprintf(number, sizeof number, "%lld", (long long)whole);
  int found = 0;
  for (int64_t l = 0; l < literals; l++) {
    int32_t of = fsh_json_count(d);
    if (fsh_json_named(d, text ? text : "", length) && text && of == kind) found = 1;
  }
  fsh_rt_free(block);
  return found;
}

static void fsh_json_rule_out(fsh_json_union *u, int64_t m) {
  u->cost[m] = -1;
  u->left--;
}

typedef struct {
  int32_t member;
  int32_t flags;
  int8_t req_bit;
  int8_t opt_bit;
  int32_t literals;
  const char *lit_ptr;
  int32_t next;
} fsh_json_field_entry;

typedef struct {
  const char *name;
  int64_t len;
  uint64_t hash;
  int32_t head;
} fsh_json_key_slot;

typedef struct fsh_json_index {
  const char *of;
  int64_t members;
  uint8_t *has_fields;
  uint64_t *req_mask;
  uint64_t *absent_mask;
  fsh_json_field_entry *entries;
  int64_t entry_count;
  fsh_json_key_slot *slots;
  int64_t slot_mask;
  struct fsh_json_index *next;
} fsh_json_index;

static void fsh_json_free_indices(fsh_json_index *idx) {
  while (idx) {
    fsh_json_index *next = idx->next;
    fsh_rt_free(idx->has_fields);
    fsh_rt_free(idx->req_mask);
    fsh_rt_free(idx->absent_mask);
    fsh_rt_free(idx->entries);
    fsh_rt_free(idx->slots);
    fsh_rt_free(idx);
    idx = next;
  }
}

static uint64_t fsh_json_key_hash(const char *p, int64_t len) {
  uint64_t h = 14695981039346656037ull;
  for (int64_t i = 0; i < len; i++) {
    h ^= (unsigned char)p[i];
    h *= 1099511628211ull;
  }
  return h ? h : 1;
}

static fsh_json_index *fsh_json_get_index(fsh_json_in *r, const char *of) {
  for (fsh_json_index *cur = r->indices; cur; cur = cur->next)
    if (cur->of == of) return cur;

  const char *d = of;
  int64_t members = fsh_json_count(&d);
  fsh_json_index *idx = fsh_rt_alloc(sizeof(fsh_json_index));
  idx->of = of;
  idx->members = members;
  idx->has_fields = fsh_rt_alloc(members ? members : 1);
  idx->req_mask = fsh_rt_alloc((members ? members : 1) * sizeof(uint64_t));
  idx->absent_mask = fsh_rt_alloc((members ? members : 1) * sizeof(uint64_t));
  memset(idx->has_fields, 0, members ? members : 1);
  memset(idx->req_mask, 0, (members ? members : 1) * sizeof(uint64_t));
  memset(idx->absent_mask, 0, (members ? members : 1) * sizeof(uint64_t));

  // Pass 1: count total field entries across all members.
  int64_t total_entries = 0;
  const char *p = d;
  for (int64_t m = 0; m < members; m++) {
    fsh_json_count(&p);
    int64_t size = fsh_json_count(&p);
    const char *body = p;
    p += size;
    int64_t fields = fsh_json_count(&body);
    total_entries += fields;
  }

  int64_t cap = 16;
  while (cap < total_entries * 2 + 4) cap *= 2;
  idx->entries = fsh_rt_alloc((total_entries ? total_entries : 1) * sizeof(fsh_json_field_entry));
  idx->entry_count = 0;
  idx->slots = fsh_rt_alloc(cap * sizeof(fsh_json_key_slot));
  memset(idx->slots, 0, cap * sizeof(fsh_json_key_slot));
  for (int64_t i = 0; i < cap; i++) idx->slots[i].head = -1;
  idx->slot_mask = cap - 1;

  // Pass 2: populate per-member masks and key hash table.
  p = d;
  for (int64_t m = 0; m < members; m++) {
    fsh_json_count(&p);
    int64_t size = fsh_json_count(&p);
    const char *body = p;
    p += size;
    int64_t fields = fsh_json_count(&body);
    idx->has_fields[m] = fields > 0 ? 1 : 0;
    int64_t needed = 0, absent = 0;
    for (int64_t f = 0; f < fields; f++) {
      int64_t flags = fsh_json_count(&body);
      int64_t literals = fsh_json_count(&body);
      int64_t nlen = fsh_json_count(&body);
      const char *name = body;
      body += nlen;
      const char *lit_ptr = body;
      for (int64_t l = 0; l < literals; l++) {
        fsh_json_count(&body);
        int64_t llen = fsh_json_count(&body);
        body += llen;
      }
      int8_t req_bit = -1, opt_bit = -1;
      if (flags & FSH_JSON_NEEDED) {
        if (needed < 64) {
          req_bit = (int8_t)needed;
          idx->req_mask[m] |= 1ull << needed;
        }
        needed++;
      }
      if (flags & FSH_JSON_ABSENT) {
        if (absent < 64) {
          opt_bit = (int8_t)absent;
          idx->absent_mask[m] |= 1ull << absent;
        }
        absent++;
      }
      uint64_t h = fsh_json_key_hash(name, nlen);
      int64_t s = (int64_t)(h & (uint64_t)idx->slot_mask);
      while (idx->slots[s].hash) {
        if (idx->slots[s].hash == h && idx->slots[s].len == nlen &&
            memcmp(idx->slots[s].name, name, nlen) == 0)
          break;
        s = (s + 1) & idx->slot_mask;
      }
      if (!idx->slots[s].hash) {
        idx->slots[s].name = name;
        idx->slots[s].len = nlen;
        idx->slots[s].hash = h;
        idx->slots[s].head = -1;
      }
      int32_t ei = (int32_t)idx->entry_count++;
      idx->entries[ei] = (fsh_json_field_entry){
        (int32_t)m, (int32_t)flags, req_bit, opt_bit, (int32_t)literals, lit_ptr, idx->slots[s].head
      };
      idx->slots[s].head = ei;
    }
  }
  idx->next = r->indices;
  r->indices = idx;
  return idx;
}

// Rules out the members an object can't be, and finds the least the others lose, going over its keys once: a member with a field that
// can't hold the value there, as a discriminant naming another member can't, or with a field the
// object lacks. It stops as soon as one member at most is left.
static void fsh_json_look(fsh_json_in *r, fsh_json_union *u, const char *of) {
  fsh_json_index *idx = fsh_json_get_index(r, of);
  uint64_t few_req[32] = {0}, few_opt[32] = {0};
  int64_t few_read[32] = {0}, few_empty[32] = {0};
  uint64_t *seen_req = few_req, *seen_opt = few_opt;
  int64_t *read_values = few_read, *empty = few_empty;
  if (u->members > 32) {
    seen_req = fsh_rt_alloc(u->members * sizeof(uint64_t));
    seen_opt = fsh_rt_alloc(u->members * sizeof(uint64_t));
    read_values = fsh_rt_alloc(u->members * sizeof(int64_t));
    empty = fsh_rt_alloc(u->members * sizeof(int64_t));
    memset(seen_req, 0, u->members * sizeof(uint64_t));
    memset(seen_opt, 0, u->members * sizeof(uint64_t));
    memset(read_values, 0, u->members * sizeof(int64_t));
    memset(empty, 0, u->members * sizeof(int64_t));
  }
  int64_t total_values = 0;
  int64_t i = u->start + 1;
  int whole = 0;
  while (u->left > 1) {
    while (i < r->n && fsh_json_blank(r->p[i])) i++;
    if (i >= r->n || r->p[i] != '"') {
      whole = i < r->n && r->p[i] == '}';
      break;
    }
    int64_t end = fsh_json_past_string(r, i), length;
    char *block;
    const char *key = fsh_json_string(r, i, end, &length, &block);
    for (i = end; i < r->n && fsh_json_blank(r->p[i]);) i++;
    if (!key || i >= r->n || r->p[i] != ':') {
      fsh_rt_free(block);
      break;
    }
    for (i++; i < r->n && fsh_json_blank(r->p[i]);) i++;
    int32_t kind = i < r->n ? fsh_json_kind(r->p[i]) : 0;

    uint64_t h = fsh_json_key_hash(key, length);
    int64_t s = (int64_t)(h & (uint64_t)idx->slot_mask);
    int32_t head = -1;
    while (idx->slots[s].hash) {
      if (idx->slots[s].hash == h && idx->slots[s].len == length &&
          memcmp(idx->slots[s].name, key, length) == 0) {
        head = idx->slots[s].head;
        break;
      }
      s = (s + 1) & idx->slot_mask;
    }
    fsh_rt_free(block);

    for (int32_t ei = head; ei >= 0; ei = idx->entries[ei].next) {
      const fsh_json_field_entry *fe = &idx->entries[ei];
      int32_t m = fe->member;
      if (u->cost[m] < 0) continue;
      if (fe->req_bit >= 0) seen_req[m] |= 1ull << fe->req_bit;
      if (fe->opt_bit >= 0) seen_opt[m] |= 1ull << fe->opt_bit;
      if (!(fe->flags & kind)) {
        fsh_json_rule_out(u, m);
        continue;
      }
      if (fe->literals) {
        const char *lp = fe->lit_ptr;
        if (!fsh_json_literal(r, &lp, fe->literals, i, kind)) {
          fsh_json_rule_out(u, m);
          continue;
        }
      }
      if ((fe->flags & FSH_JSON_OMIT) && kind == FSH_JSON_NULL) empty[m]++;
    }
    if (u->left <= 1) break;
    int64_t values;
    i = fsh_json_past(r, i, &values);
    total_values += values;
    for (int32_t ei = head; ei >= 0; ei = idx->entries[ei].next) {
      int32_t m = idx->entries[ei].member;
      if (u->cost[m] >= 0) read_values[m] += values;
    }
    for (; i < r->n && fsh_json_blank(r->p[i]);) i++;
    if (i < r->n && r->p[i] == ',') i++;
    else if (i >= r->n || r->p[i] != '}') break;
  }
  for (int64_t m = 0; m < u->members; m++) {
    if (u->cost[m] < 0 || !idx->has_fields[m]) continue;
    if (whole && (seen_req[m] & idx->req_mask[m]) != idx->req_mask[m]) {
      fsh_json_rule_out(u, m);
      continue;
    }
    int64_t absent_cost = whole ? __builtin_popcountll(idx->absent_mask[m] & ~seen_opt[m]) : 0;
    u->cost[m] = FSH_JSON_LOST * (total_values - read_values[m]) + empty[m] + absent_cost;
  }
  if (seen_req != few_req) {
    fsh_rt_free(seen_req);
    fsh_rt_free(seen_opt);
    fsh_rt_free(read_values);
    fsh_rt_free(empty);
  }
}

// The next member to read: those that can lose least first, and of those that can lose as much the
// first in order, until none left can lose less than the best so far.
static int32_t fsh_json_next(fsh_json_union *u) {
  if (u->loud) return ++u->member < u->members ? u->member : -1;
  int64_t last = u->member < 0 ? 0 : u->cost[u->member];
  int32_t next = -1;
  for (int32_t m = 0; m < u->members; m++) {
    if (u->cost[m] < last || (u->cost[m] == last && m <= u->member)) continue;
    if (next < 0 || u->cost[m] < u->cost[next]) next = m;
  }
  if (next < 0 || (u->best >= 0 && (u->cost[next] > u->least || (u->cost[next] == u->least && next > u->best)))) return -1;
  return u->member = next;
}

static void fsh_json_retries(fsh_json_in *r, fsh_json_union *u) {
  r->retried += !u->retried;
  u->retried = 1;
}

static void fsh_json_leave(fsh_json_in *r, fsh_json_union *u) {
  r->unions--;
  r->retried -= u->retried;
}

// Reads every member for its error, as none reads. The errors made before are set aside, so that
// this union's can be noted without them.
static int32_t fsh_json_aloud(fsh_json_in *r, fsh_json_union *u) {
  u->loud = 1;
  fsh_json_retries(r, u);
  u->member = -1;
  u->error = r->error;
  u->error_at = r->error_at;
  u->weak = r->weak;
  u->settled = r->settled;
  u->forgot = r->forgot;
  r->error = NULL;
  r->error_at = -1;
  r->weak = r->settled = r->forgot = 0;
  return fsh_json_next(u);
}

// Puts back the errors set aside, keeping of them and the union's own the one that trying its
// members after them would have kept.
static int32_t fsh_json_failed(fsh_json_in *r, fsh_json_union *u) {
  int ours = r->forgot || !u->error || r->error_at > u->error_at || (r->error_at == u->error_at && u->weak && (!r->weak || r->settled));
  if (ours) fsh_json_unsaid(u->error);
  else {
    fsh_json_unsaid(r->error);
    r->error = u->error;
    r->error_at = u->error_at;
    r->weak = u->weak;
    r->settled = u->settled;
  }
  r->forgot |= u->forgot;
  fsh_json_leave(r, u);
  return -1;
}

// Whether a union starts an array or object, whose reading again is worth sparing.
static int fsh_json_again(fsh_json_in *r, fsh_json_union *u) {
  return u->start < r->n && fsh_json_kind(r->p[u->start]) & (FSH_JSON_OBJECT | FSH_JSON_ARRAY);
}

// No member is left and one read, losing some of the text: gives it to be read again, or in a dry run
// notes it as the one that reads there and gives the number of members.
static int32_t fsh_json_best(fsh_json_in *r, fsh_json_union *u, const char *of) {
  u->settled_on = 1;
  u->member = u->best;
  if (!r->dry) return u->best;
  if (fsh_json_again(r, u)) fsh_json_note_down(r, u->start, of, (int64_t)u->best << 1 | 1, u->end)->lost = u->least;
  if (u->dry) {
    r->dry = u->dry = 0;
    return u->best;
  }
  r->at = u->end;
  r->lost = u->before + u->least;
  r->quiet--;
  fsh_json_leave(r, u);
  return u->members;
}

// The next member to read, or -1 once each was read for its error.
static int32_t fsh_json_after(fsh_json_in *r, fsh_json_union *u, const char *of, const char *what) {
  r->lost = u->before;
  if (r->spent) {
    if (u->loud) fsh_json_unsaid(u->error);
    else r->quiet--;
    if (u->dry) r->dry = 0;
    fsh_json_leave(r, u);
    return -1;
  }
  int32_t m = fsh_json_next(u);
  if (m >= 0) return m;
  if (u->best >= 0) return fsh_json_best(r, u, of);
  if (!u->loud) {
    if (u->dry) r->dry = 0;
    if (--r->quiet == 0) return fsh_json_aloud(r, u);
    if (fsh_json_again(r, u)) fsh_json_note_down(r, u->start, of, FSH_JSON_NONE, 0);
    fsh_json_leave(r, u);
    return -1;
  }
  r->at = u->start;
  fsh_json_settle(r, what);
  if (r->collect_limit > 0 && r->unions == 1 && r->error) {
    const char *p = "";
    int64_t plen = 0;
    fsh_json_strip_path(r->path, r->path_length, &p, &plen);
    fsh_json_record_issue(r, p, plen, what, r->error);
  }
  if (r->error && r->unions > 1 && fsh_json_again(r, u)) {
    fsh_json_failure *f = fsh_rt_alloc(sizeof(fsh_json_failure));
    *f = (fsh_json_failure){fsh_json_said(r->error), r->error_at, r->weak, r->settled, r->forgot};
    fsh_json_note_down(r, u->start, of, (int64_t)(intptr_t)f, 0);
  }
  return fsh_json_failed(r, u);
}

// Starts reading a union, giving the member to read first, -1 when none reads, or the number of
// members when a dry run passed over the value. Members that can't be the one are ruled out first;
// of the rest the one that loses least of the text wins, or the first in order of those that lose the
// same, and those that would lose more than one that read aren't tried, so ruling out changes only
// the time taken. The order is the one the compiler keeps the union's members in. A union
// inside another may be read again each time the outer one tries a member, and each level of a
// recursive one would multiply the work of the level inside it. So where several members are left
// inside another union that may try again, a dry run first notes which one reads there and at each
// place further in, passing over what is noted already, and then that one is read for its value.
int32_t fsh_rt_json_union(fsh_json_in *r, fsh_json_union *u, const char *of, const char *what) {
  fsh_rt_json_save(r, u->mark);
  int32_t kind = fsh_json_kind(fsh_rt_json_peek(r));
  u->start = r->at;
  const char *d = of;
  u->members = u->left = fsh_json_count(&d);
  u->member = -1;
  u->loud = u->dry = u->retried = u->settled_on = 0;
  u->best = -1;
  u->before = r->lost;
  memset(u->cost, 0, u->members * sizeof(int64_t));
  r->unions++;
  fsh_json_note note = {0};
  if (fsh_json_again(r, u)) note = fsh_json_known(r, u->start, of);
  int64_t known = note.value;
  if (known & 1 && r->dry) {
    r->unions--;
    r->at = note.end;
    r->lost += note.lost;
    return u->members;
  }
  r->at = u->mark[0];
  if (known & 1) {
    r->quiet++;
    u->settled_on = 1;
    return u->member = known >> 1;
  }
  if (known && r->quiet) {
    r->unions--;
    return -1;
  }
  if (known == FSH_JSON_NONE) return fsh_json_aloud(r, u);
  if (known) {
    fsh_json_failure *f = (fsh_json_failure *)(intptr_t)known;
    fsh_json_aloud(r, u);
    r->error = fsh_json_said(f->error);
    r->error_at = f->error_at;
    r->weak = f->weak;
    r->settled = f->settled;
    r->forgot = f->forgot;
    return fsh_json_failed(r, u);
  }
  r->quiet++;
  for (int64_t m = 0; m < u->members; m++) {
    if (!(fsh_json_kinds(&d) & kind)) fsh_json_rule_out(u, m);
  }
  if (kind == FSH_JSON_OBJECT && u->left > 1) {
    fsh_json_look(r, u, of);
    r->at = u->mark[0];
  }
  if (u->left > 1) {
    if (r->retried && !r->dry && fsh_json_again(r, u)) r->dry = u->dry = 1;
    fsh_json_retries(r, u);
  }
  return fsh_json_after(r, u, of, what);
}

// The member last given didn't read: the next to read, or -1 when none is left.
int32_t fsh_rt_json_lost(fsh_json_in *r, fsh_json_union *u, const char *of, const char *what) {
  fsh_rt_json_restore(r, u->mark);
  return fsh_json_after(r, u, of, what);
}

// The member last given read: -1 when its value is the union's, and otherwise, after a dry run or
// where another member may lose less, the value is dropped and what fsh_rt_json_union gives is given
// again.
int32_t fsh_rt_json_won(fsh_json_in *r, fsh_json_union *u, const char *of) {
  int64_t lost = r->lost - u->before;
  if (lost && !u->settled_on && u->left > 1) {
    if (u->best < 0 || lost < u->least || (lost == u->least && u->member < u->best)) {
      u->best = u->member;
      u->least = lost;
      u->end = r->at;
    }
    int32_t m = fsh_json_next(u);
    if (m >= 0) {
      fsh_rt_json_restore(r, u->mark);
      r->lost = u->before;
      // The members left are only weighed against the one that read, so what is passed over is noted.
      if (!r->dry && fsh_json_again(r, u)) r->dry = u->dry = 1;
      return m;
    }
    if (u->best != u->member) {
      fsh_rt_json_restore(r, u->mark);
      r->lost = u->before;
      return fsh_json_best(r, u, of);
    }
  }
  if (r->dry && fsh_json_again(r, u)) fsh_json_note_down(r, u->start, of, (int64_t)u->member << 1 | 1, r->at)->lost = lost;
  if (u->dry) {
    r->dry = u->dry = 0;
    fsh_rt_json_restore(r, u->mark);
    r->lost = u->before;
    u->settled_on = 1;
    return u->member;
  }
  if (!u->loud) r->quiet--;
  fsh_json_leave(r, u);
  if (r->dry) return u->members;
  if (!r->quiet) fsh_json_forget(r);
  return -1;
}

// Nothing but white space left after the value.
int32_t fsh_rt_json_end(fsh_json_in *r) {
  if (fsh_rt_json_peek(r) < 0) return 1;
  char *message = fsh_json_message(96);
  snprintf(message, 96, "Unexpected non-whitespace character after JSON at position %lld", (long long)r->at);
  return fsh_json_error(r, message);
}

// Peeks the top-level "__v" integer field of the JSON object at r->at without advancing r.
// Returns >= 1 when "__v" is a positive integer, 0 when the object has no "__v" field,
// -1 when the value is not a JSON object or has a syntax error, and -2 when "__v" is present
// but not a positive integer.
int64_t fsh_rt_json_peek_version(fsh_json_in *r) {
  int64_t mark[3];
  int64_t saved_lost = r->lost;
  fsh_rt_json_save(r, mark);
  if (fsh_rt_json_peek(r) != '{') {
    fsh_rt_json_restore(r, mark);
    r->lost = saved_lost;
    return -1;
  }
  char *saved_err = r->error;
  int64_t saved_err_at = r->error_at;
  int32_t saved_weak = r->weak;
  int32_t saved_settled = r->settled;
  r->error = NULL;
  r->error_at = -1;
  r->weak = 0;
  r->settled = 0;
  r->quiet++;
  int64_t found = 0;
  if (!fsh_rt_json_open(r, '{', "object")) {
    found = -1;
  } else {
    int32_t first = 1;
    for (;;) {
      int32_t more = fsh_rt_json_more(r, '}', first);
      first = 0;
      if (more < 0) {
        found = -1;
        break;
      }
      if (more == 0) break;
      fsh_str *key = NULL;
      if (!fsh_rt_json_key(r, &key)) {
        found = -1;
        break;
      }
      int32_t is_ver = fsh_rt_json_same(key, "__v", 3);
      fsh_rt_str_release(key);
      if (is_ver) {
        int64_t val_mark[3];
        fsh_rt_json_save(r, val_mark);
        __int128 val = 0;
        if (!fsh_rt_json_int(r, &val, 64, 1, "version") || val < 1) {
          found = -2;
          fsh_rt_json_restore(r, val_mark);
          if (!fsh_rt_json_skip(r)) {
            found = -1;
            break;
          }
        } else if (found != -2) {
          found = (int64_t)val;
        }
        continue;
      }
      if (!fsh_rt_json_skip(r)) {
        found = -1;
        break;
      }
    }
  }
  r->quiet--;
  fsh_json_unsaid(r->error);
  r->error = saved_err;
  r->error_at = saved_err_at;
  r->weak = saved_weak;
  r->settled = saved_settled;
  fsh_rt_json_restore(r, mark);
  r->lost = saved_lost;
  return found;
}

int32_t fsh_rt_json_version_error(fsh_json_in *r, int64_t found, int64_t expected) {
  if (r->quiet) return 0;
  char *message = fsh_json_message(128);
  if (found == -2) {
    snprintf(message, 128, "Invalid version tag '__v': expected a positive integer");
  } else {
    snprintf(message, 128, "Unsupported record version %lld (expected at most %lld)", (long long)found, (long long)expected);
  }
  return fsh_json_error(r, message);
}

int64_t fsh_rt_utc_offset(int64_t at);

static int64_t fsh_json_date_digits(const char *p, int64_t len, int64_t at, int64_t count) {
  if (at < 0 || at + count > len) return -1;
  int64_t n = 0;
  for (int64_t i = at; i < at + count; i++) {
    unsigned char c = (unsigned char)p[i];
    if (c < '0' || c > '9') return -1;
    n = n * 10 + (c - '0');
  }
  return n;
}

static int64_t fsh_json_date_month_days(int64_t year, int64_t month) {
  if (month == 2) return (year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)) ? 29 : 28;
  return (month == 4 || month == 6 || month == 9 || month == 11) ? 30 : 31;
}

static int64_t fsh_json_date_make(
  int64_t year,
  int64_t month0,
  int64_t day,
  int64_t hours,
  int64_t minutes,
  int64_t seconds,
  int64_t ms
) {
  int64_t m = ((month0 % 12) + 12) % 12;
  int64_t y = year + (month0 - m) / 12;
  if (m < 2) y -= 1;
  int64_t era = (y >= 0 ? y : y - 399) / 400;
  int64_t yoe = y - era * 400;
  int64_t doy = (153 * (m >= 2 ? m - 2 : m + 10) + 2) / 5;
  int64_t days = era * 146097LL + yoe * 365LL + yoe / 4 - yoe / 100 + doy - 719468LL + day - 1;
  return days * 86400000LL + hours * 3600000LL + minutes * 60000LL + seconds * 1000LL + ms;
}

static int64_t fsh_json_date_local_offset(int64_t ms) {
  int64_t seconds = (ms - (((ms % 1000LL) + 1000LL) % 1000LL)) / 1000LL;
  return 1000LL * fsh_rt_utc_offset(seconds);
}

static int64_t fsh_json_date_from_local(int64_t wall) {
  int64_t before = fsh_json_date_local_offset(wall - 86400000LL);
  int64_t after = fsh_json_date_local_offset(wall + 86400000LL);
  int64_t early = wall - before;
  int64_t late = wall - after;
  int early_fits = fsh_json_date_local_offset(early) == before;
  if (fsh_json_date_local_offset(late) == after && (!early_fits || late < early)) return late;
  return early;
}

// Parses ECMAScript's ISO 8601 date-time string format into epoch milliseconds.
static int32_t fsh_json_date_iso(const char *p, int64_t len, int64_t *out) {
  if (len < 4) return 0;
  int wide = p[0] == '+' || p[0] == '-';
  int64_t at = wide ? 7 : 4;
  int64_t year = fsh_json_date_digits(p, len, wide ? 1 : 0, wide ? 6 : 4);
  if (year < 0 || (p[0] == '-' && year == 0)) return 0;
  if (p[0] == '-') year = -year;
  int64_t month = 1;
  int64_t day = 1;
  if (at < len && p[at] == '-') {
    month = fsh_json_date_digits(p, len, at + 1, 2);
    at += 3;
    if (at < len && p[at] == '-') {
      day = fsh_json_date_digits(p, len, at + 1, 2);
      at += 3;
    }
  }
  if (month < 1 || month > 12 || day < 1 || day > fsh_json_date_month_days(year, month)) return 0;
  int64_t date = fsh_json_date_make(year, month - 1, day, 0, 0, 0, 0);
  if (at == len) {
    if (date < -8640000000000000LL || date > 8640000000000000LL) return 0;
    *out = date;
    return 1;
  }
  if (at + 6 > len || p[at] != 'T' || p[at + 3] != ':') return 0;
  int64_t hour = fsh_json_date_digits(p, len, at + 1, 2);
  int64_t minute = fsh_json_date_digits(p, len, at + 4, 2);
  at += 6;
  int64_t second = 0;
  int64_t ms = 0;
  if (at < len && p[at] == ':') {
    second = fsh_json_date_digits(p, len, at + 1, 2);
    at += 3;
    if (at < len && p[at] == '.') {
      int64_t start = at + 1;
      int64_t scale = 100;
      at = start;
      while (at < len && at - start < 9) {
        int64_t d = fsh_json_date_digits(p, len, at, 1);
        if (d < 0) break;
        ms += d * scale;
        scale /= 10;
        at += 1;
      }
      if (at == start) return 0;
    }
  }
  if (
    hour < 0 ||
    hour > 24 ||
    minute < 0 ||
    minute > 59 ||
    second < 0 ||
    second > 59 ||
    (hour == 24 && minute + second + ms > 0)
  )
    return 0;
  int64_t wall = date + hour * 3600000LL + minute * 60000LL + second * 1000LL + ms;
  int64_t zone_len = len - at;
  int64_t result;
  if (zone_len == 0) {
    result = fsh_json_date_from_local(wall);
  } else if (zone_len == 1 && p[at] == 'Z') {
    result = wall;
  } else if (zone_len == 6 && (p[at] == '+' || p[at] == '-') && p[at + 3] == ':') {
    int64_t zh = fsh_json_date_digits(p, len, at + 1, 2);
    int64_t zm = fsh_json_date_digits(p, len, at + 4, 2);
    if (zh < 0 || zh > 23 || zm < 0 || zm > 59) return 0;
    int64_t offset = (zh * 60 + zm) * 60000LL;
    result = p[at] == '+' ? wall - offset : wall + offset;
  } else {
    return 0;
  }
  if (result < -8640000000000000LL || result > 8640000000000000LL) return 0;
  *out = result;
  return 1;
}

// Reads a JSON string holding an ISO 8601 date-time into epoch milliseconds.
int32_t fsh_rt_json_date_in(fsh_json_in *r, int64_t *out) {
  int64_t mark[3];
  fsh_rt_json_save(r, mark);
  fsh_str *s = NULL;
  if (!fsh_rt_json_text(r, &s, "an ISO 8601 date-time")) return 0;
  fsh_str *open = s;
  FSH_OPEN(open);
  int64_t ms = 0;
  int32_t ok = fsh_json_date_iso(open->bytes, open->length, &ms);
  fsh_rt_str_release(s);
  if (!ok) {
    fsh_rt_json_restore(r, mark);
    return fsh_rt_json_unlike(r, "an ISO 8601 date-time");
  }
  *out = ms;
  return 1;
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
#ifdef FSH_VIRTUAL
  return "/tmp";
#endif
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

// os.availableParallelism() is implemented alongside fsh_worker_count in src/runtime/start.c.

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
  FILE *f = fsh_fopen_cloexec("/proc/meminfo", "r");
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
  FILE *f = fsh_fopen_cloexec("/proc/stat", "r");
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
  FILE *f = fsh_fopen_cloexec("/proc/cpuinfo", "r");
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

