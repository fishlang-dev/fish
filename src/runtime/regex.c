// Regexes: programs compiled while compiling (src/regex.fsh), run over a string's UTF-16 code
// units. A pattern without backreferences or lookaround runs on a Pike VM, linear in the input;
// one with them on a backtracking VM over the same program.

enum { RX_MATCH, RX_CHAR, RX_ANY, RX_ANY_ALL, RX_SET, RX_SPLIT, RX_JUMP, RX_SAVE, RX_ASSERT, RX_RESET, RX_MARK, RX_CHECK, RX_BACKREF, RX_LOOK, RX_LOOK_END };
#define RX_BACKWARD 32
#define RX_HEADER 4

typedef struct {
  const int32_t *code;
  const uint16_t *in;
  int64_t n;
  int unicode;
  int32_t slots;
  struct fsh_rx_scratch *scratch;
} fsh_rx;

static int fsh_rx_line(uint32_t c) { return c == '\n' || c == '\r' || c == 0x2028 || c == 0x2029; }

// The character at pos, and its width in units: a surrogate pair is one under 'u'.
static uint32_t fsh_rx_at(const fsh_rx *r, int64_t pos, int64_t *width) {
  uint32_t c = r->in[pos];
  *width = 1;
  if (r->unicode && c >= 0xD800 && c <= 0xDBFF && pos + 1 < r->n && r->in[pos + 1] >= 0xDC00 && r->in[pos + 1] <= 0xDFFF) {
    *width = 2;
    return 0x10000 + ((c - 0xD800) << 10) + (r->in[pos + 1] - 0xDC00);
  }
  return c;
}

// The character ending at pos, read backwards inside a lookbehind.
static uint32_t fsh_rx_before(const fsh_rx *r, int64_t pos, int64_t *width) {
  uint32_t c = r->in[pos - 1];
  *width = 1;
  if (r->unicode && c >= 0xDC00 && c <= 0xDFFF && pos >= 2 && r->in[pos - 2] >= 0xD800 && r->in[pos - 2] <= 0xDBFF) {
    *width = 2;
    return 0x10000 + ((r->in[pos - 2] - 0xD800) << 10) + (c - 0xDC00);
  }
  return c;
}

static int fsh_rx_in_set(const int32_t *ranges, int32_t count, uint32_t c) {
  int32_t lo = 0, hi = count - 1;
  while (lo <= hi) {
    int32_t mid = (lo + hi) / 2;
    if (c < (uint32_t)ranges[mid * 2]) hi = mid - 1;
    else if (c > (uint32_t)ranges[mid * 2 + 1]) lo = mid + 1;
    else return 1;
  }
  return 0;
}

static int fsh_rx_word(const fsh_rx *r, int64_t pos, int folds) {
  if (pos < 0 || pos >= r->n) return 0;
  uint32_t c = r->in[pos];
  return (c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c == '_' || (folds && (c == 0x17F || c == 0x212A));
}

static int fsh_rx_assert(const fsh_rx *r, const int32_t *op, int64_t pos) {
  switch (op[1]) {
    case 0: return pos == 0 || (op[2] && fsh_rx_line(r->in[pos - 1]));
    case 1: return pos == r->n || (op[2] && fsh_rx_line(r->in[pos]));
    case 2: return fsh_rx_word(r, pos - 1, op[3]) != fsh_rx_word(r, pos, op[3]);
    default: return fsh_rx_word(r, pos - 1, op[3]) == fsh_rx_word(r, pos, op[3]);
  }
}

// How many words an instruction takes.
static int32_t fsh_rx_size(const int32_t *op) {
  switch (op[0] & ~RX_BACKWARD) {
    case RX_MATCH: case RX_ANY: case RX_ANY_ALL: case RX_LOOK_END: return 1;
    case RX_CHAR: case RX_JUMP: case RX_SAVE: case RX_MARK: case RX_CHECK: return 2;
    case RX_SPLIT: case RX_RESET: case RX_LOOK: return 3;
    case RX_ASSERT: return 4;
    case RX_SET: return 2 + op[1] * 2;
    default: return 3 + op[2];
  }
}

// Whether a one-character instruction takes c.
static int fsh_rx_takes(const int32_t *op, uint32_t c) {
  switch (op[0] & ~RX_BACKWARD) {
    case RX_CHAR: return c == (uint32_t)op[1];
    case RX_ANY: return !fsh_rx_line(c);
    case RX_ANY_ALL: return 1;
    default: return fsh_rx_in_set(op + 2, op[1], c);
  }
}

// The Pike VM: every thread steps over a character together, in priority order, so the first
// to match beats those after it, as a backtracking matcher would find it first.
typedef struct {
  int32_t count;
  int32_t *pcs;
  int64_t *slots;
  int64_t stamp;
} fsh_rx_list;

// Follows the steps that take no character from pc, in priority order, putting each thread that
// reaches one that does on the list. A slot a step sets is put back once what follows it is
// explored, by a frame below it on the work stack, so nothing recurses on the C stack.
typedef struct {
  int32_t pc;
  int32_t slot;
  int64_t old;
} fsh_rx_work;

static void fsh_rx_add(fsh_rx *r, fsh_rx_list *l, int64_t *marks, int32_t start, int64_t pos, int64_t *slots, fsh_rx_work *work) {
  int64_t top = 0;
  work[top++] = (fsh_rx_work){start, -1, 0};
  while (top > 0) {
    fsh_rx_work w = work[--top];
    if (w.slot >= 0) {
      slots[w.slot] = w.old;
      continue;
    }
    int32_t pc = w.pc;
    if (marks[pc] == l->stamp) continue;
    marks[pc] = l->stamp;
    const int32_t *op = r->code + pc;
    switch (op[0]) {
      case RX_JUMP:
        work[top++] = (fsh_rx_work){op[1], -1, 0};
        break;
      case RX_SPLIT:
        work[top++] = (fsh_rx_work){op[2], -1, 0};
        work[top++] = (fsh_rx_work){op[1], -1, 0};
        break;
      case RX_SAVE:
      case RX_MARK: {
        int32_t k = op[0] == RX_SAVE ? op[1] : r->code[0] * 2 + op[1];
        work[top++] = (fsh_rx_work){0, k, slots[k]};
        slots[k] = pos;
        work[top++] = (fsh_rx_work){pc + 2, -1, 0};
        break;
      }
      case RX_CHECK:
        if (slots[r->code[0] * 2 + op[1]] != pos) work[top++] = (fsh_rx_work){pc + 2, -1, 0};
        break;
      case RX_RESET:
        for (int32_t k = op[1] * 2; k < op[2] * 2; k++) {
          work[top++] = (fsh_rx_work){0, k, slots[k]};
          slots[k] = -1;
        }
        work[top++] = (fsh_rx_work){pc + 3, -1, 0};
        break;
      case RX_ASSERT:
        if (fsh_rx_assert(r, op, pos)) work[top++] = (fsh_rx_work){pc + 4, -1, 0};
        break;
      default:
        l->pcs[l->count] = pc;
        memcpy(l->slots + (int64_t)l->count * r->slots, slots, r->slots * sizeof(int64_t));
        l->count++;
    }
  }
}

// The Pike VM's buffers, made at a string's first search and kept for the searches after it.
// Marks are stamped by list, and stamps keep counting across searches, so none is cleared.
typedef struct fsh_rx_scratch {
  fsh_rx_work *work;
  int64_t *marks;
  int64_t stamp;
  int32_t *pcs[2];
  int64_t *slots[2];
  int64_t *start;
} fsh_rx_scratch;

static fsh_rx_scratch *fsh_rx_scratch_of(fsh_rx *r) {
  if (r->scratch) return r->scratch;
  // Each instruction is at most one thread in a list, and is followed at most once per list,
  // so the work stack holds at most what every instruction pushes.
  int32_t size = r->code[3], count = 0;
  int64_t room = 1;
  for (int32_t pc = RX_HEADER; pc < size; pc += fsh_rx_size(r->code + pc)) {
    const int32_t *op = r->code + pc;
    room += op[0] == RX_RESET ? (op[2] - op[1]) * 2 + 1 : 2;
    count++;
  }
  fsh_rx_scratch *sc = fsh_rt_alloc(sizeof(fsh_rx_scratch));
  sc->work = fsh_rt_alloc(room * sizeof(fsh_rx_work));
  sc->marks = fsh_rt_alloc(size * sizeof(int64_t));
  for (int32_t k = 0; k < size; k++) sc->marks[k] = -1;
  sc->stamp = 0;
  for (int k = 0; k < 2; k++) {
    sc->pcs[k] = fsh_rt_alloc(count * sizeof(int32_t));
    sc->slots[k] = fsh_rt_alloc((int64_t)count * r->slots * sizeof(int64_t));
  }
  sc->start = fsh_rt_alloc(r->slots * sizeof(int64_t));
  r->scratch = sc;
  return sc;
}

// From the index from, or only at it when anchored, as a sticky regex is.
static int fsh_rx_pike(fsh_rx *r, int64_t from, int anchored, int64_t *out) {
  fsh_rx_scratch *sc = fsh_rx_scratch_of(r);
  fsh_rx_work *work = sc->work;
  int64_t *marks = sc->marks, *start = sc->start;
  fsh_rx_list lists[2];
  for (int k = 0; k < 2; k++) {
    lists[k].count = 0;
    lists[k].pcs = sc->pcs[k];
    lists[k].slots = sc->slots[k];
  }
  int sticky = anchored, matched = 0;
  int64_t stamp = sc->stamp;
  fsh_rx_list *now = &lists[0], *next = &lists[1];
  now->stamp = stamp++;
  for (int64_t pos = from;;) {
    if (!matched && (pos == from || !sticky)) {
      for (int32_t k = 0; k < r->slots; k++) start[k] = -1;
      fsh_rx_add(r, now, marks, RX_HEADER, pos, start, work);
    }
    if (now->count == 0 && (matched || sticky || pos >= r->n)) break;
    int64_t width = 1;
    uint32_t c = pos < r->n ? fsh_rx_at(r, pos, &width) : 0;
    next->count = 0;
    next->stamp = stamp++;
    for (int32_t t = 0; t < now->count; t++) {
      int32_t pc = now->pcs[t];
      int64_t *slots = now->slots + (int64_t)t * r->slots;
      const int32_t *op = r->code + pc;
      if (op[0] == RX_MATCH) {
        matched = 1;
        memcpy(out, slots, r->code[0] * 2 * sizeof(int64_t));
        break;
      }
      if (pos < r->n && fsh_rx_takes(op, c)) fsh_rx_add(r, next, marks, pc + fsh_rx_size(op), pos + width, slots, work);
    }
    fsh_rx_list *swap = now;
    now = next;
    next = swap;
    if (pos >= r->n) break;
    pos += width;
  }
  sc->stamp = stamp;
  return matched;
}

// The backtracking VM, for backreferences and lookaround: choices and the slots each step
// changed go on one stack, so failing undoes them in order.
// A frame with pc -1 restores slot to pos when popped; any other is a choice to resume.
typedef struct {
  int64_t pc;
  int64_t pos;
  int64_t slot;
} fsh_rx_frame;

typedef struct {
  fsh_rx_frame *at;
  int64_t count, room;
} fsh_rx_stack;

static void fsh_rx_push(fsh_rx_stack *s, int64_t pc, int64_t pos, int64_t slot) {
  if (s->count == s->room) {
    s->room = s->room ? s->room * 2 : 64;
    fsh_rx_frame *grown = fsh_rt_alloc(s->room * sizeof(fsh_rx_frame));
    if (s->at) memcpy(grown, s->at, s->count * sizeof(fsh_rx_frame));
    fsh_rt_free(s->at);
    s->at = grown;
  }
  s->at[s->count++] = (fsh_rx_frame){pc, pos, slot};
}

// What a character folds to, for a backreference that ignores case: its pair in the table the
// program carries, or itself.
static int64_t fsh_rx_fold(const int32_t *table, int64_t c) {
  if (!table) return c;
  int32_t lo = 0, hi = table[0] - 1;
  while (lo <= hi) {
    int32_t mid = (lo + hi) / 2;
    if (c < table[1 + mid * 2]) hi = mid - 1;
    else if (c > table[1 + mid * 2]) lo = mid + 1;
    else return table[2 + mid * 2];
  }
  return c;
}

// Runs from pc at pos until a MATCH or LOOK_END, which gives 1, or until every choice made
// since floor fails, which gives 0 with the slots as they were.
static int fsh_rx_run(fsh_rx *r, fsh_rx_stack *s, int64_t *slots, int64_t pc, int64_t pos, int64_t *end) {
  int64_t floor = s->count;
  const int32_t *table = r->code[2] & 8 ? r->code + r->code[3] : NULL;
  for (;;) {
    const int32_t *op = r->code + pc;
    int back = op[0] & RX_BACKWARD;
    int fails = 0;
    switch (op[0] & ~RX_BACKWARD) {
      case RX_MATCH:
      case RX_LOOK_END:
        *end = pos;
        return 1;
      case RX_CHAR: case RX_ANY: case RX_ANY_ALL: case RX_SET: {
        int64_t width;
        if (back ? pos <= 0 : pos >= r->n) fails = 1;
        else {
          uint32_t c = back ? fsh_rx_before(r, pos, &width) : fsh_rx_at(r, pos, &width);
          if (fsh_rx_takes(op, c)) {
            pos += back ? -width : width;
            pc += fsh_rx_size(op);
          } else fails = 1;
        }
        break;
      }
      case RX_JUMP:
        pc = op[1];
        break;
      case RX_SPLIT:
        fsh_rx_push(s, op[2], pos, 0);
        pc = op[1];
        break;
      case RX_SAVE:
      case RX_MARK: {
        int32_t k = (op[0] & ~RX_BACKWARD) == RX_SAVE ? op[1] : r->code[0] * 2 + op[1];
        fsh_rx_push(s, -1, slots[k], k);
        slots[k] = pos;
        pc += 2;
        break;
      }
      case RX_CHECK:
        if (slots[r->code[0] * 2 + op[1]] == pos) fails = 1;
        else pc += 2;
        break;
      case RX_RESET:
        for (int32_t k = op[1] * 2; k < op[2] * 2; k++) {
          fsh_rx_push(s, -1, slots[k], k);
          slots[k] = -1;
        }
        pc += 3;
        break;
      case RX_ASSERT:
        if (fsh_rx_assert(r, op, pos)) pc += 4;
        else fails = 1;
        break;
      case RX_BACKREF: {
        // Every group of a name is tried in turn; the one that took part is matched again.
        int64_t from = -1, to = -1;
        for (int32_t g = 0; g < op[2]; g++) {
          if (slots[op[3 + g] * 2] >= 0 && slots[op[3 + g] * 2 + 1] >= 0) {
            from = slots[op[3 + g] * 2];
            to = slots[op[3 + g] * 2 + 1];
          }
        }
        int64_t length = from < 0 ? 0 : to - from;
        if (back ? pos - length < 0 : pos + length > r->n) {
          fails = 1;
          break;
        }
        int64_t at = back ? pos - length : pos;
        // Ignoring case under 'u', characters are compared whole, a surrogate pair as one.
        for (int64_t k = 0; k < length && !fails;) {
          int64_t wa = 1, wb = 1;
          uint32_t a = r->in[from + k], b = r->in[at + k];
          if (op[1] && r->unicode) {
            a = fsh_rx_at(r, from + k, &wa);
            b = fsh_rx_at(r, at + k, &wb);
          }
          if (wa != wb || (a != b && !(op[1] && fsh_rx_fold(table, a) == fsh_rx_fold(table, b)))) fails = 1;
          k += wa;
        }
        if (!fails) {
          pos = back ? pos - length : pos + length;
          pc += fsh_rx_size(op);
        }
        break;
      }
      case RX_LOOK: {
        // A lookaround matches its body where it stands, and keeps no choice from inside it.
        int64_t mark = s->count, ignored;
        int ok = fsh_rx_run(r, s, slots, pc + 3, pos, &ignored);
        if (op[1]) {
          // A negative one undoes what its body set.
          while (s->count > mark) {
            fsh_rx_frame f = s->at[--s->count];
            if (f.pc == -1) slots[f.slot] = f.pos;
          }
          ok = !ok;
        } else if (ok) {
          int64_t kept = mark;
          for (int64_t k = mark; k < s->count; k++) if (s->at[k].pc == -1) s->at[kept++] = s->at[k];
          s->count = kept;
        }
        if (ok) pc = op[2];
        else fails = 1;
        break;
      }
    }
    if (!fails) continue;
    // Undo back to the last choice since floor, and take it; with none, this run fails.
    for (;;) {
      if (s->count == floor) return 0;
      fsh_rx_frame f = s->at[--s->count];
      if (f.pc == -1) slots[f.slot] = f.pos;
      else {
        pc = f.pc;
        pos = f.pos;
        break;
      }
    }
  }
}

static int fsh_rx_backtrack(fsh_rx *r, int64_t from, int anchored, int64_t *out) {
  int64_t *slots = fsh_rt_alloc(r->slots * sizeof(int64_t));
  fsh_rx_stack s = {NULL, 0, 0};
  int matched = 0, sticky = anchored;
  for (int64_t start = from; start <= r->n && !matched; ) {
    for (int32_t k = 0; k < r->slots; k++) slots[k] = -1;
    int64_t end;
    matched = fsh_rx_run(r, &s, slots, RX_HEADER, start, &end);
    s.count = 0;
    if (sticky || start >= r->n) break;
    int64_t width = 1;
    fsh_rx_at(r, start, &width);
    start += width;
  }
  if (matched) memcpy(out, slots, r->code[0] * 2 * sizeof(int64_t));
  fsh_rt_free(s.at);
  fsh_rt_free(slots);
  return matched;
}

// A string's UTF-16 code units, which matching and match positions count in.
static uint16_t *fsh_rx_units(fsh_str *s, int64_t *count) {
  FSH_OPEN(s);
  const unsigned char *p = s ? (const unsigned char *)s->bytes : NULL;
  int64_t n = s ? s->length : 0, k = 0;
  uint16_t *out = fsh_rt_alloc((n + 1) * sizeof(uint16_t));
  for (int64_t i = 0; i < n;) {
    uint32_t c = p[i];
    int w = c < 0x80 ? 1 : c < 0xE0 ? 2 : c < 0xF0 ? 3 : 4;
    if (w == 2) c = ((c & 0x1F) << 6) | (p[i + 1] & 0x3F);
    else if (w == 3) c = ((c & 0x0F) << 12) | ((p[i + 1] & 0x3F) << 6) | (p[i + 2] & 0x3F);
    else if (w == 4) c = ((c & 0x07) << 18) | ((p[i + 1] & 0x3F) << 12) | ((p[i + 2] & 0x3F) << 6) | (p[i + 3] & 0x3F);
    i += w;
    if (c >= 0x10000) {
      c -= 0x10000;
      out[k++] = 0xD800 + (c >> 10);
      out[k++] = 0xDC00 + (c & 0x3FF);
    } else out[k++] = c;
  }
  *count = k;
  return out;
}

static void fsh_rx_open(fsh_rx *r, const int32_t *code, fsh_str *s) {
  r->code = code;
  r->unicode = code[2] & 1;
  r->slots = code[0] * 2 + code[1];
  r->in = fsh_rx_units(s, &r->n);
  r->scratch = NULL;
}

static void fsh_rx_close(fsh_rx *r) {
  fsh_rx_scratch *sc = r->scratch;
  if (sc) {
    for (int k = 0; k < 2; k++) {
      fsh_rt_free(sc->pcs[k]);
      fsh_rt_free(sc->slots[k]);
    }
    fsh_rt_free(sc->start);
    fsh_rt_free(sc->marks);
    fsh_rt_free(sc->work);
    fsh_rt_free(sc);
  }
  fsh_rt_free((void *)r->in);
}

static int fsh_rx_find(fsh_rx *r, int64_t from, int anchored, int64_t *out) {
  return r->code[2] & 4 ? fsh_rx_backtrack(r, from, anchored, out) : fsh_rx_pike(r, from, anchored, out);
}

// Matches a regex against s, writing each group's start and end, in code units or -1, to out,
// which holds two words per group, the whole match first.
// Matching starts at code unit 'from', as JavaScript's does at lastIndex: a position below 0
// counts as 0, and one past the end matches nothing.
int fsh_rt_regex_match_at(const int32_t *code, fsh_str *s, int64_t from, int64_t *out) {
  fsh_rx r;
  fsh_rx_open(&r, code, s);
  if (from < 0) from = 0;
  int matched = from <= r.n && fsh_rx_find(&r, from, code[2] & 2, out);
  fsh_rx_close(&r);
  return matched;
}

int fsh_rt_regex_match(const int32_t *code, fsh_str *s, int64_t *out) {
  return fsh_rt_regex_match_at(code, s, 0, out);
}

int fsh_rt_regex_test_at(const int32_t *code, fsh_str *s, int64_t from) {
  int64_t *out = fsh_rt_alloc(code[0] * 2 * sizeof(int64_t));
  int matched = fsh_rt_regex_match_at(code, s, from, out);
  fsh_rt_free(out);
  return matched;
}

int fsh_rt_regex_test(const int32_t *code, fsh_str *s) {
  return fsh_rt_regex_test_at(code, s, 0);
}

// Where the next search goes after an empty match at i: one character on, a surrogate pair
// whole under 'u', as AdvanceStringIndex says.
static int64_t fsh_rx_advance(const fsh_rx *r, int64_t i) {
  if (i >= r->n) return i + 1;
  int64_t width = 1;
  fsh_rx_at(r, i, &width);
  return i + width;
}

// The matches of a regex in one string, the first or with 'g' each in turn, and a string
// built from the text between them and what replaces each.
typedef struct {
  fsh_rx r;
  fsh_str *s;
  int64_t *out;
  int64_t at, last;
  int global, done;
  char *built;
  int64_t length, room;
} fsh_rx_iter;

fsh_rx_iter *fsh_rt_regex_iter(const int32_t *code, fsh_str *s, int32_t global) {
  fsh_rx_iter *it = fsh_rt_alloc(sizeof(fsh_rx_iter));
  fsh_rx_open(&it->r, code, s);
  it->s = s;
  it->out = fsh_rt_alloc(code[0] * 2 * sizeof(int64_t));
  it->at = it->last = 0;
  it->global = global < 0 ? (code[2] & 32) != 0 : global;
  it->done = 0;
  it->built = NULL;
  it->length = it->room = 0;
  return it;
}

int fsh_rt_regex_next(fsh_rx_iter *it) {
  if (it->done || it->at > it->r.n || !fsh_rx_find(&it->r, it->at, it->r.code[2] & 2, it->out)) {
    it->done = 1;
    return 0;
  }
  it->at = it->out[1] == it->out[0] ? fsh_rx_advance(&it->r, it->out[1]) : it->out[1];
  if (!it->global) it->done = 1;
  return 1;
}

int64_t *fsh_rt_regex_slots(fsh_rx_iter *it) { return it->out; }

// The text a group took, or null when it took none.
fsh_str *fsh_rt_regex_capture(fsh_rx_iter *it, int64_t group) {
  int64_t from = it->out[group * 2], to = it->out[group * 2 + 1];
  return from < 0 ? NULL : fsh_rt_str_slice(it->s, from, to, 1);
}

static void fsh_rx_append(fsh_rx_iter *it, const char *bytes, int64_t n) {
  if (it->length + n > it->room) {
    int64_t room = (it->length + n) * 2 + 16;
    char *grown = fsh_rt_alloc(room);
    if (it->built) memcpy(grown, it->built, it->length);
    fsh_rt_free(it->built);
    it->built = grown;
    it->room = room;
  }
  memcpy(it->built + it->length, bytes, n);
  it->length += n;
}

static void fsh_rx_append_str(fsh_rx_iter *it, fsh_str *s) {
  FSH_OPEN(s);
  if (s) fsh_rx_append(it, s->bytes, s->length);
}

// The units from..to of the string matched, appended as WTF-8.
static void fsh_rx_append_units(fsh_rx_iter *it, int64_t from, int64_t to) {
  if (from >= to) return;
  fsh_str *part = fsh_rt_str_slice(it->s, from, to, 1);
  fsh_rx_append_str(it, part);
  fsh_rt_str_release(part);
}

// Before a match's replacement goes the text since the last one.
void fsh_rt_regex_put(fsh_rx_iter *it, fsh_str *replacement) {
  fsh_rx_append_units(it, it->last, it->out[0]);
  fsh_rx_append_str(it, replacement);
  it->last = it->out[1];
}

// A group's number for $<name>, from the names the program lists after its instructions.
static int64_t fsh_rx_named(const fsh_rx_iter *it, const unsigned char *name, int64_t n) {
  const int32_t *code = it->r.code;
  if (!(code[2] & 16)) return -1;
  const int32_t *p = code + code[3] + (code[2] & 8 ? 1 + code[code[3]] * 2 : 0);
  int64_t found = -1;
  for (int32_t k = 0, count = *p++; k < count; k++) {
    int32_t group = *p++, length = *p++;
    int same = length == n;
    for (int32_t j = 0; j < length; j++) same = same && p[j] == name[j];
    p += length;
    // Of a name's groups, the one that took part.
    if (same && (found < 0 || it->out[group * 2] >= 0)) found = group;
  }
  return found;
}

// A replacement string's patterns, as String.prototype.replace reads them: $$, $&, the text
// before and after the match,
// $n and $nn for an existing group, and $<name> when the pattern names groups.
void fsh_rt_regex_put_pattern(fsh_rx_iter *it, fsh_str *pattern) {
  FSH_OPEN(pattern);
  fsh_rx_append_units(it, it->last, it->out[0]);
  const unsigned char *p = pattern ? (const unsigned char *)pattern->bytes : NULL;
  int64_t n = pattern ? pattern->length : 0, groups = it->r.code[0] - 1;
  for (int64_t i = 0; i < n; i++) {
    if (p[i] != '$' || i + 1 >= n) {
      fsh_rx_append(it, (const char *)p + i, 1);
      continue;
    }
    unsigned char c = p[i + 1];
    if (c == '$') fsh_rx_append(it, "$", 1), i++;
    else if (c == '&') fsh_rx_append_units(it, it->out[0], it->out[1]), i++;
    else if (c == 0x60) fsh_rx_append_units(it, 0, it->out[0]), i++;
    else if (c == '\'') fsh_rx_append_units(it, it->out[1], it->r.n), i++;
    else if (c >= '0' && c <= '9') {
      int64_t one = c - '0', two = i + 2 < n && p[i + 2] >= '0' && p[i + 2] <= '9' ? one * 10 + (p[i + 2] - '0') : -1;
      int64_t g = two >= 1 && two <= groups ? two : one >= 1 && one <= groups ? one : -1;
      if (g < 0) {
        fsh_rx_append(it, "$", 1);
        continue;
      }
      if (it->out[g * 2] >= 0) fsh_rx_append_units(it, it->out[g * 2], it->out[g * 2 + 1]);
      i += g == two ? 2 : 1;
    } else if (c == '<' && (it->r.code[2] & 16)) {
      int64_t close = i + 2;
      while (close < n && p[close] != '>') close++;
      if (close >= n) {
        fsh_rx_append(it, "$", 1);
        continue;
      }
      int64_t g = fsh_rx_named(it, p + i + 2, close - i - 2);
      if (g >= 0 && it->out[g * 2] >= 0) fsh_rx_append_units(it, it->out[g * 2], it->out[g * 2 + 1]);
      i = close;
    } else fsh_rx_append(it, "$", 1);
  }
  it->last = it->out[1];
}

// The string built: what was put, then the rest of the string matched.
fsh_str *fsh_rt_regex_finish(fsh_rx_iter *it) {
  fsh_rx_append_units(it, it->last, it->r.n);
  fsh_str *made = fsh_str_of(it->built ? it->built : "", it->length);
  fsh_rt_free(it->built);
  fsh_rt_free(it->out);
  fsh_rx_close(&it->r);
  fsh_rt_free(it);
  return made;
}

void fsh_rt_regex_close(fsh_rx_iter *it) {
  fsh_rt_free(it->built);
  fsh_rt_free(it->out);
  fsh_rx_close(&it->r);
  fsh_rt_free(it);
}

// s.search(re): where the first match starts, or -1.
int64_t fsh_rt_regex_search(const int32_t *code, fsh_str *s) {
  int64_t *out = fsh_rt_alloc(code[0] * 2 * sizeof(int64_t));
  int64_t at = fsh_rt_regex_match(code, s, out) ? out[0] : -1;
  fsh_rt_free(out);
  return at;
}

// Puts a string, or a union of a string and null with those tags, at the end of an array whose
// room the caller made.
static void fsh_rx_list_push(fsh_array *out, fsh_str *part, int32_t tagged, int32_t null_tag, int32_t string_tag) {
  int64_t size = tagged ? 16 : 8;
  if (out->length == out->capacity) {
    int64_t room = out->capacity * 2 + 4;
    char *grown = fsh_rt_array_alloc(room * size);
    if (out->length) memcpy(grown, out->data, out->length * size);
    fsh_rt_free(out->data);
    out->data = grown;
    out->capacity = room;
  }
  char *slot = out->data + out->length * size;
  if (tagged) {
    *(int32_t *)slot = part ? string_tag : null_tag;
    *(fsh_str **)(slot + 8) = part;
  } else *(fsh_str **)slot = part;
  out->length++;
}

// s.split(re, limit), as RegExp.prototype[Symbol.split] does it: the regex tried at each
// position in turn, the text between matches and every group's capture put in order. A
// capture that took no part is null in a tagged array. One search forward from q finds the
// first position where a sticky match would succeed, so it stands for trying each in turn.
void fsh_rt_regex_split(fsh_array *out, const int32_t *code, fsh_str *s, int64_t limit, int32_t tagged, int32_t null_tag, int32_t string_tag) {
  out->data = NULL;
  out->length = out->capacity = 0;
  fsh_rx r;
  fsh_rx_open(&r, code, s);
  int64_t *slots = fsh_rt_alloc(code[0] * 2 * sizeof(int64_t));
  uint64_t lim = (uint64_t)limit & UINT32_MAX;
  if (lim == 0) goto done;
  if (r.n == 0) {
    if (!fsh_rx_find(&r, 0, 1, slots)) fsh_rx_list_push(out, fsh_rt_str_slice(s, 0, 0, 1), tagged, null_tag, string_tag);
    goto done;
  }
  int64_t p = 0, q = 0;
  while (q < r.n) {
    if (!fsh_rx_find(&r, q, 0, slots) || slots[0] >= r.n) break;
    q = slots[0];
    int64_t e = slots[1] < r.n ? slots[1] : r.n;
    if (e == p) {
      q = fsh_rx_advance(&r, q);
      continue;
    }
    fsh_rx_list_push(out, fsh_rt_str_slice(s, p, q, 1), tagged, null_tag, string_tag);
    if ((uint64_t)out->length == lim) goto done;
    for (int32_t g = 1; g < code[0]; g++) {
      fsh_rx_list_push(out, slots[g * 2] < 0 ? NULL : fsh_rt_str_slice(s, slots[g * 2], slots[g * 2 + 1], 1), tagged, null_tag, string_tag);
      if ((uint64_t)out->length == lim) goto done;
    }
    p = q = e;
  }
  fsh_rx_list_push(out, fsh_rt_str_slice(s, p, r.n, 1), tagged, null_tag, string_tag);
done:
  fsh_rt_free(slots);
  fsh_rx_close(&r);
}

// s.match(re) with 'g': every match's text, or no array when there is none.
int fsh_rt_regex_match_all(fsh_array *out, const int32_t *code, fsh_str *s) {
  out->data = NULL;
  out->length = out->capacity = 0;
  fsh_rx_iter *it = fsh_rt_regex_iter(code, s, 1);
  while (fsh_rt_regex_next(it)) fsh_rx_list_push(out, fsh_rt_regex_capture(it, 0), 0, 0, 0);
  fsh_rt_regex_close(it);
  return out->length > 0;
}

// Refcounted regex object header: compile-time constants have count < 0 and are immortal;
// runtime-compiled regexes start with count = 1 and own their source and flags strings.
typedef struct {
  int64_t count;
  fsh_str *source;
  fsh_str *flags;
  int32_t code[];
} fsh_regex;

// Allocates a runtime regex object taking ownership of the caller-retained source and flags.
fsh_regex *fsh_rt_regex_new(fsh_str *source, fsh_str *flags, const int32_t *code, int64_t length) {
  if (length < 4 || length > (INT64_MAX - (int64_t)sizeof(fsh_regex)) / (int64_t)sizeof(int32_t))
    fsh_rt_panic("invalid regex program length");
  fsh_regex *rx = fsh_rt_alloc((int64_t)sizeof(fsh_regex) + length * (int64_t)sizeof(int32_t));
  rx->count = 1;
  rx->source = source;
  rx->flags = flags;
  memcpy(rx->code, code, (size_t)length * sizeof(int32_t));
  return rx;
}

void fsh_rt_regex_retain(fsh_regex *rx) {
  if (rx && __atomic_load_n(&rx->count, __ATOMIC_RELAXED) >= 0)
    __atomic_fetch_add(&rx->count, 1, __ATOMIC_RELAXED);
}

void fsh_rt_regex_release(fsh_regex *rx) {
  if (rx && __atomic_load_n(&rx->count, __ATOMIC_RELAXED) >= 0 &&
      __atomic_sub_fetch(&rx->count, 1, __ATOMIC_ACQ_REL) == 0) {
    fsh_rt_str_release(rx->source);
    fsh_rt_str_release(rx->flags);
    fsh_rt_free(rx);
  }
}

// Builds the `(string | null)[]` array of capture groups 1..groups-1 from matched slots.
void fsh_rt_regex_captures(fsh_array *out, fsh_str *s, const int64_t *slots, int32_t groups, int32_t tagged, int32_t null_tag, int32_t string_tag) {
  out->data = NULL;
  out->length = out->capacity = 0;
  for (int32_t g = 1; g < groups; g++) {
    int64_t from = slots[g * 2], to = slots[g * 2 + 1];
    fsh_rx_list_push(out, from < 0 ? NULL : fsh_rt_str_slice(s, from, to, 1), tagged, null_tag, string_tag);
  }
}

// s.match(re) for a runtime RegExp whose flags are not known at compile time:
// with 'g' returns all full matches; without 'g' returns [match, cap1, ...] with null for unmatched groups.
int fsh_rt_regex_match_any(fsh_array *out, const int32_t *code, fsh_str *s, int32_t tagged, int32_t null_tag, int32_t string_tag) {
  out->data = NULL;
  out->length = out->capacity = 0;
  if (code[2] & 32) {
    fsh_rx_iter *it = fsh_rt_regex_iter(code, s, 1);
    while (fsh_rt_regex_next(it)) fsh_rx_list_push(out, fsh_rt_regex_capture(it, 0), tagged, null_tag, string_tag);
    fsh_rt_regex_close(it);
    return out->length > 0;
  }
  int32_t groups = code[0];
  int64_t *slots = fsh_rt_alloc((int64_t)groups * 2 * (int64_t)sizeof(int64_t));
  int matched = fsh_rt_regex_match(code, s, slots);
  if (matched) {
    for (int32_t g = 0; g < groups; g++) {
      int64_t from = slots[g * 2], to = slots[g * 2 + 1];
      fsh_rx_list_push(out, from < 0 ? NULL : fsh_rt_str_slice(s, from, to, 1), tagged, null_tag, string_tag);
    }
  }
  fsh_rt_free(slots);
  return matched;
}
