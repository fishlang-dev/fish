// Unicode normalization and grapheme clusters, over the tables scripts/unicode.fsh generates.
// Strings arrive and leave through the runtime's own functions, so this unit, linked only into
// programs that call it, knows nothing of a string's layout.
typedef struct fsh_str fsh_str;
void *fsh_rt_alloc(int64_t size);
void fsh_rt_free(void *p);
uint32_t *fsh_rt_str_points(fsh_str *s, int64_t *n);
fsh_str *fsh_rt_str_from_points(const uint32_t *points, int64_t n, const char *where);
typedef struct { char *data; int64_t length; int64_t capacity; } fsh_array;
void fsh_rt_array_reserve(fsh_array *a, int64_t size);

// A table's row for c, by binary search on its first column (and for ranges, its second).
static const uint32_t *fsh_uni_find(const uint32_t *rows, int64_t n, int64_t width, uint32_t c, int ranged) {
  int64_t lo = 0, hi = n - 1;
  while (lo <= hi) {
    int64_t mid = (lo + hi) / 2;
    const uint32_t *row = rows + mid * width;
    if (c < row[0]) hi = mid - 1;
    else if (c > row[ranged ? 1 : 0]) lo = mid + 1;
    else return row;
  }
  return NULL;
}

#define FSH_UNI_ROWS(t) ((int64_t)(sizeof t / sizeof t[0]))

static uint32_t fsh_uni_class(uint32_t c) {
  const uint32_t *row = fsh_uni_find(&fsh_uni_ccc[0][0], FSH_UNI_ROWS(fsh_uni_ccc), 3, c, 1);
  return row ? row[2] : 0;
}

// Hangul syllables decompose and compose by arithmetic, as Unicode's chapter 3 sets out.
enum { FSH_S = 0xAC00, FSH_L = 0x1100, FSH_V = 0x1161, FSH_T = 0x11A7, FSH_LN = 19, FSH_VN = 21, FSH_TN = 28, FSH_SN = 19 * 21 * 28 };

typedef struct { uint32_t *at; int64_t n, cap; } fsh_uni_points;

static void fsh_uni_put(fsh_uni_points *p, uint32_t c) {
  if (p->n == p->cap) {
    p->cap = p->cap ? p->cap * 2 : 16;
    uint32_t *grown = fsh_rt_alloc(p->cap * (int64_t)sizeof(uint32_t));
    if (p->n) memcpy(grown, p->at, p->n * sizeof(uint32_t));
    fsh_rt_free(p->at);
    p->at = grown;
  }
  p->at[p->n++] = c;
}

static void fsh_uni_decompose(fsh_uni_points *out, uint32_t c, int compat) {
  if (c >= FSH_S && c < FSH_S + FSH_SN) {
    uint32_t s = c - FSH_S;
    fsh_uni_put(out, FSH_L + s / (FSH_VN * FSH_TN));
    fsh_uni_put(out, FSH_V + s % (FSH_VN * FSH_TN) / FSH_TN);
    if (s % FSH_TN) fsh_uni_put(out, FSH_T + s % FSH_TN);
    return;
  }
  const uint32_t *row = compat ? fsh_uni_find(&fsh_uni_nfkd[0][0], FSH_UNI_ROWS(fsh_uni_nfkd), 2, c, 0) : fsh_uni_find(&fsh_uni_nfd[0][0], FSH_UNI_ROWS(fsh_uni_nfd), 2, c, 0);
  if (!row) return fsh_uni_put(out, c);
  for (uint32_t i = 0; i < row[1] >> 24; i++) fsh_uni_put(out, fsh_uni_pool[(row[1] & 0xFFFFFF) + i]);
}

// The primary composite of a and b, or 0.
static uint32_t fsh_uni_compose_pair(uint32_t a, uint32_t b) {
  if (a >= FSH_L && a < FSH_L + FSH_LN && b >= FSH_V && b < FSH_V + FSH_VN) return FSH_S + ((a - FSH_L) * FSH_VN + (b - FSH_V)) * FSH_TN;
  if (a >= FSH_S && a < FSH_S + FSH_SN && (a - FSH_S) % FSH_TN == 0 && b > FSH_T && b < FSH_T + FSH_TN) return a + (b - FSH_T);
  int64_t lo = 0, hi = FSH_UNI_ROWS(fsh_uni_compose) - 1;
  while (lo <= hi) {
    int64_t mid = (lo + hi) / 2;
    const uint32_t *row = fsh_uni_compose[mid];
    if (a < row[0] || (a == row[0] && b < row[1])) hi = mid - 1;
    else if (a > row[0] || b > row[1]) lo = mid + 1;
    else return row[2];
  }
  return 0;
}

// form: 0 NFC, 1 NFD, 2 NFKC, 3 NFKD.
static void fsh_uni_normalized(fsh_uni_points *out, const uint32_t *in, int64_t n, int32_t form) {
  int compat = form >= 2, compose = form % 2 == 0;
  for (int64_t i = 0; i < n; i++) fsh_uni_decompose(out, in[i], compat);
  // Canonical ordering: each run of non-starters sorted by class, stably.
  for (int64_t i = 0; i < out->n; ) {
    if (fsh_uni_class(out->at[i]) == 0) {
      i++;
      continue;
    }
    int64_t start = i;
    while (i < out->n && fsh_uni_class(out->at[i]) != 0) i++;
    int64_t len = i - start;
    if (len <= 1) continue;
    if (len <= 16) {
      for (int64_t a = start + 1; a < i; a++) {
        uint32_t c = out->at[a], k = fsh_uni_class(c);
        int64_t j = a;
        while (j > start) {
          uint32_t before = fsh_uni_class(out->at[j - 1]);
          if (before <= k) break;
          out->at[j] = out->at[j - 1];
          j--;
        }
        out->at[j] = c;
      }
    } else {
      uint32_t counts[256] = { 0 };
      uint8_t *cls = fsh_rt_alloc(len);
      uint32_t *tmp = fsh_rt_alloc(len * (int64_t)sizeof(uint32_t));
      for (int64_t a = 0; a < len; a++) {
        uint8_t k = (uint8_t)fsh_uni_class(out->at[start + a]);
        cls[a] = k;
        counts[k]++;
      }
      int64_t offsets[256];
      int64_t sum = 0;
      for (int c = 0; c < 256; c++) {
        offsets[c] = sum;
        sum += counts[c];
      }
      for (int64_t a = 0; a < len; a++) tmp[offsets[cls[a]]++] = out->at[start + a];
      memcpy(out->at + start, tmp, (size_t)len * sizeof(uint32_t));
      fsh_rt_free(tmp);
      fsh_rt_free(cls);
    }
  }
  if (!compose || out->n == 0) return;
  int64_t starter = 0, kept = 1;
  uint32_t last = fsh_uni_class(out->at[0]) ? 256 : 0;
  for (int64_t i = 1; i < out->n; i++) {
    uint32_t c = out->at[i], k = fsh_uni_class(c);
    uint32_t made = fsh_uni_compose_pair(out->at[starter], c);
    if (made && (last < k || last == 0)) {
      out->at[starter] = made;
      continue;
    }
    if (k == 0) starter = kept;
    last = k;
    out->at[kept++] = c;
  }
  out->n = kept;
}

// String.prototype.normalize in the form the runtime has already read.
fsh_str *fsh_uni_normalize(fsh_str *s, int32_t form) {
  int64_t n;
  uint32_t *in = fsh_rt_str_points(s, &n);
  fsh_uni_points out = { NULL, 0, 0 };
  fsh_uni_normalized(&out, in, n, form);
  fsh_str *made = fsh_rt_str_from_points(out.at, out.n, "");
  fsh_rt_free(in);
  fsh_rt_free(out.at);
  return made;
}


// Grapheme cluster boundaries, by UAX #29's rules. A code point's row holds its
// Grapheme_Cluster_Break value in its low four bits, Extended_Pictographic in bit 4, and its
// Indic_Conjunct_Break (1 Consonant, 2 Extend, 3 Linker) in bits 5 and 6.
enum { FSH_G_CR = 1, FSH_G_LF, FSH_G_CONTROL, FSH_G_EXTEND, FSH_G_ZWJ, FSH_G_RI, FSH_G_PREPEND, FSH_G_SPACING, FSH_G_L, FSH_G_V, FSH_G_T, FSH_G_LV, FSH_G_LVT };

static uint32_t fsh_uni_break(uint32_t c) {
  const uint32_t *row = fsh_uni_find(&fsh_uni_breaks[0][0], FSH_UNI_ROWS(fsh_uni_breaks), 3, c, 1);
  return row ? row[2] : 0;
}

// What the code points before a position say about a boundary there: how many regional
// indicators end them, whether they end in an emoji's Extend* ZWJ (2) or the emoji and Extend*
// (1), and whether they end in a conjunct's consonant then Extend and Linker with a Linker (2) or
// without one yet (1).
typedef struct { int64_t ri; int emoji, conjunct; } fsh_uni_run;

static void fsh_uni_after(fsh_uni_run *r, uint32_t p) {
  uint32_t g = p & 15, incb = p >> 5 & 3;
  r->ri = g == FSH_G_RI ? r->ri + 1 : 0;
  r->emoji = p & 16 ? 1 : g == FSH_G_EXTEND && r->emoji == 1 ? 1 : g == FSH_G_ZWJ && r->emoji == 1 ? 2 : 0;
  r->conjunct = incb == 1 ? 1 : incb == 3 && r->conjunct ? 2 : incb == 2 && r->conjunct ? r->conjunct : 0;
}

// Whether a cluster boundary falls between a code point with properties a and the next, b.
static int fsh_uni_boundary(uint32_t a, uint32_t b, const fsh_uni_run *r) {
  uint32_t x = a & 15, y = b & 15;
  if (x == FSH_G_CR && y == FSH_G_LF) return 0;
  if (x == FSH_G_CR || x == FSH_G_LF || x == FSH_G_CONTROL || y == FSH_G_CR || y == FSH_G_LF || y == FSH_G_CONTROL) return 1;
  if (x == FSH_G_L && (y == FSH_G_L || y == FSH_G_V || y == FSH_G_LV || y == FSH_G_LVT)) return 0;
  if ((x == FSH_G_LV || x == FSH_G_V) && (y == FSH_G_V || y == FSH_G_T)) return 0;
  if ((x == FSH_G_LVT || x == FSH_G_T) && y == FSH_G_T) return 0;
  if (y == FSH_G_EXTEND || y == FSH_G_ZWJ || y == FSH_G_SPACING || x == FSH_G_PREPEND) return 0;
  if ((b >> 5 & 3) == 1 && r->conjunct == 2) return 0;
  if (b & 16 && r->emoji == 2) return 0;
  if (x == FSH_G_RI && y == FSH_G_RI && r->ri % 2 == 1) return 0;
  return 1;
}

// The clusters of points[0..n), each as its start; the caller frees what is returned.
static int64_t *fsh_uni_clusters(const uint32_t *points, int64_t n, int64_t *count) {
  int64_t *starts = fsh_rt_alloc((n + 1) * (int64_t)sizeof(int64_t));
  int64_t k = 0;
  fsh_uni_run run = { 0, 0, 0 };
  uint32_t before = 0;
  for (int64_t i = 0; i < n; i++) {
    uint32_t p = fsh_uni_break(points[i]);
    if (i == 0 || fsh_uni_boundary(before, p, &run)) starts[k++] = i;
    fsh_uni_after(&run, p);
    before = p;
  }
  *count = k;
  return starts;
}

// graphemes(): the string's extended grapheme clusters, each made a string, into out.
void fsh_uni_graphemes(fsh_array *out, fsh_str *s) {
  out->data = NULL;
  out->length = out->capacity = 0;
  int64_t n, k;
  uint32_t *points = fsh_rt_str_points(s, &n);
  int64_t *starts = fsh_uni_clusters(points, n, &k);
  starts[k] = n;
  for (int64_t i = 0; i < k; i++) {
    fsh_rt_array_reserve(out, (int64_t)sizeof(fsh_str *));
    ((fsh_str **)out->data)[out->length++] = fsh_rt_str_from_points(points + starts[i], starts[i + 1] - starts[i], NULL);
  }
  fsh_rt_free(starts);
  fsh_rt_free(points);
}
