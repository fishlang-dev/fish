// IANA time zones for Date's timeZone option: a zone's TZif file (RFC 8536) read from the
// system's zoneinfo, or from the table tzdata.c embeds where the system has none of that name.

// What fsh_rt_zone_offset gives for a name that is no zone: no offset is near a billion seconds.
#define FSH_NO_ZONE 1000000000

#ifndef O_CLOEXEC
#define O_CLOEXEC 0
#endif

static int64_t fsh_zone_days(int64_t y, int64_t m, int64_t d) {
  // Howard Hinnant's days_from_civil, the month from 1.
  y -= m <= 2;
  int64_t era = (y >= 0 ? y : y - 399) / 400;
  int64_t yoe = y - era * 400;
  int64_t doy = (153 * (m > 2 ? m - 3 : m + 9) + 2) / 5 + d - 1;
  return era * 146097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719468;
}

// The civil year a Unix time in seconds falls in.
static int64_t fsh_zone_year(int64_t at) {
  int64_t z = (at >= 0 ? at / 86400 : (at - 86399) / 86400) + 719468;
  int64_t era = (z >= 0 ? z : z - 146096) / 146097;
  int64_t doe = z - era * 146097;
  int64_t yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
  int64_t doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
  int64_t mp = (5 * doy + 2) / 153;
  return yoe + era * 400 + (mp >= 10);
}

// A POSIX TZ string's rule for a change: Mm.w.d, Jn (Feb 29 never counted) or n (counted from 0),
// at a local time in seconds.
typedef struct {
  char kind;
  int64_t month, week, day, time;
} fsh_zone_rule;

// Offsets are seconds east of UTC, the opposite of the TZ string's sign.
typedef struct {
  int64_t std, dst;
  int has_dst;
  fsh_zone_rule start, end;
} fsh_zone_posix;

static int fsh_zone_digit(char c) { return c >= '0' && c <= '9'; }
static int fsh_zone_alpha(char c) { return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z'); }

static const char *fsh_zone_abbr(const char *p) {
  if (*p == '<') {
    while (*p && *p != '>') p++;
    return *p == '>' ? p + 1 : NULL;
  }
  const char *s = p;
  while (fsh_zone_alpha(*p)) p++;
  return p - s >= 3 ? p : NULL;
}

static const char *fsh_zone_number(const char *p, int64_t *out) {
  if (!fsh_zone_digit(*p)) return NULL;
  int64_t v = 0;
  while (fsh_zone_digit(*p) && v < 100000) v = v * 10 + (*p++ - '0');
  *out = v;
  return p;
}

// [+-]h[:mm[:ss]] in seconds.
static const char *fsh_zone_hms(const char *p, int64_t *out) {
  int64_t sign = 1, h = 0, m = 0, s = 0;
  if (*p == '+' || *p == '-') sign = *p++ == '-' ? -1 : 1;
  if (!(p = fsh_zone_number(p, &h))) return NULL;
  if (*p == ':' && !(p = fsh_zone_number(p + 1, &m))) return NULL;
  if (*p == ':' && !(p = fsh_zone_number(p + 1, &s))) return NULL;
  *out = sign * (h * 3600 + m * 60 + s);
  return p;
}

static const char *fsh_zone_date(const char *p, fsh_zone_rule *r) {
  r->time = 7200;
  if (*p == 'M') {
    r->kind = 'M';
    if (!(p = fsh_zone_number(p + 1, &r->month)) || *p != '.' || !(p = fsh_zone_number(p + 1, &r->week)) || *p != '.' || !(p = fsh_zone_number(p + 1, &r->day))) return NULL;
    if (r->month < 1 || r->month > 12 || r->week < 1 || r->week > 5 || r->day > 6) return NULL;
  } else {
    r->kind = *p == 'J' ? 'J' : 'n';
    if (!(p = fsh_zone_number(r->kind == 'J' ? p + 1 : p, &r->day)) || r->day > 365) return NULL;
  }
  if (*p == '/') p = fsh_zone_hms(p + 1, &r->time);
  return p;
}

static int fsh_zone_posix_parse(const char *p, fsh_zone_posix *z) {
  int64_t off;
  if (!(p = fsh_zone_abbr(p)) || !(p = fsh_zone_hms(p, &off))) return 0;
  z->std = -off;
  z->has_dst = 0;
  if (!*p) return 1;
  if (!(p = fsh_zone_abbr(p))) return 0;
  z->dst = z->std + 3600;
  if (*p && *p != ',') {
    if (!(p = fsh_zone_hms(p, &off))) return 0;
    z->dst = -off;
  }
  // POSIX leaves a zone with no rules to the implementation; glibc and tzcode take the US's.
  if (!*p) p = ",M3.2.0,M11.1.0";
  if (*p != ',' || !(p = fsh_zone_date(p + 1, &z->start)) || *p != ',' || !(p = fsh_zone_date(p + 1, &z->end)) || *p) return 0;
  z->has_dst = 1;
  return 1;
}

// When a rule's change happens in a year, in local seconds since 1970.
static int64_t fsh_zone_rule_at(const fsh_zone_rule *r, int64_t year) {
  int64_t day;
  if (r->kind == 'M') {
    int64_t first = fsh_zone_days(year, r->month, 1);
    // 1970-01-01 was a Thursday.
    int64_t weekday = ((first % 7) + 11) % 7;
    int64_t next = r->month == 12 ? fsh_zone_days(year + 1, 1, 1) : fsh_zone_days(year, r->month + 1, 1);
    day = first + (r->day - weekday + 7) % 7 + (r->week - 1) * 7;
    while (day >= next) day -= 7;
  } else if (r->kind == 'J') {
    int leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0;
    day = fsh_zone_days(year, 1, 1) + r->day - 1 + (leap && r->day >= 60);
  } else {
    day = fsh_zone_days(year, 1, 1) + r->day;
  }
  return day * 86400 + r->time;
}

static int64_t fsh_zone_posix_offset(const fsh_zone_posix *z, int64_t at) {
  if (!z->has_dst) return z->std;
  int64_t year = fsh_zone_year(at + z->std);
  // Daylight time starts at a standard-time wall clock and ends at a daylight one.
  int64_t start = fsh_zone_rule_at(&z->start, year) - z->std;
  int64_t end = fsh_zone_rule_at(&z->end, year) - z->dst;
  int in = start < end ? at >= start && at < end : !(at >= end && at < start);
  return in ? z->dst : z->std;
}

static uint64_t fsh_zone_u32(const uint8_t *p) { return (uint64_t)p[0] << 24 | (uint64_t)p[1] << 16 | (uint64_t)p[2] << 8 | p[3]; }

static int64_t fsh_zone_signed(const uint8_t *p, size_t width) {
  uint64_t v = 0;
  for (size_t i = 0; i < width; i++) v = v << 8 | p[i];
  if (width == 4 && (v & 0x80000000u)) v |= ~(uint64_t)0 << 32;
  return (int64_t)v;
}

// The offset at a Unix time from a TZif file's bytes, or FSH_NO_ZONE when they aren't one. Times
// past the last transition follow the footer's TZ string, and times before the first the first
// type, as RFC 8536 reads them.
static int64_t fsh_zone_tzif(const uint8_t *b, size_t n, int64_t at) {
  const uint8_t *h = b, *end = b + n;
  size_t width = 4;
  for (int pass = 0; pass < 2; pass++) {
    if ((size_t)(end - h) < 44 || memcmp(h, "TZif", 4) != 0) return FSH_NO_ZONE;
    uint64_t isut = fsh_zone_u32(h + 20), isstd = fsh_zone_u32(h + 24), leap = fsh_zone_u32(h + 28);
    uint64_t timecnt = fsh_zone_u32(h + 32), typecnt = fsh_zone_u32(h + 36), charcnt = fsh_zone_u32(h + 40);
    if (timecnt > 1u << 20 || typecnt > 256 || charcnt > 1u << 16 || leap > 1u << 16 || isut > 256 || isstd > 256) return FSH_NO_ZONE;
    const uint8_t *times = h + 44, *index = times + timecnt * width, *types = index + timecnt;
    const uint8_t *after = types + typecnt * 6 + charcnt + leap * (width + 4) + isstd + isut;
    if (after > end) return FSH_NO_ZONE;
    // A version 2 file repeats its data with 64-bit times, then gives its TZ string.
    if (pass == 0 && b[4] >= '2') {
      h = after;
      width = 8;
      continue;
    }
    if (typecnt == 0) return FSH_NO_ZONE;
    const char *footer = NULL;
    char rule[128];
    if (width == 8 && after < end && *after == '\n') {
      const uint8_t *close = memchr(after + 1, '\n', (size_t)(end - after - 1));
      size_t len = close ? (size_t)(close - after - 1) : 0;
      if (len > 0 && len < sizeof rule) {
        memcpy(rule, after + 1, len);
        rule[len] = 0;
        footer = rule;
      }
    }
    fsh_zone_posix z;
    int last = timecnt == 0 || at >= fsh_zone_signed(times + (timecnt - 1) * width, width);
    if (footer && last && fsh_zone_posix_parse(footer, &z)) return fsh_zone_posix_offset(&z, at);
    uint64_t type = 0;
    if (timecnt > 0 && at >= fsh_zone_signed(times, width)) {
      uint64_t lo = 0, hi = timecnt;
      while (hi - lo > 1) {
        uint64_t mid = lo + (hi - lo) / 2;
        if (at >= fsh_zone_signed(times + mid * width, width)) lo = mid;
        else hi = mid;
      }
      type = index[lo];
      if (type >= typecnt) return FSH_NO_ZONE;
    }
    return fsh_zone_signed(types + type * 6, 4);
  }
  return FSH_NO_ZONE;
}

// An IANA name, as letters, digits and "_+-/" with no leading slash; no "." means no "..", so a
// name can't reach outside the zoneinfo directory.
static int fsh_zone_valid(const uint8_t *name, int64_t len) {
  if (len <= 0 || len > 200 || name[0] == '/') return 0;
  for (int64_t i = 0; i < len; i++) {
    char c = (char)name[i];
    if (!fsh_zone_alpha(c) && !fsh_zone_digit(c) && c != '_' && c != '+' && c != '-' && c != '/') return 0;
  }
  return 1;
}

static int64_t fsh_zone_file(const char *path, int64_t at) {
  // Not a FILE: closing one while another thread flushes them all can leave that thread waiting for good.
  int f = open(path, O_RDONLY | O_CLOEXEC);
  if (f < 0) return FSH_NO_ZONE;
  // A zone's file is a few kilobytes; anything near this is no zone.
  size_t cap = 1 << 20;
  uint8_t *b = malloc(cap);
  if (!b) { close(f); return FSH_NO_ZONE; }
  size_t n = 0;
  ssize_t took = 0;
  while (b && n < cap && ((took = read(f, b + n, cap - n)) > 0 || (took < 0 && errno == EINTR)))
    if (took > 0) n += (size_t)took;
  close(f);
  int64_t got = n > 0 && n < cap ? fsh_zone_tzif(b, n, at) : FSH_NO_ZONE;
  free(b);
  return got;
}

static int fsh_zone_b64(char c) {
  if (c >= 'A' && c <= 'Z') return c - 'A';
  if (c >= 'a' && c <= 'z') return c - 'a' + 26;
  if (c >= '0' && c <= '9') return c - '0' + 52;
  return c == '+' ? 62 : c == '/' ? 63 : -1;
}

static int64_t fsh_zone_embedded(const char *name, int64_t len, int64_t at) {
  for (size_t i = 0; i < sizeof fsh_tzdata / sizeof fsh_tzdata[0]; i++) {
    const char *e = fsh_tzdata[i].name;
    int64_t j = 0;
    while (j < len && e[j] && (e[j] | 32) == (name[j] | 32)) j++;
    if (j < len || e[j]) continue;
    const char *text = fsh_tzdata[i].data;
    size_t size = strlen(text) / 4 * 3;
    uint8_t *b = malloc(size ? size : 1);
    if (!b) return FSH_NO_ZONE;
    size_t n = 0;
    uint32_t acc = 0;
    int bits = 0;
    for (const char *p = text; *p && *p != '='; p++) {
      acc = acc << 6 | (uint32_t)fsh_zone_b64(*p);
      bits += 6;
      if (bits >= 8) {
        bits -= 8;
        b[n++] = (uint8_t)(acc >> bits);
      }
    }
    int64_t got = fsh_zone_tzif(b, n, at);
    free(b);
    return got;
  }
  return FSH_NO_ZONE;
}

// A zone's offset east of UTC in seconds at a Unix time in seconds, from the system's zoneinfo,
// else the embedded table, read without regard to case; FSH_NO_ZONE for no such zone.
// ponytail: each call reads and parses the zone afresh; keep parsed zones if formatting shows in a profile.
int64_t fsh_rt_zone_offset(const uint8_t *name, int64_t len, int64_t at) {
  if (!fsh_zone_valid(name, len)) return FSH_NO_ZONE;
  char zone[256];
  memcpy(zone, name, (size_t)len);
  zone[len] = 0;
  char path[300];
  snprintf(path, sizeof path, "/usr/share/zoneinfo/%s", zone);
  int64_t got = fsh_zone_file(path, at);
  return got != FSH_NO_ZONE ? got : fsh_zone_embedded(zone, len, at);
}
