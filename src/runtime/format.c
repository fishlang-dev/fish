// A dictionary's entry, its key known only at run time.
void fsh_rt_insp_entry(fsh_insp *object, fsh_str *key, fsh_insp *value) {
  FSH_OPEN(key);
  fsh_insp_add_n(object, value, key->bytes, key->length);
}

fsh_insp *fsh_rt_insp_list(int32_t kind, int64_t size) {
  fsh_insp *v = fsh_insp_new(kind, "", 0);
  v->size = size;
  return v;
}

// An element, member, key or value; those past the first 100 are dropped and
// counted as how many more there are.
void fsh_rt_insp_push(fsh_insp *list, fsh_insp *item) {
  int64_t limit = list->kind == FSH_INSP_MAP ? 200 : list->kind == FSH_INSP_VARIANT ? INT64_MAX : 100;
  if (list->count >= limit) fsh_insp_free(item);
  else fsh_insp_add(list, item, NULL);
}

// A list's elements moved onto the end of another, as a rest tuple's array joins its fixed elements.
void fsh_rt_insp_append(fsh_insp *list, fsh_insp *more) {
  list->size += more->size;
  for (int64_t i = 0; i < more->count; i++) fsh_rt_insp_push(list, more->items[i]);
  more->count = 0;
  fsh_insp_free(more);
}

// A Map or Set a class extending one embeds, printed under the class's name; the class's own
// fields follow its entries, keyed.
void fsh_rt_insp_named(fsh_insp *v, const char *name) {
  fsh_rt_free(v->text);
  v->length = strlen(name);
  v->text = fsh_rt_alloc(v->length + 1);
  memcpy(v->text, name, v->length + 1);
}

fsh_insp *fsh_rt_insp_variant(const char *name) {
  return fsh_insp_new(FSH_INSP_VARIANT, name, strlen(name));
}

// Text being built, NUL-terminated.
typedef struct {
  char *p;
  int64_t n, room;
} fsh_sb;

static void fsh_sb_put(fsh_sb *b, const char *p, int64_t n) {
  if (b->n + n + 1 > b->room) {
    int64_t room = b->room ? b->room * 2 : 64;
    while (room < b->n + n + 1) room *= 2;
    char *grown = fsh_rt_alloc(room);
    if (b->n) memcpy(grown, b->p, b->n);
    fsh_rt_free(b->p);
    b->p = grown;
    b->room = room;
  }
  FSH_ASSUME(b->p); // grown above if it had none, as the room it needs is always more than 0
  memcpy(b->p + b->n, p, n);
  b->n += n;
  b->p[b->n] = 0;
}

static void fsh_sb_str(fsh_sb *b, const char *s) {
  fsh_sb_put(b, s, strlen(s));
}

static void fsh_sb_spaces(fsh_sb *b, int64_t n) {
  for (int64_t i = 0; i < n; i++) fsh_sb_put(b, " ", 1);
}

static char *fsh_sb_done(fsh_sb *b) {
  if (!b->p) fsh_sb_put(b, "", 0);
  return b->p;
}

// An ArrayBuffer: its first 100 bytes in hex, then its length.
fsh_insp *fsh_rt_insp_buffer(const uint8_t *data, int64_t length) {
  fsh_insp *v = fsh_rt_insp_object("ArrayBuffer");
  v->shown = 1;
  fsh_sb b = {0};
  fsh_sb_str(&b, "<");
  for (int64_t i = 0; i < length && i < 100; i++) {
    char hex[4];
    snprintf(hex, sizeof hex, i > 0 ? " %02x" : "%02x", data[i]);
    fsh_sb_str(&b, hex);
  }
  if (length > 100) {
    char more[64];
    snprintf(more, sizeof more, " ... %lld more byte%s", (long long)(length - 100), length > 101 ? "s" : "");
    fsh_sb_str(&b, more);
  }
  fsh_sb_str(&b, ">");
  char *contents = fsh_sb_done(&b);
  fsh_insp_add(v, fsh_rt_insp_text(contents), "[Uint8Contents]");
  fsh_rt_free(contents);
  fsh_insp_add(v, fsh_rt_insp_i64(length), "byteLength");
  return v;
}

// A Buffer at any depth: its first 50 bytes in hex, then how many more.
fsh_insp *fsh_rt_insp_node_buffer(const uint8_t *data, int64_t length) {
  fsh_sb b = {0};
  fsh_sb_str(&b, "<Buffer ");
  for (int64_t i = 0; i < length && i < 50; i++) {
    char hex[4];
    snprintf(hex, sizeof hex, i > 0 ? " %02x" : "%02x", data[i]);
    fsh_sb_str(&b, hex);
  }
  if (length > 50) {
    char more[64];
    snprintf(more, sizeof more, " ... %lld more byte%s", (long long)(length - 50), length > 51 ? "s" : "");
    fsh_sb_str(&b, more);
  }
  fsh_sb_str(&b, ">");
  char *text = fsh_sb_done(&b);
  fsh_insp *v = fsh_insp_new(FSH_INSP_TEXT, text, strlen(text));
  fsh_rt_free(text);
  return v;
}

// An Error with no stack lines: its name and message, the class's name when
// it differs and the error's name ends in Error, bracketed.
fsh_insp *fsh_rt_insp_error(const char *cls, fsh_str *name, fsh_str *message) {
  FSH_OPEN(name);
  FSH_OPEN(message);
  fsh_sb b = {0};
  fsh_sb_str(&b, "[");
  int64_t n = name->length;
  int differs = cls[0] && ((int64_t)strlen(cls) != n || memcmp(cls, name->bytes, n) != 0);
  int named = n >= 5 && memcmp(name->bytes + n - 5, "Error", 5) == 0;
  if (differs && named) {
    fsh_sb_str(&b, cls);
    // A class whose name holds the error's takes its place; any other is written before it.
    char *own = fsh_rt_alloc(n + 1);
    memcpy(own, name->bytes, n);
    own[n] = 0;
    if (!strstr(cls, own)) {
      fsh_sb_str(&b, " [");
      fsh_sb_put(&b, name->bytes, n);
      fsh_sb_str(&b, "]");
    }
    fsh_rt_free(own);
  } else fsh_sb_put(&b, name->bytes, n);
  // As V8's ErrorUtils::ToString: an empty name or message leaves the colon out.
  if (message->length > 0) {
    if (b.n > 1) fsh_sb_str(&b, ": ");
    fsh_sb_put(&b, message->bytes, message->length);
  }
  fsh_sb_str(&b, "]");
  fsh_insp *v = fsh_insp_new(FSH_INSP_OBJECT, b.p, b.n);
  fsh_rt_free(b.p);
  v->error = 1;
  fsh_sb cut = {0};
  fsh_sb_str(&cut, "[");
  if (cls[0]) fsh_sb_str(&cut, cls);
  else fsh_sb_put(&cut, name->bytes, n);
  fsh_sb_str(&cut, "]");
  v->cut = fsh_sb_done(&cut);
  return v;
}

// A UTF-8 text's length in UTF-16 units, as JavaScript counts a string, which the layout
// measures with.
static int64_t fsh_units(const char *p, int64_t n) {
  int64_t units = 0;
  for (int64_t i = 0; i < n; i++) {
    unsigned char c = p[i];
    if ((c & 0xC0) != 0x80) units += c >= 0xF0 ? 2 : 1;
  }
  return units;
}

static int64_t fsh_ulen(const char *s) {
  return fsh_units(s, strlen(s));
}

// The code point at p, moving p past it.
static uint32_t fsh_insp_cp(const unsigned char **p, const unsigned char *end) {
  const unsigned char *s = *p;
  uint32_t c = s[0];
  int n = c < 0x80 ? 1 : c < 0xE0 ? 2 : c < 0xF0 ? 3 : 4;
  if (s + n > end) n = end - s;
  if (n == 2) c = (c & 0x1F) << 6 | (s[1] & 0x3F);
  else if (n == 3) c = (c & 0x0F) << 12 | (s[1] & 0x3F) << 6 | (s[2] & 0x3F);
  else if (n == 4) c = (c & 0x07) << 18 | (s[1] & 0x3F) << 12 | (s[2] & 0x3F) << 6 | (s[3] & 0x3F);
  *p = s + n;
  return c;
}

// A string's code points, a lone surrogate's its own, in a block the caller frees: what the
// Unicode unit reads a string as.
uint32_t *fsh_rt_str_points(fsh_str *s, int64_t *n) {
  FSH_OPEN(s);
  uint32_t *points = fsh_rt_alloc((s->length + 1) * (int64_t)sizeof(uint32_t));
  const unsigned char *p = (const unsigned char *)s->bytes, *end = p + s->length;
  int64_t k = 0;
  while (p < end) points[k++] = fsh_insp_cp(&p, end);
  *n = k;
  return points;
}

// normalize's form, NULL for NFC: 0 NFC, 1 NFD, 2 NFKC, 3 NFKD. Any other panics, as JavaScript
// throws a RangeError for it.
int32_t fsh_rt_str_form(fsh_str *form, const char *at) {
  if (!form) return 0;
  FSH_OPEN(form);
  static const char *forms[] = { "NFC", "NFD", "NFKC", "NFKD" };
  for (int32_t i = 0; i < 4; i++) if ((int64_t)strlen(forms[i]) == form->length && memcmp(forms[i], form->bytes, form->length) == 0) return i;
  fsh_panic_at(at);
  fsh_rt_panic("The normalization form should be one of NFC, NFD, NFKC, NFKD.\n");
  return 0;
}

// isWellFormed: whether no lone surrogate is held.
int32_t fsh_rt_str_well_formed(fsh_str *s) {
  return !fsh_has_lone(s);
}

// toWellFormed: each lone surrogate replaced by U+FFFD.
fsh_str *fsh_rt_str_to_well_formed(fsh_str *s) {
  if (!fsh_has_lone(s)) {
    fsh_rt_str_retain(s);
    return s;
  }
  FSH_OPEN(s);
  char *out = fsh_rt_alloc(s->length + 1);
  const unsigned char *p = (const unsigned char *)s->bytes;
  int64_t n = 0;
  for (int64_t i = 0; i < s->length; i++) {
    if (p[i] == 0xED && i + 2 < s->length && p[i + 1] >= 0xA0) {
      memcpy(out + n, "\xEF\xBF\xBD", 3);
      n += 3;
      i += 2;
    } else out[n++] = (char)p[i];
  }
  fsh_str *made = fsh_str_of(out, n);
  fsh_rt_free(out);
  return made;
}

// Columns a text takes, by Node's tables for builds without ICU.
// ponytail: East Asian width from Node's fallback table, not ICU's; switch to ICU data if grouped
// arrays of wide text must line up as Node's ICU build lines them
static int64_t fsh_insp_width(const char *text) {
  const unsigned char *p = (const unsigned char *)text, *end = p + strlen(text);
  int64_t width = 0;
  while (p < end) {
    uint32_t c = fsh_insp_cp(&p, end);
    int full = c >= 0x1100 && (c <= 0x115f || c == 0x2329 || c == 0x232a || (c >= 0x2e80 && c <= 0x3247 && c != 0x303f) || (c >= 0x3250 && c <= 0x4dbf) || (c >= 0x4e00 && c <= 0xa4c6) || (c >= 0xa960 && c <= 0xa97c) || (c >= 0xac00 && c <= 0xd7a3) || (c >= 0xf900 && c <= 0xfaff) || (c >= 0xfe10 && c <= 0xfe19) || (c >= 0xfe30 && c <= 0xfe6b) || (c >= 0xff01 && c <= 0xff60) || (c >= 0xffe0 && c <= 0xffe6) || (c >= 0x1b000 && c <= 0x1b001) || (c >= 0x1f200 && c <= 0x1f251) || (c >= 0x1f300 && c <= 0x1f64f) || (c >= 0x20000 && c <= 0x3fffd));
    int zero = c <= 0x1F || (c >= 0x7F && c <= 0x9F) || (c >= 0x300 && c <= 0x36F) || (c >= 0x200B && c <= 0x200F) || (c >= 0x20D0 && c <= 0x20FF) || (c >= 0xFE00 && c <= 0xFE0F) || (c >= 0xFE20 && c <= 0xFE2F) || (c >= 0xE0100 && c <= 0xE01EF);
    width += full ? 2 : zero ? 0 : 1;
  }
  return width;
}

// Node's strEscape: single quotes unless the text holds one, then double quotes, then
// backticks; control characters, the quote and backslashes escaped, a lone surrogate by its hex.
static void fsh_insp_quote(fsh_sb *b, const char *p, int64_t n) {
  int quote = '\'';
  if (memchr(p, '\'', n)) {
    int doubles = memchr(p, '"', n) != NULL, ticks = memchr(p, 96, n) != NULL;
    int splice = 0;
    for (int64_t i = 0; i + 1 < n; i++) if (p[i] == '$' && p[i + 1] == '{') splice = 1;
    if (!doubles) quote = '"';
    else if (!ticks && !splice) quote = 96;
  }
  char q = (char)quote;
  fsh_sb_put(b, &q, 1);
  const unsigned char *s = (const unsigned char *)p;
  for (int64_t i = 0; i < n;) {
    unsigned char c = s[i];
    char escape[12];
    if (c == quote && quote == '\'') { fsh_sb_str(b, "\\'"); i++; continue; }
    if (c == '\\') { fsh_sb_str(b, "\\\\"); i++; continue; }
    if (c < 0x20 || c == 0x7F) {
      const char *named = c == '\b' ? "\\b" : c == '\t' ? "\\t" : c == '\n' ? "\\n" : c == '\f' ? "\\f" : c == '\r' ? "\\r" : NULL;
      if (named) fsh_sb_str(b, named);
      else {
        snprintf(escape, sizeof escape, "\\x%02X", c);
        fsh_sb_str(b, escape);
      }
      i++;
      continue;
    }
    // C1 controls, U+0080 to U+009F, are C2 80 to C2 9F in UTF-8.
    if (c == 0xC2 && i + 1 < n && s[i + 1] >= 0x80 && s[i + 1] <= 0x9F) {
      snprintf(escape, sizeof escape, "\\x%02X", s[i + 1]);
      fsh_sb_str(b, escape);
      i += 2;
      continue;
    }
    if (i + 2 < n && (fsh_high_at(s + i) || fsh_low_at(s + i))) {
      snprintf(escape, sizeof escape, "\\" "u%x", fsh_three(s + i));
      fsh_sb_str(b, escape);
      i += 3;
      continue;
    }
    fsh_sb_put(b, (const char *)s + i, 1);
    i++;
  }
  fsh_sb_put(b, &q, 1);
}

typedef struct {
  int64_t indent, depth;
  // Node's showHidden, which util.format's %o turns on: an array also shows its [length].
  int hidden;
  // Node's compact and breakLength options; `whole` is `compact: true`, Node's other layout.
  double compact;
  int whole;
  double width;
  // console.table's cells: one line whatever its length, and a list's first 3 entries.
  int flat;
} fsh_ictx;

static const fsh_ictx fsh_insp_defaults = {0, 0, 0, 3, 0, 80, 0};

static char *fsh_insp_value(fsh_ictx *c, fsh_insp *v, int64_t recurse);

// A string inside a value: quoted, cut past 10000 characters, and split after each line break
// when it is longer than the line has room for.
static char *fsh_insp_string(fsh_ictx *c, fsh_insp *v) {
  fsh_sb b = {0};
  int64_t units = fsh_units(v->text, v->length), n = v->length;
  int64_t remaining = 0;
  if (units > 10000) {
    remaining = units - 10000;
    int64_t seen = 0, i = 0;
    for (; i < v->length && seen < 10000; i++) {
      unsigned char ch = v->text[i];
      if ((ch & 0xC0) != 0x80) seen += ch >= 0xF0 ? 2 : 1;
    }
    while (i < v->length && ((unsigned char)v->text[i] & 0xC0) == 0x80) i++;
    n = i;
    units = 10000;
  }
  if (!c->flat && !c->whole && units > 16 && units > c->width - c->indent - 4) {
    int64_t from = 0;
    for (int64_t i = 0; i < n; i++) {
      if (v->text[i] != '\n' && i != n - 1) continue;
      if (from > 0) {
        fsh_sb_str(&b, " +\n");
        fsh_sb_spaces(&b, c->indent + 2);
      }
      fsh_insp_quote(&b, v->text + from, i + 1 - from);
      from = i + 1;
    }
  } else fsh_insp_quote(&b, v->text, n);
  if (remaining > 0) {
    char trailer[64];
    snprintf(trailer, sizeof trailer, "... %lld more character%s", (long long)remaining, remaining > 1 ? "s" : "");
    fsh_sb_str(&b, trailer);
  }
  return fsh_sb_done(&b);
}

static int fsh_insp_below(fsh_ictx *c, char **output, int64_t n, int64_t start) {
  int64_t total = n + start;
  if (total + n > c->width) return 0;
  for (int64_t i = 0; i < n; i++) {
    total += fsh_ulen(output[i]);
    if (total > c->width) return 0;
  }
  return 1;
}

// Node's groupArrayElements: short entries of a long array in aligned columns. Gives the
// number of lines written to grouped, or 0 when the entries stay as they are.
static int64_t fsh_insp_group(fsh_ictx *c, char **output, int64_t n, int more, int numeric, char **grouped) {
  int64_t length = more ? n - 1 : n;
  int64_t total = 0, max = 0;
  int64_t *widths = fsh_rt_alloc((length + 1) * sizeof(int64_t));
  for (int64_t i = 0; i < length; i++) {
    widths[i] = fsh_insp_width(output[i]);
    total += widths[i] + 2;
    if (max < widths[i]) max = widths[i];
  }
  int64_t actual = max + 2, lines = 0;
  if (actual * 3 + c->indent < c->width && ((double)total / actual > 5 || max <= 6)) {
    double bias = sqrt(actual - (double)total / n);
    double biased = fmax(actual - 3 - bias, 1);
    double ideal = floor(sqrt(2.5 * biased * length) / biased + 0.5);
    // Node's limits: the line's width, compact times four, and fifteen.
    double most = fmin(fmin(ideal, floor((c->width - c->indent) / actual)), fmin(c->compact * 4, 15));
    int64_t columns = most > 1 ? (int64_t)most : 0;
    if (columns > 1) {
      int64_t *widest = fsh_rt_alloc(columns * sizeof(int64_t));
      for (int64_t i = 0; i < columns; i++) {
        int64_t line = 0;
        for (int64_t j = i; j < length; j += columns)
          if (widths[j] > line) line = widths[j];
        widest[i] = line + 2;
      }
      for (int64_t i = 0; i < length; i += columns) {
        int64_t end = i + columns < length ? i + columns : length;
        fsh_sb b = {0};
        int64_t j = i;
        for (; j < end - 1; j++) {
          // Pads the entry and its comma to the column's width, in UTF-16 units as JavaScript pads.
          int64_t pad = widest[j - i] + fsh_ulen(output[j]) - widths[j] - (fsh_ulen(output[j]) + 2);
          if (numeric) fsh_sb_spaces(&b, pad);
          fsh_sb_str(&b, output[j]);
          fsh_sb_str(&b, ", ");
          if (!numeric) fsh_sb_spaces(&b, pad);
        }
        if (numeric) {
          int64_t pad = widest[j - i] + fsh_ulen(output[j]) - widths[j] - 2 - fsh_ulen(output[j]);
          fsh_sb_spaces(&b, pad);
        }
        fsh_sb_str(&b, output[j]);
        grouped[lines++] = fsh_sb_done(&b);
      }
      if (more) {
        size_t m = strlen(output[n - 1]);
        grouped[lines] = fsh_rt_alloc(m + 1);
        memcpy(grouped[lines++], output[n - 1], m + 1);
      }
      fsh_rt_free(widest);
    }
  }
  fsh_rt_free(widths);
  return lines;
}

// Node's reduceToSingleString: the entries on one line when they are few and short enough,
// else one to a line.
static char *fsh_insp_reduce(fsh_ictx *c, char **output, int64_t n, const char *open, const char *close, int array, int more, int numeric, int64_t recurse) {
  int64_t entries = n;
  char **lines = output;
  char **grouped = NULL;
  if (c->whole) {
    // compact: true. The entries on one line when they fit, else one to a line, the first beside a
    // one-character brace.
    fsh_sb b = {0};
    int one = !strchr(open, '\n') && fsh_insp_below(c, output, n, 0);
    fsh_sb_str(&b, open);
    if (one || strlen(open) == 1) fsh_sb_str(&b, " ");
    else {
      fsh_sb_str(&b, "\n");
      fsh_sb_spaces(&b, c->indent + 2);
    }
    for (int64_t i = 0; i < n; i++) {
      if (i > 0 && one) fsh_sb_str(&b, ", ");
      else if (i > 0) {
        fsh_sb_str(&b, ",\n");
        fsh_sb_spaces(&b, c->indent + 2);
      }
      fsh_sb_str(&b, output[i]);
    }
    fsh_sb_str(&b, " ");
    fsh_sb_str(&b, close);
    return fsh_sb_done(&b);
  }
  if (array && n > 6 && c->compact >= 1 && !c->flat) {
    grouped = fsh_rt_alloc(n * sizeof(char *));
    int64_t made = fsh_insp_group(c, output, n, more, numeric, grouped);
    if (made > 0) {
      lines = grouped;
      n = made;
    }
  }
  fsh_sb b = {0};
  int done = 0;
  // A base of several lines, as an Error's header may be, never sits on one line with its parts.
  if (c->flat || (c->compact >= 1 && c->depth - recurse < c->compact && entries == n && !strchr(open, '\n'))) {
    int64_t start = n + c->indent + fsh_ulen(open) + 10;
    if (c->flat || fsh_insp_below(c, lines, n, start)) {
      fsh_sb joined = {0};
      for (int64_t i = 0; i < n; i++) {
        if (i > 0) fsh_sb_str(&joined, ", ");
        fsh_sb_str(&joined, lines[i]);
      }
      char *text = fsh_sb_done(&joined);
      if (!strchr(text, '\n')) {
        fsh_sb_str(&b, open);
        fsh_sb_str(&b, " ");
        fsh_sb_str(&b, text);
        fsh_sb_str(&b, " ");
        fsh_sb_str(&b, close);
        done = 1;
      }
      fsh_rt_free(text);
    }
  }
  if (!done) {
    fsh_sb_str(&b, open);
    for (int64_t i = 0; i < n; i++) {
      if (i > 0) fsh_sb_str(&b, ",");
      fsh_sb_str(&b, "\n");
      fsh_sb_spaces(&b, c->indent + 2);
      fsh_sb_str(&b, lines[i]);
    }
    fsh_sb_str(&b, "\n");
    fsh_sb_spaces(&b, c->indent);
    fsh_sb_str(&b, close);
  }
  if (grouped && lines == grouped)
    for (int64_t i = 0; i < n; i++) fsh_rt_free(grouped[i]);
  fsh_rt_free(grouped);
  return fsh_sb_done(&b);
}

static int fsh_insp_identifier(const char *key) {
  if (!((key[0] >= 'a' && key[0] <= 'z') || (key[0] >= 'A' && key[0] <= 'Z') || key[0] == '_')) return 0;
  for (const char *p = key + 1; *p; p++)
    if (!((*p >= 'a' && *p <= 'z') || (*p >= 'A' && *p <= 'Z') || (*p >= '0' && *p <= '9') || *p == '_')) return 0;
  return 1;
}

static char *fsh_insp_copy(const char *s) {
  fsh_sb b = {0};
  fsh_sb_str(&b, s);
  return fsh_sb_done(&b);
}

// A text with each line after its first indented by indent spaces.
static char *fsh_insp_indented(const char *text, int64_t indent) {
  fsh_sb b = {0};
  for (const char *p = text; *p; p++) {
    fsh_sb_put(&b, p, 1);
    if (*p == '\n') fsh_sb_spaces(&b, indent);
  }
  return fsh_sb_done(&b);
}

// A key's colon and what parts it from its value: under compact: true, a value wider than the
// line starts on a line of its own.
static void fsh_insp_colon(fsh_ictx *c, fsh_sb *b, const char *x) {
  if (!c->whole || fsh_insp_width(x) <= c->width) {
    fsh_sb_str(b, ": ");
    return;
  }
  fsh_sb_str(b, ":\n");
  fsh_sb_spaces(b, c->indent + 1);
}

// Node's formatValue and formatRaw for the kinds Fish values have.
static char *fsh_insp_value(fsh_ictx *c, fsh_insp *v, int64_t recurse) {
  if (v->kind == FSH_INSP_TEXT) return fsh_insp_copy(v->text);
  if (v->kind == FSH_INSP_STRING) return fsh_insp_string(c, v);
  if (v->kind == FSH_INSP_VARIANT) {
    // A data enum's member, as Fish prints one: its name, then its values.
    fsh_sb b = {0};
    fsh_sb_str(&b, v->text);
    if (v->count > 0) {
      fsh_sb_str(&b, "(");
      c->indent += 2;
      for (int64_t i = 0; i < v->count; i++) {
        if (i > 0) fsh_sb_str(&b, ", ");
        char *part = fsh_insp_value(c, v->items[i], recurse);
        fsh_sb_str(&b, part);
        fsh_rt_free(part);
      }
      c->indent -= 2;
      fsh_sb_str(&b, ")");
    }
    return fsh_sb_done(&b);
  }
  const char *close = v->kind == FSH_INSP_ARRAY ? "]" : "}";
  int64_t size = v->kind == FSH_INSP_OBJECT ? v->count : v->size;
  // A named Map's or Set's fields, after its entries.
  int64_t fields = 0;
  if (v->kind == FSH_INSP_MAP || v->kind == FSH_INSP_SET)
    while (fields < v->count && v->keys[v->count - 1 - fields]) fields++;
  // An Error with nothing to show beside its header is its header; past the depth, its class.
  // A header of several lines is indented to where it is written.
  if (v->error && size == 0) return fsh_insp_indented(v->text, c->indent);
  if (v->error && recurse > 2) return fsh_insp_copy(v->cut);
  // On the heap, sized to the text, a class's name or an Error's header, which may be long.
  char *text = v->error ? fsh_insp_indented(v->text, c->indent) : fsh_insp_copy(v->text);
  int64_t room = strlen(text) + 40;
  char *open = fsh_rt_alloc(room), *cut = fsh_rt_alloc(room);
  if (v->kind == FSH_INSP_ARRAY && v->length) {
    // A typed array, under its name.
    snprintf(open, room, "%s(%lld) [", text, (long long)size);
    snprintf(cut, room, "[%s]", text);
  } else if (v->kind == FSH_INSP_ARRAY) {
    strcpy(open, "[");
    strcpy(cut, "[Array]");
  } else if (v->kind == FSH_INSP_OBJECT) {
    snprintf(open, room, "%s%s{", text, v->length ? " " : "");
    snprintf(cut, room, "[%s]", v->length ? text : "Object");
  } else {
    const char *kind = v->kind == FSH_INSP_MAP ? "Map" : "Set";
    if (v->length) {
      snprintf(open, room, "%s(%lld) [%s] {", text, (long long)size, kind);
      snprintf(cut, room, "[%s [%s]]", text, kind);
    } else {
      snprintf(open, room, "%s(%lld) {", kind, (long long)size);
      snprintf(cut, room, "[%s]", kind);
    }
  }
  fsh_rt_free(text);
  int hidden = c->hidden && v->kind == FSH_INSP_ARRAY;
  if ((size == 0 && fields == 0 && !hidden) || recurse > 2) {
    fsh_sb b = {0};
    if (recurse > 2 && !(size == 0 && fields == 0 && !hidden)) fsh_sb_str(&b, cut);
    else {
      fsh_sb_str(&b, open);
      fsh_sb_str(&b, close);
    }
    fsh_rt_free(open);
    fsh_rt_free(cut);
    return fsh_sb_done(&b);
  }
  recurse++;
  c->depth = recurse;
  int64_t kept = v->kind == FSH_INSP_MAP ? (v->count - fields) / 2 : v->count - fields;
  if (c->flat && v->kind != FSH_INSP_OBJECT && kept > 3) kept = 3;
  int64_t rest = size - kept;
  char **output = fsh_rt_alloc((kept + fields + 2) * sizeof(char *));
  int64_t n = 0;
  int numeric = 1;
  c->indent += 2;
  for (int64_t i = 0; i < kept; i++) {
    if (v->kind == FSH_INSP_MAP) {
      fsh_sb b = {0};
      char *k = fsh_insp_value(c, v->items[2 * i], recurse);
      char *x = fsh_insp_value(c, v->items[2 * i + 1], recurse);
      fsh_sb_str(&b, k);
      fsh_sb_str(&b, " => ");
      fsh_sb_str(&b, x);
      fsh_rt_free(k);
      fsh_rt_free(x);
      output[n++] = fsh_sb_done(&b);
      continue;
    }
    int three = c->whole && v->kind == FSH_INSP_OBJECT;
    c->indent += three;
    char *x = fsh_insp_value(c, v->items[i], recurse);
    c->indent -= three;
    if (!v->items[i]->numeric) numeric = 0;
    if (v->kind != FSH_INSP_OBJECT) {
      output[n++] = x;
      continue;
    }
    fsh_sb b = {0};
    const char *key = v->keys[i];
    // An Error's '[cause]' and '[errors]' are written unquoted, as keys shown in brackets are.
    int64_t length = v->lengths[i];
    // An own key named __proto__ is bracketed, so it reads apart from the prototype.
    if (length == 9 && strcmp(key, "__proto__") == 0) fsh_sb_str(&b, "['__proto__']");
    else if ((fsh_insp_identifier(key) && (int64_t)strlen(key) == length) || ((v->error || v->shown) && key[0] == '[')) fsh_sb_str(&b, key);
    else fsh_insp_quote(&b, key, length);
    fsh_insp_colon(c, &b, x);
    fsh_sb_str(&b, x);
    fsh_rt_free(x);
    output[n++] = fsh_sb_done(&b);
  }
  c->indent -= 2;
  if (rest > 0) {
    char text[64];
    snprintf(text, sizeof text, "... %lld more item%s", (long long)rest, rest > 1 ? "s" : "");
    output[n++] = fsh_insp_copy(text);
  }
  c->indent += 2;
  for (int64_t i = v->count - fields; i < v->count; i++) {
    fsh_sb b = {0};
    if (fsh_insp_identifier(v->keys[i]) && (int64_t)strlen(v->keys[i]) == v->lengths[i]) fsh_sb_str(&b, v->keys[i]);
    else fsh_insp_quote(&b, v->keys[i], v->lengths[i]);
    c->indent += c->whole;
    char *x = fsh_insp_value(c, v->items[i], recurse);
    c->indent -= c->whole;
    fsh_insp_colon(c, &b, x);
    fsh_sb_str(&b, x);
    fsh_rt_free(x);
    output[n++] = fsh_sb_done(&b);
  }
  c->indent -= 2;
  // A hidden key comes after the elements; as the array is read at each entry's index, the
  // columns pad as text unless there are elements past the entries shown. Only an
  // entry past the 100th is kept out of them.
  if (hidden) {
    char text[64];
    snprintf(text, sizeof text, "[length]: %lld", (long long)size);
    output[n++] = fsh_insp_copy(text);
    if (size < n) numeric = 0;
  }
  char *result = fsh_insp_reduce(c, output, n, open, close, v->kind == FSH_INSP_ARRAY, n > 100, numeric, recurse);
  for (int64_t i = 0; i < n; i++) fsh_rt_free(output[i]);
  fsh_rt_free(output);
  fsh_rt_free(open);
  fsh_rt_free(cut);
  return result;
}

// The value as console.log prints it, the tree freed: a string on its own as it is, anything
// else laid out.
fsh_str *fsh_rt_insp_done(fsh_insp *v) {
  fsh_str *s;
  if (v->kind == FSH_INSP_STRING) s = fsh_str_of(v->text, v->length);
  else {
    fsh_ictx c = fsh_insp_defaults;
    char *text = fsh_insp_value(&c, v, 0);
    s = fsh_str_of(text, strlen(text));
    fsh_rt_free(text);
  }
  fsh_insp_free(v);
  return s;
}

// The bars of a power-assert diagram: one under each part shown left of `before`.
static int64_t fsh_power_bars(fsh_sb *b, int64_t n, const int64_t *columns, char **shown, int64_t before) {
  int64_t at = 0;
  for (int64_t i = 0; i < n && columns[i] < before; i++) {
    if (!shown[i]) continue;
    fsh_sb_spaces(b, columns[i] - at);
    fsh_sb_put(b, "|", 1);
    at = columns[i] + 1;
  }
  return at;
}

// A failing assertion's panic, as power-assert lays one out: the condition, a bar under each part
// that ran, then each part's value under it on a line of its own, rightmost first. columns[i] is
// where part i sits on the condition's line, in order, and trees[i] its value's tree, or NULL when
// it never ran. A value laid out over several lines is joined onto one.
_Noreturn void fsh_rt_panic_power(const char *at, const char *header, int64_t n, const int64_t *columns, fsh_insp **trees) {
  char **shown = fsh_rt_alloc((n > 0 ? n : 1) * (int64_t)sizeof(char *));
  for (int64_t i = 0; i < n; i++) {
    shown[i] = NULL;
    if (!trees[i]) continue;
    fsh_ictx c = fsh_insp_defaults;
    char *text = fsh_insp_value(&c, trees[i], 0);
    fsh_insp_free(trees[i]);
    char *to = text;
    for (char *from = text; *from; from++) {
      if (*from != '\n') *to++ = *from;
      else {
        *to++ = ' ';
        while (from[1] == ' ') from++;
      }
    }
    *to = 0;
    shown[i] = text;
  }
  fsh_sb b = {0};
  fsh_sb_str(&b, header);
  fsh_sb_put(&b, "\n", 1);
  fsh_power_bars(&b, n, columns, shown, INT64_MAX);
  for (int64_t i = n - 1; i >= 0; i--) {
    if (!shown[i]) continue;
    fsh_sb_put(&b, "\n", 1);
    int64_t reached = fsh_power_bars(&b, n, columns, shown, columns[i]);
    fsh_sb_spaces(&b, columns[i] - reached);
    fsh_sb_str(&b, shown[i]);
    fsh_rt_free(shown[i]);
  }
  fsh_rt_free(shown);
  char *text = fsh_sb_done(&b);
  fsh_panic_at(at);
  fsh_panic_write(text, strlen(text));
  fsh_panic_reason(text, strlen(text));
  fsh_rt_free(text);
  fsh_rt_panic("\n");
}

// A console.table cell, inspected as Node's table inspects one: on one line, a list's first 3
// entries, and an object of more than 2 keys cut to its name.
static char *fsh_table_cell(fsh_insp *v) {
  fsh_ictx c = fsh_insp_defaults;
  c.flat = 1;
  return fsh_insp_value(&c, v, v->kind == FSH_INSP_OBJECT && !v->error && v->count > 2 ? 3 : 2);
}

// A key JavaScript orders before the others: an array index, as an object's own keys list them.
static int fsh_table_index(const char *k, uint64_t *at) {
  uint64_t n = 0;
  if (!*k || (k[0] == '0' && k[1])) return 0;
  for (const char *p = k; *p; p++) {
    if (*p < '0' || *p > '9' || n > 429496729) return 0;
    n = n * 10 + (uint64_t)(*p - '0');
  }
  *at = n;
  return n < 4294967295u;
}

typedef struct {
  char **names;
  // Each column's cells by row; a row without the column leaves it empty.
  char ***cells;
  int64_t n, rows;
} fsh_table;

static int64_t fsh_table_column(fsh_table *t, const char *name) {
  for (int64_t i = 0; i < t->n; i++) if (strcmp(t->names[i], name) == 0) return i;
  t->names[t->n] = fsh_insp_copy(name);
  t->cells[t->n] = fsh_rt_alloc((t->rows + 1) * (int64_t)sizeof(char *));
  memset(t->cells[t->n], 0, (t->rows + 1) * sizeof(char *));
  return t->n++;
}

static void fsh_table_rule(fsh_sb *b, int64_t *widths, int64_t n, const char *left, const char *middle, const char *right) {
  fsh_sb_str(b, left);
  for (int64_t i = 0; i < n; i++) {
    if (i > 0) fsh_sb_str(b, middle);
    for (int64_t j = 0; j < widths[i] + 2; j++) fsh_sb_str(b, "─");
  }
  fsh_sb_str(b, right);
}

static void fsh_table_row(fsh_sb *b, fsh_table *t, int64_t *widths, int64_t row) {
  fsh_sb_str(b, "\n│ ");
  for (int64_t i = 0; i < t->n; i++) {
    const char *cell = row < 0 ? t->names[i] : t->cells[i][row] ? t->cells[i][row] : "";
    if (i > 0) fsh_sb_str(b, " │ ");
    fsh_sb_str(b, cell);
    fsh_sb_spaces(b, widths[i] - fsh_insp_width(cell));
  }
  fsh_sb_str(b, " │");
}

// console.table's text, the tree freed: an array's or object's entries as rows and their own
// keys as columns, a Map's or Set's entries by iteration, as Node's console.table lays them out.
// Anything else prints as console.log prints it.
// ponytail: rows past the tree's first 100 entries are dropped, as inspection keeps no more; give
// the tree a table's own limit if tables that long must print whole
fsh_str *fsh_rt_console_table(fsh_insp *v) {
  int collection = v->kind == FSH_INSP_MAP || v->kind == FSH_INSP_SET;
  if (!collection && v->kind != FSH_INSP_ARRAY && !(v->kind == FSH_INSP_OBJECT && !v->error)) return fsh_rt_insp_done(v);
  int64_t fields = 0;
  if (collection)
    while (fields < v->count && v->keys[v->count - 1 - fields]) fields++;
  int64_t rows = v->kind == FSH_INSP_MAP ? (v->count - fields) / 2 : v->count - fields;
  int64_t most = 3;
  for (int64_t i = 0; i < rows && !collection; i++) most += v->items[i]->count;
  fsh_table t = {fsh_rt_alloc(most * (int64_t)sizeof(char *)), fsh_rt_alloc(most * (int64_t)sizeof(char **)), 0, rows};
  int64_t index = fsh_table_column(&t, collection ? "(iteration index)" : "(index)");
  for (int64_t i = 0; i < rows; i++) {
    char number[32];
    snprintf(number, sizeof number, "%lld", (long long)i);
    t.cells[index][i] = fsh_insp_copy(v->kind == FSH_INSP_OBJECT ? v->keys[i] : number);
  }
  if (v->kind == FSH_INSP_MAP) {
    int64_t key = fsh_table_column(&t, "Key"), value = fsh_table_column(&t, "Values");
    for (int64_t i = 0; i < rows; i++) {
      t.cells[key][i] = fsh_table_cell(v->items[2 * i]);
      t.cells[value][i] = fsh_table_cell(v->items[2 * i + 1]);
    }
  } else if (v->kind == FSH_INSP_SET) {
    int64_t value = fsh_table_column(&t, "Values");
    for (int64_t i = 0; i < rows; i++) t.cells[value][i] = fsh_table_cell(v->items[i]);
  } else {
    char **values = NULL;
    for (int64_t i = 0; i < rows; i++) {
      fsh_insp *row = v->items[i];
      if (row->kind == FSH_INSP_TEXT || row->kind == FSH_INSP_STRING || row->kind == FSH_INSP_VARIANT) {
        if (!values) {
          values = fsh_rt_alloc((rows + 1) * (int64_t)sizeof(char *));
          memset(values, 0, (rows + 1) * sizeof(char *));
        }
        values[i] = fsh_table_cell(row);
        continue;
      }
      // A Map's or Set's entries are no own keys, so it fills no column.
      if (row->kind == FSH_INSP_MAP || row->kind == FSH_INSP_SET) continue;
      for (int64_t j = 0; j < row->count; j++) {
        char number[32];
        snprintf(number, sizeof number, "%lld", (long long)j);
        int64_t column = fsh_table_column(&t, row->kind == FSH_INSP_ARRAY ? number : row->keys[j]);
        t.cells[column][i] = fsh_table_cell(row->items[j]);
      }
    }
    // Array-index keys come first, in order, as JavaScript lists an object's keys.
    for (int64_t i = 2; i < t.n; i++) {
      uint64_t at, before;
      if (!fsh_table_index(t.names[i], &at)) continue;
      int64_t j = i;
      while (j > 1 && (!fsh_table_index(t.names[j - 1], &before) || before > at)) {
        char *name = t.names[j];
        char **cells = t.cells[j];
        t.names[j] = t.names[j - 1];
        t.cells[j] = t.cells[j - 1];
        t.names[j - 1] = name;
        t.cells[j - 1] = cells;
        j--;
      }
    }
    if (values) {
      t.names[t.n] = fsh_insp_copy("Values");
      t.cells[t.n++] = values;
    }
  }
  int64_t *widths = fsh_rt_alloc(t.n * (int64_t)sizeof(int64_t));
  for (int64_t i = 0; i < t.n; i++) {
    widths[i] = fsh_insp_width(t.names[i]);
    for (int64_t j = 0; j < rows; j++)
      if (t.cells[i][j] && fsh_insp_width(t.cells[i][j]) > widths[i]) widths[i] = fsh_insp_width(t.cells[i][j]);
  }
  fsh_sb b = {0};
  fsh_table_rule(&b, widths, t.n, "┌", "┬", "┐");
  fsh_table_row(&b, &t, widths, -1);
  fsh_sb_str(&b, "\n");
  fsh_table_rule(&b, widths, t.n, "├", "┼", "┤");
  for (int64_t j = 0; j < rows; j++) fsh_table_row(&b, &t, widths, j);
  fsh_sb_str(&b, "\n");
  fsh_table_rule(&b, widths, t.n, "└", "┴", "┘");
  for (int64_t i = 0; i < t.n; i++) {
    for (int64_t j = 0; j < rows; j++) fsh_rt_free(t.cells[i][j]);
    fsh_rt_free(t.cells[i]);
    fsh_rt_free(t.names[i]);
  }
  fsh_rt_free(t.cells);
  fsh_rt_free(t.names);
  fsh_rt_free(widths);
  fsh_insp_free(v);
  fsh_str *s = fsh_str_of(b.p, b.n);
  fsh_rt_free(b.p);
  return s;
}

// A tree laid out at an inspect depth. The default depth 2 starts at 0, so depth d starts
// at 2 - d, which the trees codegen builds are also cut by.
static char *fsh_insp_at(fsh_insp *v, int64_t depth, int hidden) {
  fsh_ictx c = fsh_insp_defaults;
  c.hidden = hidden;
  return fsh_insp_value(&c, v, 2 - depth);
}

// The depth an inspect tree starts at for Node's depth option: a value deeper than it is cut,
// so the default 2 starts at 0. No limit (null, Infinity or NaN) starts far enough back that no
// value reaches the cut.
int64_t fsh_rt_insp_start(double depth) {
  if (isnan(depth) || depth > 1e12) depth = 1e12;
  if (depth < -1e12) depth = -1e12;
  return 2 - (int64_t)floor(depth);
}

// Text being built for JavaScript's String(x) of a value with parts, which codegen writes in.
fsh_sb *fsh_rt_text_new(void) {
  fsh_sb *b = fsh_rt_alloc(sizeof(fsh_sb));
  memset(b, 0, sizeof *b);
  return b;
}

void fsh_rt_text_add(fsh_sb *b, fsh_str *s) {
  FSH_OPEN(s);
  fsh_sb_put(b, s->bytes, s->length);
}

void fsh_rt_text_raw(fsh_sb *b, const char *s) { fsh_sb_str(b, s); }

void fsh_rt_text_i128(fsh_sb *b, __int128 x) {
  char t[41];
  fsh_i128_digits(x, t);
  fsh_sb_str(b, t);
}

void fsh_rt_text_u128(fsh_sb *b, unsigned __int128 x) {
  char t[41];
  fsh_digits128(x, 0, t);
  fsh_sb_str(b, t);
}

void fsh_rt_text_i64(fsh_sb *b, int64_t x) {
  char t[32];
  snprintf(t, sizeof t, "%lld", (long long)x);
  fsh_sb_str(b, t);
}

void fsh_rt_text_u64(fsh_sb *b, int64_t x) {
  char t[32];
  snprintf(t, sizeof t, "%llu", (unsigned long long)x);
  fsh_sb_str(b, t);
}

void fsh_rt_text_f64(fsh_sb *b, double x) {
  char t[32];
  fsh_sb_str(b, fsh_format(x, 0, t));
}

void fsh_rt_text_f32(fsh_sb *b, float x) {
  char t[32];
  fsh_sb_str(b, fsh_format(x, 1, t));
}

fsh_str *fsh_rt_text_done(fsh_sb *b) {
  fsh_str *s = fsh_str_of(b->p ? b->p : "", b->n);
  fsh_rt_free(b->p);
  fsh_rt_free(b);
  return s;
}

// util.format's arguments as codegen describes them: a scalar's value, a string, or for a value
// with parts its String(x), as JavaScript writes it, and its inspect tree, each built only when a
// specifier may ask for it, and its JSON text when JSON can write it and %j may ask. A float's
// whole is 1 when it is an f32, written as one. A string is lent; the text, tree and JSON of a
// value with parts are the routine's to free.
// An integer too wide for 'whole', a 128-bit one or a bigint, is its exact digits in 'text'.
enum { FSH_FARG_STRING, FSH_FARG_INT, FSH_FARG_UINT, FSH_FARG_FLOAT, FSH_FARG_BOOL, FSH_FARG_NULL, FSH_FARG_PARTS, FSH_FARG_DIGITS, FSH_FARG_BIGINT };

typedef struct {
  int32_t kind;
  int64_t whole;
  double number;
  fsh_str *text;
  fsh_insp *tree;
  fsh_str *json;
} fsh_farg;

static void fsh_farg_number(fsh_sb *b, double x) {
  char t[32];
  fsh_sb_str(b, fsh_rt_format_f64(x, t));
}

// A scalar as console.log prints it on its own.
static void fsh_farg_plain(fsh_sb *b, fsh_farg *a) {
  char t[32];
  // Only these kinds carry text; a number's `text` is never written, and reading it would branch
  // on uninitialized memory.
  fsh_str *text = a->kind == FSH_FARG_STRING || a->kind == FSH_FARG_DIGITS || a->kind == FSH_FARG_BIGINT ? a->text : NULL;
  FSH_OPEN(text);
  switch (a->kind) {
    case FSH_FARG_STRING: fsh_sb_put(b, text->bytes, text->length); break;
    case FSH_FARG_INT: snprintf(t, sizeof t, "%lld", (long long)a->whole); fsh_sb_str(b, t); break;
    case FSH_FARG_UINT: snprintf(t, sizeof t, "%llu", (unsigned long long)a->whole); fsh_sb_str(b, t); break;
    case FSH_FARG_FLOAT:
      if (a->whole) fsh_sb_str(b, fsh_rt_format_f32((float)a->number, t));
      else fsh_farg_number(b, a->number);
      break;
    case FSH_FARG_BOOL: fsh_sb_str(b, a->whole ? "true" : "false"); break;
    case FSH_FARG_DIGITS: fsh_sb_put(b, text->bytes, text->length); break;
    case FSH_FARG_BIGINT: fsh_sb_put(b, text->bytes, text->length); fsh_sb_str(b, "n"); break;
    default: fsh_sb_str(b, "null"); break;
  }
}

// An argument inspected at a depth: a string quoted, a value with parts laid out.
static void fsh_farg_inspect(fsh_sb *b, fsh_farg *a, int64_t depth, int hidden) {
  if (a->kind != FSH_FARG_STRING && a->kind != FSH_FARG_PARTS) {
    fsh_farg_plain(b, a);
    return;
  }
  fsh_insp *quoted = a->kind == FSH_FARG_STRING ? fsh_rt_insp_string(a->text) : NULL;
  char *text = fsh_insp_at(quoted ? quoted : a->tree, depth, hidden);
  fsh_sb_str(b, text);
  fsh_rt_free(text);
  if (quoted) fsh_insp_free(quoted);
}

// An argument as String(x) gives it, for parseInt and parseFloat to read.
static fsh_str *fsh_farg_string(fsh_farg *a) {
  if (a->kind == FSH_FARG_STRING || a->kind == FSH_FARG_PARTS) {
    fsh_rt_str_retain(a->text);
    return a->text;
  }
  fsh_sb b = {0};
  if (a->kind == FSH_FARG_FLOAT) {
    char t[32];
    fsh_sb_str(&b, fsh_format(a->number, (int)a->whole, t));
  } else fsh_farg_plain(&b, a);
  fsh_str *s = fsh_str_of(b.p, b.n);
  fsh_rt_free(b.p);
  return s;
}

// JavaScript's parseInt with no radix, as a double: digits after white space, a sign and '0x',
// NaN when none start the text, -0 for a negative zero.
static double fsh_js_parse_int(fsh_str *s) {
  FSH_OPEN(s);
  const unsigned char *p = (const unsigned char *)s->bytes;
  int64_t n = s->length, i = fsh_js_skip(p, n);
  int negative = i < n && p[i] == '-';
  if (i < n && (p[i] == '-' || p[i] == '+')) i++;
  int hex = i + 1 < n && p[i] == '0' && (p[i + 1] == 'x' || p[i + 1] == 'X');
  if (hex) i += 2;
  int64_t start = i;
  double v = 0;
  if (hex) {
    for (; i < n && fsh_digit(p[i]) < 16; i++) v = v * 16 + fsh_digit(p[i]);
  } else {
    while (i < n && p[i] >= '0' && p[i] <= '9') i++;
    if (i > start) v = fsh_js_strtod(p + start, i - start);
  }
  if (i == start) return NAN;
  return negative ? -v : v;
}

// What %d, %i and %f write: Number(x), parseInt(String(x)) and parseFloat(String(x)), an
// integer written as Fish writes it.
static void fsh_farg_numeric(fsh_sb *b, fsh_farg *a, char spec) {
  // Node writes a bigint's %d and %i with its 'n', and %f as the number it reads.
  if (a->kind == FSH_FARG_INT || a->kind == FSH_FARG_UINT || a->kind == FSH_FARG_DIGITS || (a->kind == FSH_FARG_BIGINT && spec != 'f')) {
    fsh_farg_plain(b, a);
    return;
  }
  if (spec == 'd' && a->kind == FSH_FARG_FLOAT) {
    fsh_farg_plain(b, a);
    return;
  }
  double x = NAN;
  if (spec == 'd' && a->kind != FSH_FARG_STRING && a->kind != FSH_FARG_PARTS) {
    x = a->kind == FSH_FARG_BOOL ? (double)a->whole : 0;
  } else {
    fsh_str *text = a->kind == FSH_FARG_BIGINT ? (fsh_rt_str_retain(a->text), a->text) : fsh_farg_string(a);
    double read;
    if (spec == 'd') x = fsh_rt_parse_number(text, &read) ? read : NAN;
    else if (spec == 'f') x = fsh_rt_parse_float(text, &read) ? read : NAN;
    else x = fsh_js_parse_int(text);
    fsh_rt_str_release(text);
  }
  fsh_farg_number(b, x);
}

// What %j writes: JSON.stringify's text, a scalar's written here. A bigint, which JavaScript
// throws for, and a value JSON can't write, which only a format read at run time can give %j,
// give 0.
static int fsh_farg_json(fsh_sb *b, fsh_farg *a) {
  if (a->kind == FSH_FARG_BIGINT || (a->kind == FSH_FARG_PARTS && !a->json)) return 0;
  fsh_str *text = a->kind == FSH_FARG_PARTS ? a->json : NULL;
  FSH_OPEN(text);
  if (text) fsh_sb_put(b, text->bytes, text->length);
  else if (a->kind == FSH_FARG_STRING || (a->kind == FSH_FARG_FLOAT && !isfinite(a->number))) {
    fsh_json_out *w = fsh_rt_json_new();
    if (a->kind == FSH_FARG_STRING) fsh_rt_json_string(w, a->text);
    else fsh_rt_json_raw(w, "null", 4);
    fsh_sb_put(b, w->bytes, w->length);
    fsh_rt_free(w->bytes);
    fsh_rt_free(w);
  } else fsh_farg_plain(b, a);
  return 1;
}

// The texts and trees described arguments hold.
static void fsh_fargs_free(fsh_farg *args, int64_t n) {
  for (int64_t i = 0; i < n; i++) {
    if (args[i].kind != FSH_FARG_PARTS && args[i].kind != FSH_FARG_DIGITS && args[i].kind != FSH_FARG_BIGINT) continue;
    if (args[i].text) fsh_rt_str_release(args[i].text);
    if (args[i].tree) fsh_insp_free(args[i].tree);
    if (args[i].kind == FSH_FARG_PARTS && args[i].json) fsh_rt_str_release(args[i].json);
  }
}

// util.inspect and console.dir: the tree starts at `start`, as fsh_rt_insp_start
// gives it, and is laid out by compact, `whole` being `compact: true`, and breakLength.
fsh_str *fsh_rt_inspect_with(fsh_farg *a, int64_t start, double compact, int32_t whole, double width) {
  fsh_sb b = {0};
  if (a->kind != FSH_FARG_STRING && a->kind != FSH_FARG_PARTS) fsh_farg_plain(&b, a);
  else {
    fsh_ictx c = {0, 0, 0, compact, whole, width, 0};
    fsh_insp *quoted = a->kind == FSH_FARG_STRING ? fsh_rt_insp_string(a->text) : NULL;
    char *text = fsh_insp_value(&c, quoted ? quoted : a->tree, start);
    fsh_sb_str(&b, text);
    fsh_rt_free(text);
    if (quoted) fsh_insp_free(quoted);
  }
  fsh_fargs_free(a, 1);
  fsh_str *s = fsh_str_of(b.p ? b.p : "", b.n);
  fsh_rt_free(b.p);
  return s;
}

// A port of Node's formatWithOptionsInternal: with a string first and more after it, each
// specifier takes the next argument while one is left, %% is a percent sign, and any other letter stays as written; the
// arguments left are appended after spaces, strings as they are and anything else inspected.
// %j writes JSON.stringify's text, and panics where the format was called for a value it has none for.
fsh_str *fsh_rt_format(fsh_farg *args, int64_t n, const char *where) {
  fsh_sb b = {0};
  int64_t a = 0;
  const char *join = "";
  fsh_str *format = n > 1 && args[0].kind == FSH_FARG_STRING ? args[0].text : NULL;
  FSH_OPEN(format);
  if (format) {
    const char *f = format->bytes;
    int64_t length = format->length, last = 0;
    for (int64_t i = 0; i < length - 1; i++) {
      if (f[i] != '%') continue;
      char next = f[++i];
      if (next == '%') {
        fsh_sb_put(&b, f + last, i - last);
        last = i + 1;
        continue;
      }
      if (a + 1 == n || next == 0 || !strchr("sdifoOcj", next)) continue;
      fsh_farg *x = &args[++a];
      if (last != i - 1) fsh_sb_put(&b, f + last, i - 1 - last);
      if (next == 'j') {
        if (!fsh_farg_json(&b, x)) {
          int big = x->kind == FSH_FARG_BIGINT;
          fsh_rt_free(b.p);
          fsh_fargs_free(args, n);
          fsh_panic_at(where);
          fsh_rt_panic(big ? "'%j' was given a bigint, which JSON has no number for\n" : "'%j' was given a value JSON can't write; give it '@derive(Json)' or format it with '%o'\n");
        }
      } else if (next == 's') {
        if (x->kind == FSH_FARG_PARTS) fsh_farg_inspect(&b, x, 0, 0);
        else fsh_farg_plain(&b, x);
      } else if (next == 'o') fsh_farg_inspect(&b, x, 4, 1);
      else if (next == 'O') fsh_farg_inspect(&b, x, 2, 0);
      else if (next != 'c') fsh_farg_numeric(&b, x, next);
      last = i + 1;
    }
    if (last != 0) {
      a++;
      join = " ";
      if (last < length) fsh_sb_put(&b, f + last, length - last);
    }
  }
  for (; a < n; a++) {
    fsh_sb_str(&b, join);
    join = " ";
    if (args[a].kind == FSH_FARG_STRING) fsh_farg_plain(&b, &args[a]);
    else fsh_farg_inspect(&b, &args[a], 2, 0);
  }
  fsh_fargs_free(args, n);
  fsh_str *s = fsh_str_of(b.p ? b.p : "", b.n);
  fsh_rt_free(b.p);
  return s;
}
