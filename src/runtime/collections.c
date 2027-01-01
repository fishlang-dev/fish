// Gives back the room past the length, the whole buffer when the array is empty.
void fsh_rt_array_shrink(fsh_array *a, int64_t size) {
  if (a->capacity < 0 || a->capacity == a->length) return;
  char *data = a->length ? fsh_rt_alloc(a->length * size) : NULL;
  if (a->length) memcpy(data, a->data, a->length * size);
  fsh_rt_free(a->data);
  a->data = data;
  a->capacity = a->length;
}

// Moves every element of from onto the end of a, then frees from's buffer, whose elements
// now belong to a.
void fsh_rt_array_extend(fsh_array *a, fsh_array *from, int64_t size) {
  fsh_array_room(a, from->length, size);
  if (from->length) memcpy(a->data + a->length * size, from->data, from->length * size);
  a->length += from->length;
  if (from->capacity >= 0) fsh_rt_free(from->data);
}

// Copies count bytes from from onto the end of the byte array a, growing it as pushes do.
void fsh_rt_bytes_append(fsh_array *a, const uint8_t *from, int64_t count) {
  fsh_array_room(a, count, 1);
  memcpy(a->data + a->length, from, (size_t)count);
  a->length += count;
}

// Opens count slots at index at, moving the elements from there up; the caller fills them.
void fsh_rt_array_open(fsh_array *a, int64_t at, int64_t count, int64_t size) {
  fsh_array_room(a, count, size);
  memmove(a->data + (at + count) * size, a->data + at * size, (a->length - at) * size);
  a->length += count;
}

// Moves count elements at index at out into a new array at out, closing the gap.
void fsh_rt_array_take(fsh_array *a, int64_t at, int64_t count, int64_t size, fsh_array *out) {
  out->data = count ? fsh_rt_alloc(count * size) : NULL;
  if (count) memcpy(out->data, a->data + at * size, count * size);
  out->length = out->capacity = count;
  if (a->length - at - count > 0) {
    fsh_rt_array_detach(a, size);
    memmove(a->data + at * size, a->data + (at + count) * size, (a->length - at - count) * size);
  }
  a->length -= count;
}

// Moves count elements at index at out into a new array at out and leaves room there for items
// elements, moving the tail only by the difference; the caller fills the room.
void fsh_rt_array_splice(fsh_array *a, int64_t at, int64_t count, int64_t items, int64_t size, fsh_array *out) {
  out->data = count ? fsh_rt_alloc(count * size) : NULL;
  if (count) memcpy(out->data, a->data + at * size, count * size);
  out->length = out->capacity = count;
  if (items > count) fsh_array_room(a, items - count, size);
  else if (items > 0 || a->length - at - count > 0) fsh_rt_array_detach(a, size);
  if (items == count) return;
  memmove(a->data + (at + items) * size, a->data + (at + count) * size, (a->length - at - count) * size);
  a->length += items - count;
}

// Reverses the elements in place, a byte at a time.
void fsh_rt_array_reverse(fsh_array *a, int64_t size) {
  if (a->length <= 1) return;
  fsh_rt_array_detach(a, size);
  for (int64_t i = 0, j = a->length - 1; i < j; i++, j--) {
    char *x = a->data + i * size, *y = a->data + j * size;
    for (int64_t b = 0; b < size; b++) {
      char t = x[b];
      x[b] = y[b];
      y[b] = t;
    }
  }
}

// An array's buffer for this many bytes, or none for no elements.
void *fsh_rt_array_alloc(int64_t bytes) {
  return bytes == 0 ? NULL : fsh_rt_alloc(bytes);
}

// An array's elements, each all zero bits, as a value not yet set is.
void *fsh_rt_array_zeroed(int64_t bytes) {
  void *p = fsh_rt_array_alloc(bytes);
  if (p) memset(p, 0, bytes);
  return p;
}

// Bytes copied between typed arrays, or a number's bits taken as another's, for std's DataView.
void fsh_rt_bytes_copy(void *to, const void *from, int64_t count) {
  if (count > 0) memmove(to, from, count);
}

// A Map or a Set: its entries in insertion order, each a state word (0 never used, 1 live, 2
// removed), the key's hash, the key's bits, then the key and value as the program lays them out,
// and an open-addressing index of entry numbers plus one. A key's bits are a sized integer
// widened to 64 bits, a union's member index, or with strings set a string's pointer, whose
// bytes are hashed and compared. A table keyed by tuples, classes or enums holding values has a
// hash and a comparison of its own key type: a key's bits are then the address of a key, hashed
// through the one and compared through the other with the key where it lies in the entry.
// Removed entries stay in place, keeping the order, until the entries grow and the live ones are
// moved together.
typedef struct {
  int64_t state, hash, bits;
} fsh_entry;

typedef struct {
  uint8_t *entries;
  int64_t used, live, cap, first_live;
  int64_t *index;
  int64_t slots;
  int64_t size, key_at, value_at;
  int32_t strings;
  void (*drop_key)(void *);
  void (*drop_value)(void *);
  void (*hash_key)(void *, void *);
  int32_t (*same_key)(void *, void *);
} fsh_map;

// Deterministic simulation mode: activated when FISH_SIM_SEED is set in the environment.
// Drives map seeding, PRNG, virtual monotonic/wall clocks, single-threaded task scheduling,
// and an in-memory virtual TCP network with fault injection. Zero overhead when unset.
static int32_t fsh_sim_inited = 0;
static int32_t fsh_sim_active = 0;
static uint64_t fsh_sim_seed_val = 0;
static uint64_t fsh_sim_user_rng[4];
static uint64_t fsh_sim_sched_rng[4];
static int64_t fsh_sim_now_ns = 0;
static const int64_t FSH_SIM_EPOCH_MS = 1704067200000LL; // 2024-01-01T00:00:00.000Z
// Set on WASI, which gives a module one thread: the simulation's scheduler runs its tasks, on the
// real clocks, with the OS's randomness and without the fault injection.
static int32_t fsh_sim_real = 0;
#define FSH_VIRTUAL (fsh_sim_active && !fsh_sim_real)

// The real monotonic clock, which the scheduler's time follows when it runs on real time.
static int64_t fsh_mono_ns(void) {
  struct timespec now;
  clock_gettime(CLOCK_MONOTONIC, &now);
  return (int64_t)now.tv_sec * 1000000000 + now.tv_nsec;
}

static void fsh_sim_tick(void) {
  if (fsh_sim_real) fsh_sim_now_ns = fsh_mono_ns();
}

static uint64_t fsh_sim_splitmix64(uint64_t *state) {
  uint64_t z = (*state += 0x9e3779b97f4a7c15ULL);
  z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9ULL;
  z = (z ^ (z >> 27)) * 0x94d049bb133111ebULL;
  return z ^ (z >> 31);
}

static uint64_t fsh_sim_rotl64(uint64_t x, int k) {
  return (x << k) | (x >> (64 - k));
}

static uint64_t fsh_sim_next_u64(uint64_t s[4]) {
  const uint64_t result = fsh_sim_rotl64(s[1] * 5, 7) * 9;
  const uint64_t t = s[1] << 17;
  s[2] ^= s[0];
  s[3] ^= s[1];
  s[1] ^= s[2];
  s[0] ^= s[3];
  s[2] ^= t;
  s[3] = fsh_sim_rotl64(s[3], 45);
  return result;
}

static double fsh_sim_next_f64(uint64_t s[4]) {
  return (double)(fsh_sim_next_u64(s) >> 11) * 0x1.0p-53;
}

static void fsh_sim_init(void) {
  if (fsh_sim_inited) return;
  fsh_sim_inited = 1;
#if defined(FSH_RELEASE) && !defined(FSH_SIM_ENABLED)
  const char *env = NULL;
#else
  const char *env = getenv("FISH_SIM_SEED");
#endif
#ifdef __wasi__
  if (!env || !env[0]) {
    fsh_sim_active = 1;
    fsh_sim_real = 1;
    fsh_sim_tick();
    uint64_t seed = 0;
    if (getentropy(&seed, sizeof seed) != 0) seed = (uint64_t)fsh_sim_now_ns;
    uint64_t ss = seed ^ 0xbf58476d1ce4e5b9ULL;
    for (int i = 0; i < 4; i++) fsh_sim_sched_rng[i] = fsh_sim_splitmix64(&ss);
    return;
  }
#endif
  if (!env || !env[0]) return;
  const char *p = env;
  while (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') p++;
  if (!*p || *p == '-' || *p == '+') {
    fprintf(stderr, "fish sim: invalid FISH_SIM_SEED '%s' (expected unsigned 64-bit integer)\n", env);
    fsh_abandoned = 1;
    exit(2);
  }
  errno = 0;
  char *end = NULL;
  unsigned long long parsed = strtoull(p, &end, 10);
  if (errno == ERANGE || end == p) {
    fprintf(stderr, "fish sim: invalid FISH_SIM_SEED '%s' (expected unsigned 64-bit integer)\n", env);
    fsh_abandoned = 1;
    exit(2);
  }
  while (*end == ' ' || *end == '\t' || *end == '\n' || *end == '\r') end++;
  if (*end != '\0') {
    fprintf(stderr, "fish sim: invalid FISH_SIM_SEED '%s' (expected unsigned 64-bit integer)\n", env);
    fsh_abandoned = 1;
    exit(2);
  }
  fsh_sim_active = 1;
  fsh_sim_seed_val = (uint64_t)parsed;
  fsh_sim_now_ns = 0;
  uint64_t su = fsh_sim_seed_val ^ 0x9e3779b97f4a7c15ULL;
  uint64_t ss = fsh_sim_seed_val ^ 0xbf58476d1ce4e5b9ULL;
  for (int i = 0; i < 4; i++) {
    fsh_sim_user_rng[i] = fsh_sim_splitmix64(&su);
    fsh_sim_sched_rng[i] = fsh_sim_splitmix64(&ss);
  }
}

__attribute__((constructor)) static void fsh_sim_boot(void) {
  fsh_sim_init();
}

// SipHash's starting state under this process's key, set once before main, so every thread hashes
// alike. A top-level const's table is made by another constructor, which may run first, so
// whichever comes first sets it.
static uint64_t fsh_map_key[4];

__attribute__((constructor)) static void fsh_map_keying(void) {
  if (fsh_map_key[0] != 0) return;
  fsh_sim_init();
  uint64_t k[2];
  if (FSH_VIRTUAL) {
    uint64_t st = fsh_sim_seed_val ^ 0x243f6a8885a308d3ULL;
    k[0] = fsh_sim_splitmix64(&st);
    k[1] = fsh_sim_splitmix64(&st);
  } else if (getentropy(k, sizeof k) != 0) {
    uint64_t st = (uint64_t)(intptr_t)&k ^ (uint64_t)fsh_mono_ns();
    k[0] = fsh_sim_splitmix64(&st);
    k[1] = fsh_sim_splitmix64(&st);
  }
  fsh_map_key[1] = k[1] ^ 0x646f72616e646f6dull;
  fsh_map_key[2] = k[0] ^ 0x6c7967656e657261ull;
  fsh_map_key[3] = k[1] ^ 0x7465646279746573ull;
  fsh_map_key[0] = k[0] ^ 0x736f6d6570736575ull;
}

typedef struct {
  uint64_t a, b, c, d;
} fsh_sip;

static inline fsh_sip fsh_sip_round(fsh_sip v) {
  v.a += v.b;
  v.b = fsh_sim_rotl64(v.b, 13) ^ v.a;
  v.a = fsh_sim_rotl64(v.a, 32);
  v.c += v.d;
  v.d = fsh_sim_rotl64(v.d, 16) ^ v.c;
  v.a += v.d;
  v.d = fsh_sim_rotl64(v.d, 21) ^ v.a;
  v.c += v.b;
  v.b = fsh_sim_rotl64(v.b, 17) ^ v.c;
  v.c = fsh_sim_rotl64(v.c, 32);
  return v;
}

static inline fsh_sip fsh_sip_word(fsh_sip v, uint64_t w) {
  v.d ^= w;
  v = fsh_sip_round(v);
  v.a ^= w;
  return v;
}

static inline fsh_sip fsh_sip_start(void) {
  return (fsh_sip){fsh_map_key[0], fsh_map_key[1], fsh_map_key[2], fsh_map_key[3]};
}

static inline uint64_t fsh_sip_end(fsh_sip v) {
  v.c ^= 0xff;
  v = fsh_sip_round(fsh_sip_round(fsh_sip_round(v)));
  return v.a ^ v.b ^ v.c ^ v.d;
}

// The bytes eight at a time, the last word holding what is left and the length, so a small string
// hashes from its word as the same text in a block does. Inlined, or a string key costs a tenth more.
__attribute__((always_inline)) static inline fsh_sip fsh_sip_text(fsh_sip v, fsh_str *s) {
  int64_t length = fsh_len(s);
  uint64_t last = (uint64_t)length << 56;
  if (fsh_small(s)) return fsh_sip_word(v, last | (length > 0 ? (uint64_t)(uintptr_t)s >> 8 : 0));
  int64_t i = 0;
  uint64_t w;
  for (; i + 8 <= length; i += 8) {
    memcpy(&w, s->bytes + i, 8);
    v = fsh_sip_word(v, w);
  }
  w = 0;
  memcpy(&w, s->bytes + i, length - i);
  return fsh_sip_word(v, last | w);
}

// SipHash-1-3, so nobody outside the process can pick keys that share a slot. A number is one
// word of its own: no table holds both numbers and strings, so the two need no telling apart.
static uint64_t fsh_map_hash(fsh_map *m, int64_t bits) {
  if (m->hash_key) {
    fsh_sip v = fsh_sip_start();
    m->hash_key((void *)(intptr_t)bits, &v);
    return fsh_sip_end(v);
  }
  if (m->strings) return fsh_sip_end(fsh_sip_text(fsh_sip_start(), (fsh_str *)(intptr_t)bits));
  return fsh_sip_end(fsh_sip_word(fsh_sip_start(), (uint64_t)bits));
}

// One more word of a tuple, class or enum key, whose own function hashes its parts in turn.
void fsh_rt_key_word(fsh_sip *v, int64_t word) {
  *v = fsh_sip_word(*v, (uint64_t)word);
}

// A string in such a key. One of more than a word gives its length first, with a bit no shorter
// one's word has, so where a string ends is never in doubt and ["ab", "c"] isn't ["a", "bc"].
void fsh_rt_key_text(fsh_sip *v, fsh_str *s) {
  int64_t length = fsh_len(s);
  if (length > 7) *v = fsh_sip_word(*v, (uint64_t)length | 1ull << 63);
  *v = fsh_sip_text(*v, s);
}

// A key's hash as a table of such keys hashes it, from its top half: a table picks its slot from
// the bottom bits, so a ConcurrentMap picking a shard from the same bits would crowd each shard.
uint64_t fsh_rt_key_hash(int64_t bits, int32_t strings) {
  fsh_map m = {0};
  m.strings = strings;
  return fsh_map_hash(&m, bits) >> 32;
}

// The hash a composite key's own function gives, as `fsh_rt_key_hash` gives a plain key's.
uint64_t fsh_rt_key_hash_by(int64_t bits, void (*hash)(void *, void *)) {
  fsh_map m = {0};
  m.hash_key = hash;
  return fsh_map_hash(&m, bits) >> 32;
}

// Gives a table its key type's hash and comparison, before any key goes in.
void fsh_rt_map_keyed(fsh_map *m, void (*hash)(void *, void *), int32_t (*same)(void *, void *)) {
  m->hash_key = hash;
  m->same_key = same;
}

static int fsh_map_same(fsh_map *m, fsh_entry *e, int64_t b) {
  if (m->same_key) return m->same_key((uint8_t *)e + m->key_at, (void *)(intptr_t)b) != 0;
  int64_t a = e->bits;
  if (!m->strings) return a == b;
  if (a == b) return 1;
  fsh_str *x = (fsh_str *)(intptr_t)a, *y = (fsh_str *)(intptr_t)b;
  if (fsh_small(x) && fsh_small(y)) return 0;
  FSH_OPEN(x);
  FSH_OPEN(y);
  return x->length == y->length && memcmp(x->bytes, y->bytes, x->length) == 0;
}

static fsh_entry *fsh_map_entry(fsh_map *m, int64_t i) {
  return (fsh_entry *)(m->entries + i * m->size);
}

static void fsh_map_reindex(fsh_map *m) {
  fsh_rt_free(m->index);
  m->slots = 8;
  while (m->slots < m->cap * 2) m->slots *= 2;
  m->index = fsh_rt_alloc(m->slots * sizeof(int64_t));
  memset(m->index, 0, m->slots * sizeof(int64_t));
  for (int64_t i = 0; i < m->used; i++) {
    fsh_entry *e = fsh_map_entry(m, i);
    if (e->state != 1) continue;
    uint64_t at = (uint64_t)e->hash & (m->slots - 1);
    while (m->index[at]) at = (at + 1) & (m->slots - 1);
    m->index[at] = i + 1;
  }
}

fsh_map *fsh_rt_map_new(int64_t size, int64_t key_at, int64_t value_at, int32_t strings, void (*drop_key)(void *), void (*drop_value)(void *)) {
  fsh_map_keying();
  fsh_map *m = fsh_rt_alloc(sizeof(fsh_map));
  *m = (fsh_map){NULL, 0, 0, 0, 0, NULL, 0, size, key_at, value_at, strings, drop_key, drop_value, NULL, NULL};
  return m;
}

static int64_t fsh_map_hashed(fsh_map *m, int64_t bits, uint64_t h) {
  if (m->live == 0) return -1;
  for (uint64_t at = h & (m->slots - 1); m->index[at]; at = (at + 1) & (m->slots - 1)) {
    fsh_entry *e = fsh_map_entry(m, m->index[at] - 1);
    if (e->state == 1 && e->hash == (int64_t)h && fsh_map_same(m, e, bits)) return m->index[at] - 1;
  }
  return -1;
}

// The entry holding a key, or -1.
int64_t fsh_rt_map_find(fsh_map *m, int64_t bits) {
  return m->live == 0 ? -1 : fsh_map_hashed(m, bits, fsh_map_hash(m, bits));
}

// The entry for a key, made at the end when the key is new; *found says whether it was there.
void *fsh_rt_map_insert(fsh_map *m, int64_t bits, int32_t *found) {
  uint64_t h = fsh_map_hash(m, bits);
  int64_t i = fsh_map_hashed(m, bits, h);
  *found = i >= 0;
  if (i >= 0) return fsh_map_entry(m, i);
  if (m->used == m->cap) {
    if (m->live <= m->used / 2 && m->used > 0) {
      int64_t to = 0;
      for (int64_t from = m->first_live; from < m->used; from++) {
        if (fsh_map_entry(m, from)->state != 1) continue;
        if (to != from) memcpy(fsh_map_entry(m, to), fsh_map_entry(m, from), m->size);
        to++;
      }
      m->used = to;
      m->first_live = 0;
    } else {
      m->cap = m->cap ? m->cap * 2 : 4;
      uint8_t *grown = fsh_rt_alloc(m->cap * m->size);
      if (m->used) memcpy(grown, m->entries, m->used * m->size);
      fsh_rt_free(m->entries);
      m->entries = grown;
    }
    fsh_map_reindex(m);
  }
  fsh_entry *e = fsh_map_entry(m, m->used);
  *e = (fsh_entry){1, (int64_t)h, bits};
  uint64_t at = h & (m->slots - 1);
  while (m->index[at]) at = (at + 1) & (m->slots - 1);
  if (m->live == 0) m->first_live = m->used;
  m->index[at] = ++m->used;
  m->live++;
  return e;
}

// The entry a key was in, marked removed for the caller to drop its key and value, or NULL.
void *fsh_rt_map_remove(fsh_map *m, int64_t bits) {
  int64_t i = fsh_rt_map_find(m, bits);
  if (i < 0) return NULL;
  fsh_entry *e = fsh_map_entry(m, i);
  e->state = 2;
  m->live--;
  if (i == m->first_live) {
    if (m->live == 0) {
      m->first_live = m->used;
    } else {
      while (m->first_live < m->used && fsh_map_entry(m, m->first_live)->state != 1) m->first_live++;
    }
  }
  return e;
}

// Entry i, live or removed, for i below the number used.
void *fsh_rt_map_at(fsh_map *m, int64_t i) {
  return fsh_map_entry(m, i);
}

// A dictionary's entries in the order JavaScript gives an object's keys: those that are array
// indexes ascending, then the rest as they were made, then the removed ones. The table keeps
// insertion order; this order is the caller's, read while it reads the entries, then freed.
typedef struct {
  uint64_t n;
  int64_t i;
} fsh_dict_index;

static int fsh_dict_index_cmp(const void *a, const void *b) {
  uint64_t x = ((const fsh_dict_index *)a)->n, y = ((const fsh_dict_index *)b)->n;
  return x < y ? -1 : x > y;
}

// Whether a key is an array index: a canonical decimal integer below 2^32 - 1.
static int fsh_dict_numeric(fsh_str *s, uint64_t *n) {
  FSH_OPEN(s);
  if (s->length == 0 || s->length > 10 || (s->length > 1 && s->bytes[0] == '0')) return 0;
  uint64_t v = 0;
  for (int64_t i = 0; i < s->length; i++) {
    if (s->bytes[i] < '0' || s->bytes[i] > '9') return 0;
    v = v * 10 + (uint64_t)(s->bytes[i] - '0');
  }
  *n = v;
  return v < 4294967295ull;
}

int64_t *fsh_rt_dict_order(fsh_map *m) {
  int64_t *order = fsh_rt_alloc((m->used + 1) * sizeof(int64_t));
  fsh_dict_index *numbers = fsh_rt_alloc((m->used + 1) * sizeof(fsh_dict_index));
  int64_t count = 0, at = 0;
  for (int64_t i = 0; i < m->used; i++) {
    uint8_t *e = m->entries + i * m->size;
    uint64_t n;
    if (((fsh_entry *)e)->state == 1 && fsh_dict_numeric(*(fsh_str **)(e + m->key_at), &n)) numbers[count++] = (fsh_dict_index){n, i};
  }
  qsort(numbers, (size_t)count, sizeof(fsh_dict_index), fsh_dict_index_cmp);
  for (int64_t i = 0; i < count; i++) order[at++] = numbers[i].i;
  for (int64_t i = 0; i < m->used; i++) {
    uint8_t *e = m->entries + i * m->size;
    uint64_t n;
    if (((fsh_entry *)e)->state == 1 && !fsh_dict_numeric(*(fsh_str **)(e + m->key_at), &n)) order[at++] = i;
  }
  for (int64_t i = 0; i < m->used; i++) if (((fsh_entry *)(m->entries + i * m->size))->state != 1) order[at++] = i;
  fsh_rt_free(numbers);
  return order;
}

void *fsh_rt_dict_at(fsh_map *m, int64_t *order, int64_t i) {
  return fsh_map_entry(m, order[i]);
}

int64_t fsh_rt_map_used(fsh_map *m) {
  return m ? m->used : 0;
}

int64_t fsh_rt_map_first(fsh_map *m) {
  return m ? m->first_live : 0;
}

int64_t fsh_rt_map_size(fsh_map *m) {
  return m->live;
}

void fsh_rt_map_clear(fsh_map *m) {
  if (m->index) memset(m->index, 0, m->slots * sizeof(int64_t));
  int64_t used = m->used;
  for (int64_t i = 0; i < used; i++) {
    uint8_t *e = m->entries + i * m->size;
    if (((fsh_entry *)e)->state != 1) continue;
    ((fsh_entry *)e)->state = 2;
    m->live--;
    if (m->drop_key) m->drop_key(e + m->key_at);
    if (m->drop_value) m->drop_value(e + m->value_at);
  }
  m->used = m->live = m->first_live = 0;
}

// What a table holds, moved to one of its own, leaving it empty.
fsh_map *fsh_rt_map_take(fsh_map *m) {
  fsh_map *t = fsh_rt_alloc(sizeof(fsh_map));
  *t = *m;
  m->entries = NULL;
  m->index = NULL;
  m->used = m->live = m->cap = m->slots = m->first_live = 0;
  return t;
}

void fsh_rt_map_free(fsh_map *m) {
  if (!m) return;
  fsh_rt_map_clear(m);
  fsh_rt_free(m->entries);
  fsh_rt_free(m->index);
  fsh_rt_free(m);
}

// A copy of the table with its keys and values as bits, for the caller to copy each live one in
// place; until it does, the copy holds no live entry. A map not made yet, or moved out of its slot,
// is null, and so is its copy.
fsh_map *fsh_rt_map_copy(fsh_map *m) {
  if (!m) return NULL;
  fsh_map *c = fsh_rt_alloc(sizeof(fsh_map));
  *c = *m;
  c->entries = NULL;
  c->index = NULL;
  c->live = 0;
  if (m->cap) {
    c->entries = fsh_rt_alloc(m->cap * m->size);
    memcpy(c->entries, m->entries, m->used * m->size);
    c->index = fsh_rt_alloc(m->slots * sizeof(int64_t));
    memcpy(c->index, m->index, m->slots * sizeof(int64_t));
  }
  for (int64_t i = 0; i < c->used; i++) if (fsh_map_entry(c, i)->state == 1) fsh_map_entry(c, i)->state = 3;
#ifdef FSH_COPY_SITES
  fsh_rt_cloned(sizeof(fsh_map) + (m->cap ? m->used * m->size + m->slots * (int64_t)sizeof(int64_t) : 0));
#endif
  return c;
}

// Marks a copied entry live once its key and value are copied in.
void fsh_rt_map_copied(fsh_map *m, int64_t i, int64_t bits) {
  fsh_entry *e = fsh_map_entry(m, i);
  e->state = 1;
  e->bits = bits;
  m->live++;
}

static void fsh_add(fsh_array *out, fsh_str *s) {
  fsh_rt_array_reserve(out, sizeof(fsh_str *));
  ((fsh_str **)out->data)[out->length++] = s;
}

// JavaScript's split by a string, into at most limit parts (taken modulo 2^32, as JavaScript
// does): no separator gives the whole string; an empty one gives each UTF-16 unit.
void fsh_rt_str_split(fsh_array *out, fsh_str *s, fsh_str *separator, int64_t limit) {
  out->data = NULL;
  out->length = out->capacity = 0;
  uint32_t most = (uint32_t)limit;
  if (most == 0) return;
  int64_t n = fsh_rt_str_units(s);
  if (!separator) {
    fsh_rt_str_retain(s);
    return fsh_add(out, s);
  }
  int64_t m = fsh_rt_str_units(separator);
  if (m == 0) {
    for (int64_t i = 0; i < n && out->length < most; i++) fsh_add(out, fsh_sub(s, i, i + 1));
    return;
  }
  int64_t from = 0;
  if (fsh_has_lone(separator)) {
    // A separator holding a lone surrogate is matched by units, converted once.
    uint16_t *a = fsh_utf16(s), *b = fsh_utf16(separator);
    for (int64_t i = 0; out->length < most && i + m <= n;) {
      if (memcmp(a + i, b, m * sizeof(uint16_t)) != 0) {
        i++;
        continue;
      }
      fsh_add(out, fsh_sub(s, from, i));
      from = i += m;
    }
    fsh_rt_free(a);
    fsh_rt_free(b);
  } else {
    for (int64_t at; out->length < most && (at = fsh_rt_str_index_of(s, separator, from)) >= 0; from = at + m) fsh_add(out, fsh_sub(s, from, at));
  }
  if (out->length < most) fsh_add(out, fsh_sub(s, from, n));
}

