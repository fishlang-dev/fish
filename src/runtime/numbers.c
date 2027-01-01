// IEEE 754 binary64 to binary16 conversion, round-to-nearest ties-to-even, in pure software
// so x86-64 targets without F16C convert identically with no double rounding.
uint16_t fsh_rt_f64_to_f16(double x) {
  uint64_t u;
  memcpy(&u, &x, 8);
  uint16_t sign = (uint16_t)((u >> 48) & 0x8000u);
  int exp = (int)((u >> 52) & 0x7ffu);
  uint64_t frac = u & 0x000fffffffffffffULL;
  if (exp == 0x7ff) {
    if (frac != 0) return 0x7e00u;
    return (uint16_t)(sign | 0x7c00u);
  }
  if (exp == 0) return sign;
  int e = exp - 1023;
  if (e > 15) return (uint16_t)(sign | 0x7c00u);
  if (e >= -14) {
    int hexp = e + 15;
    uint16_t mant = (uint16_t)(frac >> 42);
    uint64_t rem = frac & 0x000003ffffffffffULL;
    uint64_t half_ulp = 1ULL << 41;
    if (rem > half_ulp || (rem == half_ulp && (mant & 1u))) {
      mant++;
      if (mant == 0x400u) {
        mant = 0;
        hexp++;
        if (hexp == 31) return (uint16_t)(sign | 0x7c00u);
      }
    }
    return (uint16_t)(sign | ((uint16_t)hexp << 10) | mant);
  }
  if (e < -25) return sign;
  uint64_t sig = (1ULL << 52) | frac;
  int shift = 28 - e;
  uint16_t mant = (uint16_t)(sig >> shift);
  uint64_t mask = (1ULL << shift) - 1ULL;
  uint64_t rem = sig & mask;
  uint64_t half_ulp = 1ULL << (shift - 1);
  if (rem > half_ulp || (rem == half_ulp && (mant & 1u))) mant++;
  return (uint16_t)(sign | mant);
}

// IEEE 754 binary16 to binary64 exact widening in pure software.
double fsh_rt_f16_to_f64(uint16_t bits) {
  uint64_t sign = (uint64_t)(bits & 0x8000u) << 48;
  int exp = (bits >> 10) & 0x1fu;
  uint64_t frac = bits & 0x03ffu;
  uint64_t u;
  if (exp == 0) {
    if (frac == 0) {
      u = sign;
    } else {
      int e = -14;
      while ((frac & 0x0400u) == 0) {
        frac <<= 1;
        e--;
      }
      frac &= 0x03ffu;
      u = sign | ((uint64_t)(e + 1023) << 52) | (frac << 42);
    }
  } else if (exp == 31) {
    u = frac == 0 ? (sign | 0x7ff0000000000000ULL) : 0x7ff8000000000000ULL;
  } else {
    u = sign | ((uint64_t)(exp - 15 + 1023) << 52) | (frac << 42);
  }
  double out;
  memcpy(&out, &u, 8);
  return out;
}

double fsh_rt_f16round(double x) {
  return fsh_rt_f16_to_f64(fsh_rt_f64_to_f16(x));
}

// The bytes of JavaScript white space or a line terminator starting at p, or 0: what parseInt,
// parseFloat and Number skip.
static int64_t fsh_js_space(const unsigned char *p, int64_t n) {
  if (n >= 1 && (p[0] == ' ' || (p[0] >= '\t' && p[0] <= '\r'))) return 1;
  if (n >= 2 && p[0] == 0xC2 && p[1] == 0xA0) return 2;
  if (n < 3) return 0;
  if (p[0] == 0xE1 && p[1] == 0x9A && p[2] == 0x80) return 3;
  if (p[0] == 0xE2 && p[1] == 0x80 && (p[2] <= 0x8A || p[2] == 0xA8 || p[2] == 0xA9 || p[2] == 0xAF)) return 3;
  if (p[0] == 0xE2 && p[1] == 0x81 && p[2] == 0x9F) return 3;
  if (p[0] == 0xE3 && p[1] == 0x80 && p[2] == 0x80) return 3;
  if (p[0] == 0xEF && p[1] == 0xBB && p[2] == 0xBF) return 3;
  return 0;
}

static int64_t fsh_js_skip(const unsigned char *p, int64_t n) {
  int64_t i = 0, w;
  while (i < n && (w = fsh_js_space(p + i, n - i)) > 0) i += w;
  return i;
}

static int fsh_digit(unsigned char c) {
  if (c >= '0' && c <= '9') return c - '0';
  if (c >= 'a' && c <= 'z') return c - 'a' + 10;
  if (c >= 'A' && c <= 'Z') return c - 'A' + 10;
  return 99;
}

// JavaScript's parseInt, its NaN as a false result: white space, a sign, '0x' when the radix is
// 16 or not given (0), then the longest run of digits. A value past the i64 range is false too.
int fsh_rt_parse_int(fsh_str *s, int64_t radix, int64_t *out) {
  FSH_OPEN(s);
  const unsigned char *p = s ? (const unsigned char *)s->bytes : NULL;
  int64_t n = s ? s->length : 0, i = fsh_js_skip(p, n);
  FSH_ASSUME(i >= 0 && i <= n); // skipping white space stays within the string
  int negative = i < n && p[i] == '-';
  if (i < n && (p[i] == '-' || p[i] == '+')) i++;
  if (radix != 0 && (radix < 2 || radix > 36)) return 0;
  if ((radix == 0 || radix == 16) && i + 1 < n && p[i] == '0' && (p[i + 1] == 'x' || p[i + 1] == 'X')) {
    i += 2;
    radix = 16;
  }
  if (radix == 0) radix = 10;
  int64_t v = 0, start = i;
  for (; i < n && fsh_digit(p[i]) < radix; i++) {
    int64_t d = fsh_digit(p[i]);
    if (__builtin_mul_overflow(v, radix, &v) || (negative ? __builtin_sub_overflow(v, d, &v) : __builtin_add_overflow(v, d, &v))) return 0;
  }
  *out = v;
  return i > start;
}

// The length of the longest StrDecimalLiteral at p, without its sign: digits with an optional
// fraction, or a fraction alone, then an optional exponent, or 'Infinity'; 0 when there is none.
static int64_t fsh_js_decimal(const unsigned char *p, int64_t n) {
  if (n >= 8 && memcmp(p, "Infinity", 8) == 0) return 8;
  int64_t i = 0, digits = 0;
  while (i < n && p[i] >= '0' && p[i] <= '9') i++, digits++;
  if (i < n && p[i] == '.') {
    i++;
    while (i < n && p[i] >= '0' && p[i] <= '9') i++, digits++;
  }
  if (digits == 0) return 0;
  if (i < n && (p[i] == 'e' || p[i] == 'E')) {
    int64_t j = i + 1;
    if (j < n && (p[j] == '+' || p[j] == '-')) j++;
    if (j < n && p[j] >= '0' && p[j] <= '9') {
      while (j < n && p[j] >= '0' && p[j] <= '9') j++;
      i = j;
    }
  }
  return i;
}

// The double a decimal literal of 'length' bytes at p reads as, sign included.
static double fsh_js_strtod(const unsigned char *p, int64_t length) {
  int negative = length > 0 && p[0] == '-';
  int64_t sign = length > 0 && (p[0] == '-' || p[0] == '+');
  if (length - sign == 8 && memcmp(p + sign, "Infinity", 8) == 0) return negative ? -INFINITY : INFINITY;
  char *text = fsh_rt_alloc(length + 1);
  memcpy(text, p, length);
  text[length] = 0;
  double v = strtod(text, NULL);
  fsh_rt_free(text);
  return v;
}

// JavaScript's parseFloat, its NaN as a false result: white space, then the longest decimal
// literal with an optional sign.
int fsh_rt_parse_float(fsh_str *s, double *out) {
  FSH_OPEN(s);
  const unsigned char *p = s ? (const unsigned char *)s->bytes : NULL;
  int64_t n = s ? s->length : 0, i = fsh_js_skip(p, n);
  FSH_ASSUME(i >= 0 && i <= n); // skipping white space stays within the string
  int64_t sign = i < n && (p[i] == '-' || p[i] == '+');
  int64_t length = fsh_js_decimal(p + i + sign, n - i - sign);
  if (length == 0) return 0;
  *out = fsh_js_strtod(p + i, sign + length);
  return 1;
}

// JavaScript's Number of a string, its NaN as a false result: the whole string less white space
// at both ends is empty, giving 0, a '0x', '0o' or '0b' integer, or a decimal literal.
int fsh_rt_parse_number(fsh_str *s, double *out) {
  FSH_OPEN(s);
  const unsigned char *p = s ? (const unsigned char *)s->bytes : NULL;
  int64_t n = s ? s->length : 0, i = fsh_js_skip(p, n);
  FSH_ASSUME(i >= 0 && i <= n); // skipping white space stays within the string
  for (int64_t k = 1; n > i && k <= 3 && k <= n - i;) {
    if (fsh_js_space(p + n - k, k) == k) {
      n -= k;
      k = 1;
    } else k++;
  }
  if (i == n) {
    *out = 0;
    return 1;
  }
  if (n - i > 2 && p[i] == '0') {
    int radix = p[i + 1] == 'x' || p[i + 1] == 'X' ? 16 : p[i + 1] == 'o' || p[i + 1] == 'O' ? 8 : p[i + 1] == 'b' || p[i + 1] == 'B' ? 2 : 0;
    if (radix != 0) {
      // The top 64 bits, the last one also standing for any 1 below them, round once to a
      // double as an exact value would.
      int bits = radix == 16 ? 4 : radix == 8 ? 3 : 1, used = 0, sticky = 0;
      uint64_t top = 0;
      int64_t shift = 0;
      for (int64_t k = i + 2; k < n; k++) {
        int d = fsh_digit(p[k]);
        if (d >= radix) return 0;
        for (int b = bits - 1; b >= 0; b--) {
          int bit = (d >> b) & 1;
          if (used == 0 && bit == 0) continue;
          if (used < 64) {
            top = top << 1 | bit;
            used++;
          } else {
            shift++;
            sticky |= bit;
          }
        }
      }
      *out = ldexp((double)(top | (uint64_t)sticky), (int)(shift > 2000 ? 2000 : shift));
      return 1;
    }
  }
  int64_t sign = p[i] == '-' || p[i] == '+';
  int64_t length = fsh_js_decimal(p + i + sign, n - i - sign);
  if (length == 0 || length != n - i - sign) return 0;
  *out = fsh_js_strtod(p + i, n - i);
  return 1;
}

// The bytes of the next piece `at` points at, written after their length, moving past them.
static const char *fsh_piece(const char **at, int64_t *length) {
  const char *p = *at;
  for (*length = 0; *p != ':'; p++) *length = *length * 10 + (*p - '0');
  *at = p + 1 + *length;
  return p + 1;
}

// Whether a template literal type's hole takes the n bytes at p, as patternText in src/layout.fsh
// writes one: what JavaScript reads as a finite number for a `n`, and for the digits an integer may
// have at most, what one no further from zero prints as, so `-0` and `01` aren't integers.
static int fsh_hole(const char *hole, const char *p, int64_t n) {
  if (*hole == 's') return 1;
  if (*hole == 'n') {
    if (fsh_js_skip((const unsigned char *)p, n) == n) return 0;
    fsh_str *text = fsh_str_of(p, n);
    double x;
    int is = fsh_rt_parse_number(text, &x) && isfinite(x);
    fsh_rt_str_release(text);
    return is;
  }
  int negative = n > 0 && *p == '-';
  p += negative;
  n -= negative;
  if (!negative) hole = strchr(hole, ' ') + 1;
  int64_t most = 0;
  while (hole[most] >= '0' && hole[most] <= '9') most++;
  if (n == 0 || n > most || (*p == '0' && (negative || n > 1))) return 0;
  for (int64_t i = 0; i < n; i++) if (p[i] < '0' || p[i] > '9') return 0;
  return n < most || memcmp(p, hole, n) <= 0;
}

// Whether s is a string of a template literal type, matched as TypeScript does: each hole but the
// last takes text up to the next piece's first occurrence, or one UTF-16 unit before another hole,
// and the last what is left before the final piece.
int32_t fsh_rt_str_fits(fsh_str *s, const char *type) {
  FSH_OPEN(s);
  const char *p = s ? s->bytes : "", *hole = type, *pieces = strchr(type, '|') + 1;
  int64_t end = s ? s->length : 0, at, length;
  const char *piece = fsh_piece(&pieces, &at);
  if (end < at || memcmp(p, piece, at) != 0) return 0;
  piece = fsh_piece(&pieces, &length);
  end -= length;
  if (end < at || memcmp(p + end, piece, length) != 0) return 0;
  // Set while a hole before took the first of the two units of the character at `at`.
  int half = 0;
  for (;;) {
    const char *next = strchr(hole, ';') + 1;
    int split = half;
    int64_t to = end;
    length = 0;
    if (*next != '|') {
      piece = fsh_piece(&pieces, &length);
      to = at + (half ? 4 : 0);
      half = 0;
      if (length > 0) {
        while (to + length <= end && memcmp(p + to, piece, length) != 0) to++;
        if (to + length > end) return 0;
      } else if (!split) {
        if (at >= end) return 0;
        unsigned char c = p[at];
        half = split = c >= 0xF0;
        if (!half) to += c < 0x80 ? 1 : c < 0xE0 ? 2 : 3;
      }
    }
    if (split ? *hole != 's' : !fsh_hole(hole, p + at, to - at)) return 0;
    if (*next == '|') return 1;
    at = to + length;
    hole = next;
  }
}

// A float as console.log prints one, which, unlike String(x), keeps the sign of -0.
char *fsh_rt_format_f64(double x, char *out) { return x == 0 && signbit(x) ? strcpy(out, "-0") : fsh_format(x, 0, out); }

fsh_str *fsh_rt_str_from_f64(double x);

// JavaScript's toFixed: the integer nearest x times 10 to the digits, the larger of two equally
// near, from x's exact decimal expansion, which printf gives; NaN and anything from 1e21 up
// print as they otherwise would.
fsh_str *fsh_rt_to_fixed(double x, int64_t f) {
  if (x != x || fabs(x) >= 1e21) return fsh_rt_str_from_f64(x);
  char exact[1200];
  snprintf(exact, sizeof exact, "%.1100f", fabs(x));
  int64_t whole = strchr(exact, '.') - exact;
  char *digits = fsh_rt_alloc(whole + f + 3);
  digits[0] = '0';
  memcpy(digits + 1, exact, whole);
  memcpy(digits + 1 + whole, exact + whole + 1, f);
  if (exact[whole + 1 + f] >= '5') {
    int64_t i = whole + f;
    for (; digits[i] == '9'; i--) digits[i] = '0';
    digits[i]++;
  }
  int64_t lead = digits[0] == '0' ? 1 : 0;
  char *out = fsh_rt_alloc(whole + f + 4);
  int64_t n = 0;
  if (x < 0) out[n++] = '-';
  memcpy(out + n, digits + lead, whole + 1 - lead);
  n += whole + 1 - lead;
  if (f > 0) {
    out[n++] = '.';
    memcpy(out + n, digits + 1 + whole, f);
    n += f;
  }
  fsh_str *s = fsh_str_of(out, n);
  fsh_rt_free(digits);
  fsh_rt_free(out);
  return s;
}

static int fsh_digits128(unsigned __int128 magnitude, int negative, char *out);

fsh_str *fsh_rt_int_to_fixed(__int128 v, int32_t is_signed, int64_t f) {
  char text[41];
  int negative = is_signed && v < 0;
  int n = fsh_digits128(negative ? -(unsigned __int128)v : (unsigned __int128)v, negative, text);
  fsh_str *s = fsh_str_new(n + (f > 0 ? f + 1 : 0));
  memcpy(s->own, text, n);
  if (f > 0) {
    s->own[n] = '.';
    memset(s->own + n + 1, '0', f);
  }
  return fsh_str_done(s);
}

// The k significant digits of x > 0, finite, the nearest from its exact decimal value and the
// larger of two equally near, as toPrecision and toExponential pick them, into digits; gives the
// power of ten of the first. k of 0 gives the fewest digits that read back as x, as String(x)
// writes them, and sets k.
static int fsh_significant(double x, int *k, char *digits) {
  char text[800];
  if (*k == 0) {
    for (*k = 1; *k < 17; (*k)++) {
      snprintf(text, sizeof text, "%.*e", *k - 1, x);
      if (strtod(text, NULL) == x) break;
    }
    snprintf(text, sizeof text, "%.*e", *k - 1, x);
    digits[0] = text[0];
    if (*k > 1) memcpy(digits + 1, text + 2, *k - 1);
    return atoi(strchr(text, 'e') + 1);
  }
  // 780 places hold a double's whole exact expansion, so printf rounds nothing here.
  snprintf(text, sizeof text, "%.780e", x);
  int e = atoi(strchr(text, 'e') + 1);
  char exact[790];
  exact[0] = text[0];
  memcpy(exact + 1, text + 2, 780);
  memcpy(digits, exact, *k);
  if (exact[*k] >= '5') {
    int i = *k - 1;
    for (; i >= 0 && digits[i] == '9'; i--) digits[i] = '0';
    if (i < 0) {
      digits[0] = '1';
      e++;
    } else digits[i]++;
  }
  return e;
}

// JavaScript's toExponential: f digits after the point, or as many as String(x) needs when f is
// -1. NaN and the infinities print as String(x) does.
fsh_str *fsh_rt_to_exponential(double x, int64_t f) {
  if (!isfinite(x)) return fsh_rt_str_from_f64(x);
  char out[128], digits[110];
  int n = 0, k = (int)f + 1, e = 0;
  if (x < 0) {
    out[n++] = '-';
    x = -x;
  }
  if (x == 0) {
    if (k == 0) k = 1;
    memset(digits, '0', k);
  } else e = fsh_significant(x, &k, digits);
  out[n++] = digits[0];
  if (k > 1) {
    out[n++] = '.';
    memcpy(out + n, digits + 1, k - 1);
    n += k - 1;
  }
  n += snprintf(out + n, sizeof out - n, "e%c%d", e < 0 ? '-' : '+', e < 0 ? -e : e);
  return fsh_str_of(out, n);
}

// JavaScript's toPrecision: p significant digits, or String(x) when p is 0, written with an exponent when the first digit's
// power of ten is below -6 or at least p. NaN and the infinities print as String(x) does.
fsh_str *fsh_rt_to_precision(double x, int64_t p) {
  if (p == 0 || !isfinite(x)) return fsh_rt_str_from_f64(x);
  char out[256], digits[110];
  int n = 0, k = (int)p, e = 0;
  if (x < 0) {
    out[n++] = '-';
    x = -x;
  }
  if (x == 0) memset(digits, '0', k);
  else e = fsh_significant(x, &k, digits);
  if (e < -6 || e >= k) {
    out[n++] = digits[0];
    if (k > 1) {
      out[n++] = '.';
      memcpy(out + n, digits + 1, k - 1);
      n += k - 1;
    }
    n += snprintf(out + n, sizeof out - n, "e%c%d", e < 0 ? '-' : '+', e < 0 ? -e : e);
  } else if (e >= 0) {
    memcpy(out + n, digits, e + 1);
    n += e + 1;
    if (e + 1 < k) {
      out[n++] = '.';
      memcpy(out + n, digits + e + 1, k - e - 1);
      n += k - e - 1;
    }
  } else {
    out[n++] = '0';
    out[n++] = '.';
    memset(out + n, '0', -(e + 1));
    n += -(e + 1);
    memcpy(out + n, digits, k);
    n += k;
  }
  return fsh_str_of(out, n);
}

fsh_str *fsh_rt_str_from_f32(float x);

// toString(radix) on an integer: its exact digits, as a bigint's.
fsh_str *fsh_rt_int_radix(__int128 v, int32_t is_signed, int64_t radix) {
  int negative = is_signed && v < 0;
  unsigned __int128 rest = negative ? -(unsigned __int128)v : (unsigned __int128)v;
  char text[130];
  int at = sizeof text;
  do {
    text[--at] = "0123456789abcdefghijklmnopqrstuvwxyz"[(int)(rest % (unsigned)radix)];
    rest /= (unsigned)radix;
  } while (rest);
  if (negative) text[--at] = '-';
  return fsh_str_of(text + at, sizeof text - at);
}

// The exponent of x read as an integer times 2 to it, as V8's Double::Exponent gives it.
static int fsh_double_exponent(double x) {
  uint64_t bits;
  memcpy(&bits, &x, sizeof bits);
  int biased = (int)((bits >> 52) & 0x7ff);
  return biased == 0 ? -1074 : biased - 1075;
}

// toString(radix) on a float, as V8's DoubleToRadixCString writes it: fraction digits only
// while they still tell doubles apart, rounded half to even, and integer digits past the
// double's precision written as zeros. Radix 10 is String(x).
fsh_str *fsh_rt_float_radix(double x, int32_t single, int64_t radix) {
  if (radix == 10) return single ? fsh_rt_str_from_f32((float)x) : fsh_rt_str_from_f64(x);
  if (x != x) return fsh_rt_str_from_cstring("NaN");
  if (isinf(x)) return fsh_rt_str_from_cstring(x < 0 ? "-Infinity" : "Infinity");
  static const char chars[] = "0123456789abcdefghijklmnopqrstuvwxyz";
  char buffer[2200];
  int integer_cursor = sizeof buffer / 2;
  int fraction_cursor = integer_cursor;
  int negative = x < 0;
  if (negative) x = -x;
  double integer = floor(x);
  double fraction = x - integer;
  double delta = 0.5 * (nextafter(x, INFINITY) - x);
  if (delta < nextafter(0.0, 1.0)) delta = nextafter(0.0, 1.0);
  if (fraction >= delta) {
    buffer[fraction_cursor++] = '.';
    do {
      fraction *= radix;
      delta *= radix;
      int digit = (int)fraction;
      buffer[fraction_cursor++] = chars[digit];
      fraction -= digit;
      if (fraction > 0.5 || (fraction == 0.5 && (digit & 1))) {
        if (fraction + delta > 1) {
          for (;;) {
            fraction_cursor--;
            if (fraction_cursor == (int)sizeof buffer / 2) {
              integer += 1;
              break;
            }
            char c = buffer[fraction_cursor];
            int last = c > '9' ? c - 'a' + 10 : c - '0';
            if (last + 1 < radix) {
              buffer[fraction_cursor++] = chars[last + 1];
              break;
            }
          }
          break;
        }
      }
    } while (fraction >= delta);
  }
  while (fsh_double_exponent(integer / radix) > 0) {
    integer /= radix;
    buffer[--integer_cursor] = '0';
  }
  do {
    double remainder = fmod(integer, (double)radix);
    buffer[--integer_cursor] = chars[(int)remainder];
    integer = (integer - remainder) / radix;
  } while (integer > 0);
  if (negative) buffer[--integer_cursor] = '-';
  return fsh_str_of(buffer + integer_cursor, fraction_cursor - integer_cursor);
}

char *fsh_rt_format_f32(float x, char *out) { return x == 0 && signbit(x) ? strcpy(out, "-0") : fsh_format(x, 1, out); }

fsh_str *fsh_rt_str_from_f64(double x) {
  char text[32];
  fsh_format(x, 0, text);
  return fsh_str_of(text, strlen(text));
}

fsh_str *fsh_rt_str_from_f32(float x) {
  char text[32];
  fsh_format(x, 1, text);
  return fsh_str_of(text, strlen(text));
}

// Set by std:durable for the next JSON text this thread writes or reads, whose floats then keep the
// values JSON has no way to write: an infinity as 1e999, which reads back as one, NaN as 2e999, which
// only such a read takes for NaN, and -0 with its sign.
static __thread int32_t fsh_json_exact;

void fsh_rt_json_exact(void) {
  fsh_json_exact = 1;
}

static int32_t fsh_json_exactly(void) {
  int32_t exact = fsh_json_exact;
  fsh_json_exact = 0;
  return exact;
}

// JSON text being written, in a buffer that doubles as it fills.
typedef struct fsh_json_out {
  char *bytes;
  int64_t length;
  int64_t room;
  int32_t exact;
} fsh_json_out;

fsh_json_out *fsh_rt_json_new(void) {
  fsh_json_out *w = fsh_rt_alloc(sizeof(fsh_json_out));
  w->room = 64;
  w->length = 0;
  w->exact = fsh_json_exactly();
  w->bytes = fsh_rt_alloc(w->room);
  return w;
}

void fsh_rt_json_raw(fsh_json_out *w, const char *p, int64_t n) {
  int64_t need = 0;
  if (n < 0 || __builtin_add_overflow(w->length, n, &need)) fsh_rt_panic("capacity overflow\n");
  if (need > w->room) {
    int64_t room = w->room;
    while (room < need) {
      if (room > INT64_MAX / 2) { room = need; break; }
      room *= 2;
    }
    char *bytes = fsh_rt_alloc(room);
    memcpy(bytes, w->bytes, w->length);
    fsh_rt_free(w->bytes);
    w->bytes = bytes;
    w->room = room;
  }
  memcpy(w->bytes + w->length, p, n);
  w->length = need;
}

#ifdef __linux__
// A checked 128-bit multiply, which LLVM calls for and libgcc doesn't have: the product, wrapped,
// and whether it overflowed. Weak, so compiler-rt's own is the one used where that is linked.
__attribute__((weak)) __int128 __muloti4(__int128 a, __int128 b, int *overflow) {
  const __int128 lowest = (__int128)((unsigned __int128)1 << 127);
  const __int128 highest = ~lowest;
  __int128 product = (__int128)((unsigned __int128)a * (unsigned __int128)b);
  *overflow = 0;
  if (a == lowest) { *overflow = b != 0 && b != 1; return product; }
  if (b == lowest) { *overflow = a != 0 && a != 1; return product; }
  __int128 x = a < 0 ? -a : a;
  __int128 y = b < 0 ? -b : b;
  if (x < 2 || y < 2) return product;
  *overflow = (a < 0) == (b < 0) ? x > highest / y : x > lowest / -y;
  return product;
}
#endif

// A 128-bit integer's decimal digits, which printf can't write: its length in out, which holds 41.
static int fsh_digits128(unsigned __int128 magnitude, int negative, char *out) {
  char reversed[40];
  int n = 0;
  do {
    reversed[n++] = (char)('0' + (int)(magnitude % 10));
    magnitude /= 10;
  } while (magnitude);
  int length = 0;
  if (negative) out[length++] = '-';
  while (n) out[length++] = reversed[--n];
  out[length] = 0;
  return length;
}

static int fsh_i128_digits(__int128 v, char *out) {
  return fsh_digits128(v < 0 ? -(unsigned __int128)v : (unsigned __int128)v, v < 0, out);
}

char *fsh_rt_format_i128(__int128 v, char *out) { fsh_i128_digits(v, out); return out; }
char *fsh_rt_format_u128(unsigned __int128 v, char *out) { fsh_digits128(v, 0, out); return out; }

fsh_str *fsh_rt_str_from_i128(__int128 v) {
  char text[41];
  fsh_i128_digits(v, text);
  return fsh_rt_str_from_cstring(text);
}

fsh_str *fsh_rt_str_from_u128(unsigned __int128 v) {
  char text[41];
  fsh_digits128(v, 0, text);
  return fsh_rt_str_from_cstring(text);
}

// A bigint: immutable once made and shared by count. Its magnitude is 'length' 32-bit limbs,
// least significant first, with no zero limb on top; zero has none and is never negative.
typedef struct fsh_big {
  int64_t count;
  int32_t negative;
  int64_t length;
  uint32_t limbs[];
} fsh_big;

static fsh_big *fsh_big_new(int64_t length) {
  fsh_big *b = fsh_rt_alloc(sizeof(fsh_big) + (length ? length : 1) * sizeof(uint32_t));
  b->count = 1;
  b->negative = 0;
  b->length = length;
  memset(b->limbs, 0, (length ? length : 1) * sizeof(uint32_t));
  return b;
}

static fsh_big *fsh_big_trim(fsh_big *b, int negative) {
  while (b->length && !b->limbs[b->length - 1]) b->length--;
  b->negative = b->length ? negative : 0;
  return b;
}

// A count below zero marks a constant the compiler made, never counted or freed.
void fsh_rt_big_retain(fsh_big *b) {
  if (b && __atomic_load_n(&b->count, __ATOMIC_RELAXED) >= 0) __atomic_fetch_add(&b->count, 1, __ATOMIC_RELAXED);
}

void fsh_rt_big_release(fsh_big *b) {
  if (b && __atomic_load_n(&b->count, __ATOMIC_RELAXED) >= 0 && __atomic_sub_fetch(&b->count, 1, __ATOMIC_ACQ_REL) == 0) fsh_rt_free(b);
}

static _Noreturn void fsh_big_panic(const char *where, const char *reason) {
  fflush(stdout);
  fputs(where, stderr);
  fsh_rt_panic(reason);
}

fsh_big *fsh_rt_big_from_u128(unsigned __int128 magnitude, int32_t negative) {
  fsh_big *b = fsh_big_new(4);
  for (int i = 0; i < 4; i++) b->limbs[i] = (uint32_t)(magnitude >> (32 * i));
  return fsh_big_trim(b, negative);
}

fsh_big *fsh_rt_big_from_i128(__int128 v) {
  return fsh_rt_big_from_u128(v < 0 ? -(unsigned __int128)v : (unsigned __int128)v, v < 0);
}

static int fsh_mag_cmp(const fsh_big *a, const fsh_big *b) {
  if (a->length != b->length) return a->length < b->length ? -1 : 1;
  for (int64_t i = a->length; i-- > 0;) if (a->limbs[i] != b->limbs[i]) return a->limbs[i] < b->limbs[i] ? -1 : 1;
  return 0;
}

int32_t fsh_rt_big_compare(const fsh_big *a, const fsh_big *b) {
  if (a->negative != b->negative) return a->negative ? -1 : 1;
  int c = fsh_mag_cmp(a, b);
  return a->negative ? -c : c;
}

_Bool fsh_rt_big_equal(const fsh_big *a, const fsh_big *b) { return fsh_rt_big_compare(a, b) == 0; }

static fsh_big *fsh_mag_add(const fsh_big *a, const fsh_big *b, int negative) {
  if (a->length < b->length) return fsh_mag_add(b, a, negative);
  fsh_big *r = fsh_big_new(a->length + 1);
  uint64_t carry = 0;
  for (int64_t i = 0; i < a->length; i++) {
    uint64_t t = (uint64_t)a->limbs[i] + (i < b->length ? b->limbs[i] : 0) + carry;
    r->limbs[i] = (uint32_t)t;
    carry = t >> 32;
  }
  r->limbs[a->length] = (uint32_t)carry;
  return fsh_big_trim(r, negative);
}

// |a| - |b|, where |a| >= |b|.
static fsh_big *fsh_mag_sub(const fsh_big *a, const fsh_big *b, int negative) {
  fsh_big *r = fsh_big_new(a->length);
  int64_t borrow = 0;
  for (int64_t i = 0; i < a->length; i++) {
    int64_t t = (int64_t)a->limbs[i] - (i < b->length ? b->limbs[i] : 0) - borrow;
    borrow = t < 0;
    r->limbs[i] = (uint32_t)(t + (borrow ? ((int64_t)1 << 32) : 0));
  }
  return fsh_big_trim(r, negative);
}

// a + b, with b's sign flipped when flip is set.
static fsh_big *fsh_big_add(const fsh_big *a, const fsh_big *b, int flip) {
  int bn = b->length ? b->negative ^ flip : 0;
  if (a->negative == bn) return fsh_mag_add(a, b, a->negative);
  return fsh_mag_cmp(a, b) >= 0 ? fsh_mag_sub(a, b, a->negative) : fsh_mag_sub(b, a, bn);
}

fsh_big *fsh_rt_big_add(const fsh_big *a, const fsh_big *b) { return fsh_big_add(a, b, 0); }
fsh_big *fsh_rt_big_sub(const fsh_big *a, const fsh_big *b) { return fsh_big_add(a, b, 1); }

fsh_big *fsh_rt_big_mul(const fsh_big *a, const fsh_big *b) {
  fsh_big *r = fsh_big_new(a->length + b->length);
  for (int64_t i = 0; i < a->length; i++) {
    uint64_t carry = 0;
    for (int64_t j = 0; j < b->length; j++) {
      uint64_t t = (uint64_t)a->limbs[i] * b->limbs[j] + r->limbs[i + j] + carry;
      r->limbs[i + j] = (uint32_t)t;
      carry = t >> 32;
    }
    r->limbs[i + b->length] = (uint32_t)carry;
  }
  return fsh_big_trim(r, a->negative ^ b->negative);
}

// |a| divided by |b|, which isn't zero: the quotient and remainder magnitudes,
// using Knuth's Algorithm D for multi-limb divisors.
static void fsh_mag_divmod(const fsh_big *a, const fsh_big *b, fsh_big **quotient, fsh_big **remainder) {
  fsh_big *q = fsh_big_new(a->length), *r = fsh_big_new(b->length + 1);
  r->length = 0;
  if (a->length < b->length) {
    if (a->length > 0) memcpy(r->limbs, a->limbs, (size_t)a->length * sizeof(uint32_t));
    r->length = a->length;
  } else if (b->length == 1) {
    uint64_t rest = 0;
    for (int64_t i = a->length; i-- > 0;) {
      uint64_t t = (rest << 32) | a->limbs[i];
      q->limbs[i] = (uint32_t)(t / b->limbs[0]);
      rest = t % b->limbs[0];
    }
    r->limbs[0] = (uint32_t)rest;
    r->length = 1;
  } else if (b->length >= 2) {
    int64_t n = b->length;
    int64_t m = a->length - n;
    int s = __builtin_clz(b->limbs[n - 1]);
    uint32_t *un = fsh_xcalloc((size_t)(a->length + 1), sizeof(uint32_t));
    uint32_t *vn = fsh_xcalloc((size_t)n, sizeof(uint32_t));
    if (s > 0) {
      for (int64_t i = n - 1; i > 0; i--) vn[i] = (b->limbs[i] << s) | (b->limbs[i - 1] >> (32 - s));
      vn[0] = b->limbs[0] << s;
      un[a->length] = a->limbs[a->length - 1] >> (32 - s);
      for (int64_t i = a->length - 1; i > 0; i--) un[i] = (a->limbs[i] << s) | (a->limbs[i - 1] >> (32 - s));
      un[0] = a->limbs[0] << s;
    } else {
      memcpy(vn, b->limbs, (size_t)n * sizeof(uint32_t));
      memcpy(un, a->limbs, (size_t)a->length * sizeof(uint32_t));
      un[a->length] = 0;
    }
    const uint64_t base = (uint64_t)1 << 32;
    for (int64_t j = m; j >= 0; j--) {
      uint64_t num = ((uint64_t)un[j + n] << 32) | un[j + n - 1];
      uint64_t qhat = num / vn[n - 1];
      uint64_t rhat = num % vn[n - 1];
      while (qhat >= base || qhat * vn[n - 2] > (rhat << 32) + un[j + n - 2]) {
        qhat--;
        rhat += vn[n - 1];
        if (rhat >= base) break;
      }
      uint64_t borrow = 0;
      for (int64_t i = 0; i < n; i++) {
        uint64_t prod = qhat * vn[i];
        uint64_t sub = (prod & 0xFFFFFFFFULL) + borrow;
        uint64_t cur = un[j + i];
        un[j + i] = (uint32_t)(cur - sub);
        borrow = (prod >> 32) + (cur < sub ? ((sub - cur - 1) >> 32) + 1 : 0);
      }
      int64_t top = (int64_t)un[j + n] - (int64_t)borrow;
      un[j + n] = (uint32_t)top;
      q->limbs[j] = (uint32_t)qhat;
      if (top < 0) {
        q->limbs[j]--;
        uint64_t carry = 0;
        for (int64_t i = 0; i < n; i++) {
          uint64_t sum = (uint64_t)un[j + i] + vn[i] + carry;
          un[j + i] = (uint32_t)sum;
          carry = sum >> 32;
        }
        un[j + n] = (uint32_t)((uint64_t)un[j + n] + carry);
      }
    }
    if (s > 0) {
      for (int64_t i = 0; i < n - 1; i++) r->limbs[i] = (un[i] >> s) | (un[i + 1] << (32 - s));
      r->limbs[n - 1] = un[n - 1] >> s;
    } else {
      memcpy(r->limbs, un, (size_t)n * sizeof(uint32_t));
    }
    r->length = n;
    while (r->length && !r->limbs[r->length - 1]) r->length--;
    free(un);
    free(vn);
  }
  *quotient = q;
  *remainder = r;
}

// Division truncates and a remainder takes the dividend's sign, as JavaScript's do.
fsh_big *fsh_rt_big_div(const fsh_big *a, const fsh_big *b, int32_t remainder, const char *where) {
  if (!b->length) fsh_big_panic(where, "Division by zero\n");
  fsh_big *q, *r;
  fsh_mag_divmod(a, b, &q, &r);
  if (remainder) {
    fsh_rt_free(q);
    return fsh_big_trim(r, a->negative);
  }
  fsh_rt_free(r);
  return fsh_big_trim(q, a->negative ^ b->negative);
}

fsh_big *fsh_rt_big_neg(const fsh_big *a) {
  fsh_big *r = fsh_big_new(a->length);
  memcpy(r->limbs, a->limbs, a->length * sizeof(uint32_t));
  return fsh_big_trim(r, !a->negative);
}

// The most bits a bigint may hold, as V8 allows.
#define FSH_BIG_MOST_BITS ((uint64_t)1 << 30)

static _Noreturn void fsh_big_too_big(const char *where) { fsh_big_panic(where, "Maximum BigInt size exceeded\n"); }

// A count of bits from a bigint, past which no result could be held.
static uint64_t fsh_big_small(const fsh_big *n, const char *where) {
  if (n->length > 1 || (n->length && n->limbs[0] > FSH_BIG_MOST_BITS)) fsh_big_too_big(where);
  return n->length ? n->limbs[0] : 0;
}

// The bits a magnitude takes.
static uint64_t fsh_big_bits(const fsh_big *a) {
  if (!a->length) return 0;
  return (uint64_t)(a->length - 1) * 32 + (32 - __builtin_clz(a->limbs[a->length - 1]));
}

fsh_big *fsh_rt_big_pow(const fsh_big *a, const fsh_big *e, const char *where) {
  if (e->negative) fsh_big_panic(where, "Exponent must be non-negative\n");
  // Checked before anything is made, so a panic leaves nothing behind.
  uint64_t n = a->length > 1 || (a->length == 1 && a->limbs[0] > 1) ? fsh_big_small(e, where) : 0;
  // At least (bits - 1) * n + 1 bits, and about n * log2|a|, which a power past the limit is
  // refused on before any multiplying.
  if (n) {
    uint64_t bits = fsh_big_bits(a);
    double lead = a->limbs[a->length - 1] + (a->length > 1 ? a->limbs[a->length - 2] / 4294967296.0 : 0);
    double log2a = (a->length - 1) * 32.0 + log2(lead);
    if ((bits - 1) * n + 1 > FSH_BIG_MOST_BITS || (double)n * log2a > (double)FSH_BIG_MOST_BITS) fsh_big_too_big(where);
  }
  fsh_big *result = fsh_rt_big_from_u128(1, 0), *base = fsh_rt_big_neg(a);
  base->negative = a->negative;
  if (!(a->length == 1 && a->limbs[0] == 1) && a->length) {
    for (; n; n >>= 1) {
      if (n & 1) {
        fsh_big *next = fsh_rt_big_mul(result, base);
        fsh_rt_free(result);
        result = next;
      }
      if (n > 1) {
        fsh_big *squared = fsh_rt_big_mul(base, base);
        fsh_rt_free(base);
        base = squared;
      }
    }
  } else if (!a->length) {
    // 0n ** 0n is 1n; any other power of zero is zero.
    if (e->length) result->length = 0;
  } else if (a->negative && e->length && (e->limbs[0] & 1)) {
    result->negative = 1;
  }
  fsh_rt_free(base);
  return result;
}

// |a| shifted right by n bits; 'rounded' is set when any one bit shifted out was set.
static fsh_big *fsh_mag_shr(const fsh_big *a, uint64_t n, int *rounded) {
  int64_t whole = (int64_t)(n / 32), bits = (int64_t)(n % 32);
  *rounded = 0;
  for (int64_t i = 0; i < whole && i < a->length; i++) if (a->limbs[i]) *rounded = 1;
  if (bits && whole < a->length && (a->limbs[whole] & (((uint32_t)1 << bits) - 1))) *rounded = 1;
  int64_t length = a->length > whole ? a->length - whole : 0;
  fsh_big *r = fsh_big_new(length);
  for (int64_t i = 0; i < length; i++) {
    uint64_t pair = a->limbs[i + whole] | (i + whole + 1 < a->length ? (uint64_t)a->limbs[i + whole + 1] << 32 : 0);
    r->limbs[i] = (uint32_t)(pair >> bits);
  }
  return r;
}

// a << n, or a >> -n; a right shift floors, as JavaScript's does.
fsh_big *fsh_rt_big_shift(const fsh_big *a, const fsh_big *count, int32_t right, const char *where) {
  if (count->negative) right = !right;
  if (!a->length) return fsh_big_new(0);
  if (right) {
    uint64_t n = count->length > 1 ? UINT64_MAX : count->length ? count->limbs[0] : 0;
    int rounded;
    fsh_big *r = fsh_big_trim(fsh_mag_shr(a, n, &rounded), a->negative);
    if (!(a->negative && rounded)) return r;
    // A negative value that lost set bits floors one further down.
    fsh_big *one = fsh_rt_big_from_u128(1, 1), *floored = fsh_rt_big_add(r, one);
    fsh_rt_free(r);
    fsh_rt_free(one);
    return floored;
  }
  uint64_t n = fsh_big_small(count, where);
  if (fsh_big_bits(a) + n > FSH_BIG_MOST_BITS) fsh_big_too_big(where);
  int64_t whole = (int64_t)(n / 32), bits = (int64_t)(n % 32);
  fsh_big *r = fsh_big_new(a->length + whole + 1);
  for (int64_t i = 0; i < a->length; i++) {
    uint64_t moved = (uint64_t)a->limbs[i] << bits;
    r->limbs[i + whole] |= (uint32_t)moved;
    r->limbs[i + whole + 1] |= (uint32_t)(moved >> 32);
  }
  return fsh_big_trim(r, a->negative);
}

// A value's two's complement in 'width' limbs, wide enough for any value in play.
static void fsh_big_twos(const fsh_big *a, uint32_t *out, int64_t width) {
  for (int64_t i = 0; i < width; i++) out[i] = i < a->length ? a->limbs[i] : 0;
  if (!a->negative) return;
  // -x is ~(x - 1).
  for (int64_t i = 0; i < width; i++) if (out[i]--) break;
  for (int64_t i = 0; i < width; i++) out[i] = ~out[i];
}

// &, | and ^ as op 0, 1 and 2, on two's complement of unbounded width.
fsh_big *fsh_rt_big_bitwise(const fsh_big *a, const fsh_big *b, int32_t op) {
  int64_t width = (a->length > b->length ? a->length : b->length) + 1;
  uint32_t *x = fsh_rt_alloc(width * sizeof(uint32_t)), *y = fsh_rt_alloc(width * sizeof(uint32_t));
  fsh_big_twos(a, x, width);
  fsh_big_twos(b, y, width);
  fsh_big *r = fsh_big_new(width);
  for (int64_t i = 0; i < width; i++) r->limbs[i] = op == 0 ? x[i] & y[i] : op == 1 ? x[i] | y[i] : x[i] ^ y[i];
  fsh_rt_free(x);
  fsh_rt_free(y);
  int negative = r->limbs[width - 1] >> 31;
  if (negative) {
    for (int64_t i = 0; i < width; i++) r->limbs[i] = ~r->limbs[i];
    for (int64_t i = 0; i < width; i++) if (++r->limbs[i]) break;
  }
  return fsh_big_trim(r, negative);
}

// BigInt.asUintN and BigInt.asIntN: the low 'bits' bits of a's two's complement, read as unsigned
// or, when 'is_signed', with the top one as the sign. A count outside 0 to 2^53 - 1 is
// JavaScript's RangeError.
fsh_big *fsh_rt_big_as_n(fsh_big *a, int64_t bits, int32_t is_signed, const char *where) {
  if (bits < 0 || bits > 9007199254740991LL) fsh_big_panic(where, "Invalid value: not (convertible to) a safe integer\n");
  if (bits == 0) return fsh_big_new(0);
  // A value that already fits is itself, however many bits are asked for.
  if ((is_signed || !a->negative) && fsh_big_bits(a) < (uint64_t)bits + (is_signed ? 0 : 1)) {
    fsh_rt_big_retain(a);
    return a;
  }
  if ((uint64_t)bits > FSH_BIG_MOST_BITS) fsh_big_too_big(where);
  int64_t width = (bits + 31) / 32;
  uint32_t top = bits % 32 ? ((uint32_t)1 << (bits % 32)) - 1 : UINT32_MAX;
  fsh_big *r = fsh_big_new(width);
  fsh_big_twos(a, r->limbs, width);
  r->limbs[width - 1] &= top;
  int negative = 0;
  if (is_signed && (r->limbs[width - 1] >> ((bits - 1) % 32)) & 1) {
    // With the sign bit set the value is r - 2^bits, whose magnitude is r negated in 'bits' bits.
    for (int64_t i = 0; i < width; i++) r->limbs[i] = ~r->limbs[i];
    for (int64_t i = 0; i < width; i++) if (++r->limbs[i]) break;
    r->limbs[width - 1] &= top;
    negative = 1;
  }
  return fsh_big_trim(r, negative);
}

// ~a is -a - 1.
fsh_big *fsh_rt_big_not(const fsh_big *a) {
  fsh_big *one = fsh_rt_big_from_u128(1, 0), *r = fsh_big_add(one, a, 0);
  fsh_rt_free(one);
  r->negative = r->length ? !r->negative : 0;
  return r;
}

// The value's digits in a radix from 2 to 36, a '-' first when it is negative.
fsh_str *fsh_rt_big_text(const fsh_big *a, int64_t radix) {
  static const char fsh_big_digits[] = "0123456789abcdefghijklmnopqrstuvwxyz";
  if ((radix & (radix - 1)) == 0) {
    if (!a->length) return fsh_rt_str_from_cstring("0");
    int shift = __builtin_ctz((unsigned)radix);
    uint32_t mask = (uint32_t)(radix - 1);
    uint64_t bits = fsh_big_bits(a);
    int64_t count = (int64_t)((bits + (uint64_t)shift - 1) / (uint64_t)shift);
    int64_t start = a->negative ? 1 : 0;
    int64_t len = count + start;
    char *digits = fsh_rt_alloc(len + 1);
    digits[len] = 0;
    int64_t at = len;
    uint64_t acc = 0;
    int have = 0;
    for (int64_t i = 0; i < a->length; i++) {
      acc |= (uint64_t)a->limbs[i] << have;
      have += 32;
      while (have >= shift && at > start) {
        digits[--at] = fsh_big_digits[acc & mask];
        acc >>= shift;
        have -= shift;
      }
    }
    while (at > start) {
      digits[--at] = fsh_big_digits[acc & mask];
      acc >>= shift;
    }
    if (a->negative) digits[0] = '-';
    fsh_str *s = fsh_rt_str_from_cstring(digits);
    fsh_rt_free(digits);
    return s;
  }
  int64_t room = a->length * 32 + 2;
  char *digits = fsh_rt_alloc(room + 1);
  int64_t at = room;
  digits[at] = 0;
  fsh_big *rest = fsh_big_new(a->length);
  memcpy(rest->limbs, a->limbs, a->length * sizeof(uint32_t));
  do {
    uint64_t r = 0;
    for (int64_t i = rest->length; i-- > 0;) {
      uint64_t t = (r << 32) | rest->limbs[i];
      rest->limbs[i] = (uint32_t)(t / radix);
      r = t % radix;
    }
    while (rest->length && !rest->limbs[rest->length - 1]) rest->length--;
    digits[--at] = fsh_big_digits[r];
  } while (rest->length);
  if (a->negative) digits[--at] = '-';
  fsh_rt_free(rest);
  fsh_str *s = fsh_rt_str_from_cstring(digits + at);
  fsh_rt_free(digits);
  return s;
}

// toString(radix), with JavaScript's RangeError for a radix it has no digits for.
fsh_str *fsh_rt_big_to_string(const fsh_big *a, int64_t radix, const char *where) {
  if (radix < 2 || radix > 36) fsh_big_panic(where, "toString() radix must be between 2 and 36\n");
  return fsh_rt_big_text(a, radix);
}

// The low 128 bits of the value's two's complement, which 'as' truncates to its type.
unsigned __int128 fsh_rt_big_low(const fsh_big *a) {
  unsigned __int128 v = 0;
  for (int64_t i = 0; i < 4 && i < a->length; i++) v |= (unsigned __int128)a->limbs[i] << (32 * i);
  return a->negative ? 0 - v : v;
}

// The nearest double, as Number(x) gives, extracting the top 53 bits with IEEE-754
// round-to-nearest-even in O(1).
double fsh_rt_big_f64(const fsh_big *a) {
  if (!a->length) return 0.0;
  uint64_t bits = fsh_big_bits(a);
  if (bits > 1024) return a->negative ? -INFINITY : INFINITY;
  if (bits <= 53) {
    uint64_t v = a->limbs[0] | (a->length > 1 ? (uint64_t)a->limbs[1] << 32 : 0);
    double x = (double)v;
    return a->negative ? -x : x;
  }
  int64_t n_top = a->length >= 3 ? 3 : 2;
  int64_t low_limb = a->length - n_top;
  unsigned __int128 hi = 0;
  for (int64_t i = a->length - 1; i >= low_limb; i--) hi = (hi << 32) | a->limbs[i];
  int lead = 32 - __builtin_clz(a->limbs[a->length - 1]);
  uint64_t hi_bits = (uint64_t)(n_top - 1) * 32 + (uint64_t)lead;
  int drop = (int)(hi_bits - 53);
  uint64_t mant = (uint64_t)(hi >> drop);
  int round_bit = (int)((hi >> (drop - 1)) & 1);
  int sticky = drop > 1 && (hi & (((unsigned __int128)1 << (drop - 1)) - 1)) != 0;
  for (int64_t i = 0; !sticky && i < low_limb; i++) if (a->limbs[i]) sticky = 1;
  if (round_bit && (sticky || (mant & 1))) mant++;
  int exp = (int)(bits - 53);
  if (mant == ((uint64_t)1 << 53)) {
    mant >>= 1;
    exp++;
  }
  if (exp > 971) return a->negative ? -INFINITY : INFINITY;
  double x = ldexp((double)mant, exp);
  return a->negative ? -x : x;
}

void fsh_rt_json_i128(fsh_json_out *w, __int128 v) {
  char text[41];
  fsh_rt_json_raw(w, text, fsh_i128_digits(v, text));
}

void fsh_rt_json_u128(fsh_json_out *w, unsigned __int128 v) {
  char text[41];
  fsh_rt_json_raw(w, text, fsh_digits128(v, 0, text));
}

void fsh_rt_json_i64(fsh_json_out *w, int64_t v) {
  char text[24];
  fsh_rt_json_raw(w, text, snprintf(text, sizeof text, "%lld", (long long)v));
}

void fsh_rt_json_u64(fsh_json_out *w, uint64_t v) {
  char text[24];
  fsh_rt_json_raw(w, text, snprintf(text, sizeof text, "%llu", (unsigned long long)v));
}

// JSON has no NaN or infinities, which JavaScript writes as null.
void fsh_rt_json_f64(fsh_json_out *w, double x, int32_t single) {
  if (w->exact && (!isfinite(x) || (x == 0 && signbit(x)))) {
    const char *text = isnan(x) ? "2e999" : x == 0 ? "-0" : x > 0 ? "1e999" : "-1e999";
    fsh_rt_json_raw(w, text, strlen(text));
    return;
  }
  if (isnan(x) || isinf(x)) {
    fsh_rt_json_raw(w, "null", 4);
    return;
  }
  char text[32];
  fsh_format(x, single, text);
  size_t len = strlen(text);
  if (w->exact && !strchr(text, '.') && !strchr(text, 'e') && !strchr(text, 'E') && len + 2 < sizeof text) {
    text[len] = '.';
    text[len + 1] = '0';
    text[len + 2] = '\0';
    len += 2;
  }
  fsh_rt_json_raw(w, text, len);
}

// A string as JSON.stringify writes it: quotes, backslashes and control characters escaped, and
// a lone surrogate as its escape of four hex digits, so the text is well-formed UTF-8.
void fsh_rt_json_string(fsh_json_out *w, fsh_str *s) {
  FSH_OPEN(s);
  const unsigned char *p = (const unsigned char *)s->bytes;
  int64_t n = s->length, from = 0, i = 0;
  fsh_rt_json_raw(w, "\"", 1);
  while (i < n) {
    unsigned char c = p[i];
    char hex[8];
    const char *escape = NULL;
    int64_t width = 1;
    if (c == '"') escape = "\\\"";
    else if (c == '\\') escape = "\\\\";
    else if (c == '\b') escape = "\\b";
    else if (c == '\f') escape = "\\f";
    else if (c == '\n') escape = "\\n";
    else if (c == '\r') escape = "\\r";
    else if (c == '\t') escape = "\\t";
    else if (c < 0x20) {
      snprintf(hex, sizeof hex, "\\" "u%04x", c);
      escape = hex;
    } else if (i + 2 < n && (fsh_high_at(p + i) || fsh_low_at(p + i))) {
      snprintf(hex, sizeof hex, "\\" "u%04x", fsh_three(p + i));
      escape = hex;
      width = 3;
    }
    if (!escape) {
      i++;
      continue;
    }
    fsh_rt_json_raw(w, (const char *)p + from, i - from);
    fsh_rt_json_raw(w, escape, strlen(escape));
    i += width;
    from = i;
  }
  fsh_rt_json_raw(w, (const char *)p + from, n - from);
  fsh_rt_json_raw(w, "\"", 1);
}

// A RawJSON's text, checked when it was made, written as it is.
void fsh_rt_json_write_raw(fsh_json_out *w, fsh_str *s) {
  FSH_OPEN(s);
  fsh_rt_json_raw(w, s->bytes, s->length);
}

// A Date's timestamp in milliseconds since 1970-01-01T00:00:00Z, written as its ISO 8601 JSON
// string, or null when outside ECMAScript's valid Date range.
void fsh_rt_json_date(fsh_json_out *w, int64_t ms) {
  if (ms < -8640000000000000LL || ms > 8640000000000000LL) {
    fsh_rt_json_raw(w, "null", 4);
    return;
  }
  int64_t days = ms / 86400000LL;
  int64_t rest = ms % 86400000LL;
  if (rest < 0) {
    days -= 1;
    rest += 86400000LL;
  }
  int64_t z = days + 719468LL;
  int64_t era = (z >= 0 ? z : z - 146096LL) / 146097LL;
  int64_t doe = z - era * 146097LL;
  int64_t yoe = (doe - doe / 1460LL + doe / 36524LL - doe / 146096LL) / 365LL;
  int64_t doy = doe - (365LL * yoe + yoe / 4LL - yoe / 100LL);
  int64_t mp = (5LL * doy + 2LL) / 153LL;
  int64_t day = doy - (153LL * mp + 2LL) / 5LL + 1LL;
  int64_t month = mp < 10 ? mp + 3 : mp - 9;
  int64_t year = yoe + era * 400LL + (month <= 2 ? 1 : 0);
  int64_t seconds = rest / 1000LL;
  int64_t hour = seconds / 3600LL;
  int64_t minute = (seconds / 60LL) % 60LL;
  int64_t second = seconds % 60LL;
  int64_t millis = rest % 1000LL;
  char buf[40];
  int n;
  if (year >= 0 && year <= 9999) {
    n = snprintf(
      buf,
      sizeof buf,
      "\"%04lld-%02lld-%02lldT%02lld:%02lld:%02lld.%03lldZ\"",
      (long long)year,
      (long long)month,
      (long long)day,
      (long long)hour,
      (long long)minute,
      (long long)second,
      (long long)millis
    );
  } else {
    char sign = year < 0 ? '-' : '+';
    long long abs_year = year < 0 ? -(long long)year : (long long)year;
    n = snprintf(
      buf,
      sizeof buf,
      "\"%c%06lld-%02lld-%02lldT%02lld:%02lld:%02lld.%03lldZ\"",
      sign,
      abs_year,
      (long long)month,
      (long long)day,
      (long long)hour,
      (long long)minute,
      (long long)second,
      (long long)millis
    );
  }
  fsh_rt_json_raw(w, buf, n);
}

fsh_str *fsh_rt_json_done(fsh_json_out *w) {
  fsh_str *s = fsh_str_of(w->bytes, w->length);
  fsh_rt_free(w->bytes);
  fsh_rt_free(w);
  return s;
}

// Where a value in compact JSON text ends: past a string's closing quote, an array's or
// object's closing bracket, or a scalar's last byte.
static int64_t fsh_json_end(const char *p, int64_t i) {
  if (p[i] == '"') {
    i++;
    while (p[i] != '"') i += p[i] == '\\' ? 2 : 1;
    return i + 1;
  }
  if (p[i] == '[' || p[i] == '{') {
    int64_t depth = 0;
    do {
      if (p[i] == '"') {
        i = fsh_json_end(p, i);
        continue;
      }
      if (p[i] == '[' || p[i] == '{') depth++;
      else if (p[i] == ']' || p[i] == '}') depth--;
      i++;
    } while (depth > 0);
    return i;
  }
  while (p[i] != ',' && p[i] != ']' && p[i] != '}' && p[i] != 0) i++;
  return i;
}

// JSON.stringify's key list and indent: the keys an object keeps, in the list's order, each
// written as its quoted JSON text, and the gap each level is indented by.
typedef struct fsh_json_shape {
  const char *keys;
  const int64_t *starts;
  int64_t count, filter;
  const char *gap;
  int64_t gap_length;
} fsh_json_shape;

static void fsh_json_line(fsh_json_out *o, const fsh_json_shape *s, int64_t depth) {
  if (s->gap_length == 0) return;
  fsh_rt_json_raw(o, "\n", 1);
  for (int64_t d = 0; d < depth; d++) fsh_rt_json_raw(o, s->gap, s->gap_length);
}

// Writes the compact value at p[*at] to o shaped as s says, leaving *at past it.
static void fsh_json_shaped(fsh_json_out *o, const char *p, int64_t *at, const fsh_json_shape *s, int64_t depth) {
  int64_t i = *at;
  char open = p[i];
  if (open != '[' && open != '{') {
    *at = fsh_json_end(p, i);
    fsh_rt_json_raw(o, p + i, *at - i);
    return;
  }
  int object = open == '{';
  char close = object ? '}' : ']';
  // Each member as where its key starts, its key's length and where its value starts.
  int64_t room = 8, n = 0;
  int64_t *members = fsh_rt_alloc(room * 3 * sizeof(int64_t));
  i++;
  while (p[i] != close) {
    if (n == room) {
      int64_t *more = fsh_rt_alloc(room * 6 * sizeof(int64_t));
      memcpy(more, members, room * 3 * sizeof(int64_t));
      fsh_rt_free(members);
      members = more;
      room *= 2;
    }
    int64_t key = i, length = 0;
    if (object) {
      i = fsh_json_end(p, i);
      length = i - key;
      i++;
    }
    members[n * 3] = key;
    members[n * 3 + 1] = length;
    members[n * 3 + 2] = i;
    n++;
    i = fsh_json_end(p, i);
    if (p[i] == ',') i++;
  }
  *at = i + 1;
  // A list of keys orders an object's members as it does, leaving out the ones it doesn't name.
  int64_t chosen = n;
  int64_t *order = fsh_rt_alloc((n > s->count ? n : s->count) * sizeof(int64_t) + sizeof(int64_t));
  if (object && s->filter) {
    chosen = 0;
    for (int64_t k = 0; k < s->count; k++) {
      const char *name = s->keys + s->starts[k];
      int64_t length = s->starts[k + 1] - s->starts[k];
      for (int64_t m = 0; m < n; m++) {
        if (members[m * 3 + 1] == length && memcmp(p + members[m * 3], name, length) == 0) {
          order[chosen++] = m;
          break;
        }
      }
    }
  } else {
    for (int64_t m = 0; m < n; m++) order[m] = m;
  }
  fsh_rt_json_raw(o, &open, 1);
  for (int64_t c = 0; c < chosen; c++) {
    int64_t m = order[c];
    if (c > 0) fsh_rt_json_raw(o, ",", 1);
    fsh_json_line(o, s, depth + 1);
    if (object) {
      fsh_rt_json_raw(o, p + members[m * 3], members[m * 3 + 1]);
      fsh_rt_json_raw(o, s->gap_length > 0 ? ": " : ":", s->gap_length > 0 ? 2 : 1);
    }
    int64_t value = members[m * 3 + 2];
    fsh_json_shaped(o, p, &value, s, depth + 1);
  }
  if (chosen > 0) fsh_json_line(o, s, depth);
  fsh_rt_json_raw(o, &close, 1);
  fsh_rt_free(order);
  fsh_rt_free(members);
}

// `JSON.stringify(x, keys, indent)`: the compact text w holds, shaped by a list of keys when
// filter is set and indented by gap, as the string the call gives.
fsh_str *fsh_rt_json_shape(fsh_json_out *w, fsh_str **keys, int64_t count, int64_t filter, const char *gap, int64_t gap_length) {
  // Each key written as JSON writes it, so it compares byte for byte with a member's; a key the
  // list names twice is kept once, as JavaScript's property list keeps it.
  fsh_json_out *names = fsh_rt_json_new();
  int64_t *starts = fsh_rt_alloc((count + 1) * sizeof(int64_t));
  int64_t kept = 0;
  for (int64_t k = 0; k < count; k++) {
    int64_t from = names->length;
    fsh_rt_json_string(names, keys[k]);
    int64_t length = names->length - from;
    int seen = 0;
    for (int64_t j = 0; j < kept && !seen; j++) seen = starts[j + 1] - starts[j] == length && memcmp(names->bytes + starts[j], names->bytes + from, length) == 0;
    if (seen) {
      names->length = from;
      continue;
    }
    starts[kept] = from;
    starts[++kept] = names->length;
  }
  if (kept == 0) starts[0] = 0;
  // JavaScript indents by at most ten characters of a string.
  int64_t used = 0, units = 0;
  while (used < gap_length) {
    unsigned char c = (unsigned char)gap[used];
    int64_t width = c < 0x80 ? 1 : c < 0xE0 ? 2 : c < 0xF0 ? 3 : 4;
    int64_t more = width == 4 ? 2 : 1;
    if (units + more > 10) break;
    units += more;
    used += width;
  }
  fsh_json_shape s = { names->bytes, starts, kept, filter, gap, used };
  fsh_json_out *o = fsh_rt_json_new();
  // The writer's text isn't terminated, which a scalar's scan needs.
  fsh_rt_json_raw(w, "", 1);
  int64_t at = 0;
  fsh_json_shaped(o, w->bytes, &at, &s, 0);
  fsh_rt_free(starts);
  fsh_rt_free(names->bytes);
  fsh_rt_free(names);
  fsh_rt_free(w->bytes);
  fsh_rt_free(w);
  return fsh_rt_json_done(o);
}

fsh_str *fsh_rt_json_shape_gap(fsh_json_out *w, fsh_str **keys, int64_t count, int64_t filter, fsh_str *gap) {
  FSH_OPEN(gap);
  return fsh_rt_json_shape(w, keys, count, filter, gap->bytes, gap->length);
}

// A number indents by that many spaces, at most ten; less than one, or NaN, doesn't indent.
fsh_str *fsh_rt_json_shape_spaces(fsh_json_out *w, fsh_str **keys, int64_t count, int64_t filter, double n) {
  int64_t spaces = n >= 10 ? 10 : n >= 1 ? (int64_t)n : 0;
  return fsh_rt_json_shape(w, keys, count, filter, "          ", spaces);
}

// JSON text being read: where it is, how deep in arrays and objects, the path to the value
// being read, as an error names it, and the error, kept from the attempt that read furthest
// when a union tries its members in turn.
typedef struct fsh_json_in {
  const unsigned char *p;
  // The block p reads, which an escape-free string read shares; NULL for a small input.
  fsh_str *src;
  char small[8];
  int32_t exact;
  int64_t n, at, depth;
  char *path;
  int64_t path_length, path_room;
  char *error;
  int64_t error_at;
  int32_t weak, settled, forgot;
  // Above 0 while a union's members are tried for one that reads, when no error is made: a union
  // none of whose members read is read again for its error.
  int32_t quiet;
  // How many unions are being read, one inside another.
  int32_t unions;
  // How many of those may read the same place again: ones with several members left to try, or
  // reading every member for its error.
  int32_t retried;
  // Set while a union inside another learns which of several members reads, when no value is kept.
  int32_t dry;
  // What is known of places read before, as fsh_json_note says.
  struct fsh_json_note *notes;
  int64_t noted, note_slots;
  // Decoded union field indices cached per descriptor address for this parse.
  struct fsh_json_index *indices;
  // How much of the text the values read so far don't hold, as fsh_json_union weighs it.
  int64_t lost;
  // Set once the stack ran short: nothing more is read, and that error is the one given.
  int32_t spent;
  // Multi-error collection for typed HTTP request validation: collect_limit > 0 collects up to
  // collect_limit structured issues instead of stopping at the first.
  int64_t collect_limit;
  struct fsh_json_issue *issues;
  int64_t issue_count, issue_cap;
  int32_t truncated;
  int32_t syntax_err;
} fsh_json_in;

