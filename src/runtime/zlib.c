
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <zlib.h>

// The most input given zlib at once, as its counts are 32-bit; a test lowers it to feed several.
#ifndef FSH_ZLIB_CHUNK
#define FSH_ZLIB_CHUNK UINT_MAX
#endif

// The output, or on failure zlib's message, and its length.
typedef struct { uint8_t *data; int64_t length; } fsh_zlib_run;

static void *fsh_zlib_grow(void *p, size_t n) {
  void *q = realloc(p, n ? n : 1);
  if (!q) {
    fputs("out of memory\n", stderr);
    exit(101);
  }
  return q;
}

// A failure: zlib's message when it gave one, else the message passed in.
static fsh_zlib_run *fsh_zlib_fail(z_stream *s, fsh_zlib_run *r, int err, const char *own, int64_t *result) {
  const char *message = s->msg ? s->msg : own;
  size_t n = strlen(message);
  r->data = fsh_zlib_grow(r->data, n);
  memcpy(r->data, message, n);
  r->length = (int64_t)n;
  result[0] = 1;
  result[1] = err;
  result[2] = r->length;
  return r;
}

// Deflates or inflates data whole. windowBits picks the format: 15 zlib, 31 gzip, -15 raw, and
// 47 either zlib or gzip when inflating, as unzip does, each with a smaller window as asked.
// result is [failed, errno, length]. limit, unless it is -1, is the most output a run may give:
// past it the run stops with result[0] 2. A dictionary of length 0 is none. inflating 2 also takes
// input that ends without the stream's end, as a permessage-deflate message flushed and not
// finished does, as whole.
fsh_zlib_run *fsh_rt_zlib_run(int64_t inflating, int64_t bits, int64_t level, int64_t memory, int64_t strategy, const uint8_t *dictionary, int64_t words, const uint8_t *data, int64_t length, int64_t limit, int64_t *result) {
  fsh_zlib_run *r = fsh_zlib_grow(NULL, sizeof *r);
  r->data = NULL;
  r->length = 0;
  z_stream s;
  memset(&s, 0, sizeof s);
  int err = inflating ? inflateInit2(&s, (int)bits) : deflateInit2(&s, (int)level, Z_DEFLATED, (int)bits, (int)memory, (int)strategy);
  if (err != Z_OK) return fsh_zlib_fail(&s, r, err, "Init error", result);
  // As node does: deflate and raw inflate take the dictionary up front, a zlib stream asks for it
  // with Z_NEED_DICT, and gzip has no place for one.
  if (words > 0 && bits < 16 && (!inflating || bits < 0)) {
    err = inflating ? inflateSetDictionary(&s, dictionary, (uInt)words) : deflateSetDictionary(&s, dictionary, (uInt)words);
    if (err != Z_OK) {
      fsh_zlib_fail(&s, r, err, "Failed to set dictionary", result);
      if (inflating) inflateEnd(&s); else deflateEnd(&s);
      return r;
    }
  }
  // Concatenated gzip members are read as one; unzip does so once
  // its input starts as gzip.
  int members = bits == 31 || (bits == 47 && length >= 2 && data[0] == 0x1f && data[1] == 0x8b);
  // The buffer never grows past one byte more than the limit, the byte that shows it was passed.
  // A limit past what size_t holds, as std's default 2^53 - 1 is on wasm32, is no limit.
  size_t most = limit >= 0 && (uint64_t)limit < SIZE_MAX ? (size_t)limit + 1 : SIZE_MAX;
  size_t cap = inflating ? ((size_t)length > (SIZE_MAX - 64) / 4 ? SIZE_MAX : (size_t)length * 4 + 64) : deflateBound(&s, (uLong)length);
  if (cap > most) cap = most;
  r->data = fsh_zlib_grow(NULL, cap);
  const uint8_t *next = data;
  int64_t left = length;
  for (;;) {
    if (s.avail_in == 0 && left > 0) {
      s.next_in = (Bytef *)next;
      s.avail_in = left > FSH_ZLIB_CHUNK ? FSH_ZLIB_CHUNK : (uInt)left;
      next += s.avail_in;
      left -= s.avail_in;
    }
    if ((size_t)r->length == cap) {
      cap = cap > most / 2 ? most : cap * 2;
      r->data = fsh_zlib_grow(r->data, cap);
    }
    size_t room = cap - (size_t)r->length;
    s.next_out = r->data + r->length;
    s.avail_out = room > UINT_MAX ? UINT_MAX : (uInt)room;
    uInt before = s.avail_out;
    // Z_FINISH only once the last of the input is in: deflate would end the stream at the first chunk.
    int flush = left > 0 ? Z_NO_FLUSH : Z_FINISH;
    err = inflating ? inflate(&s, flush) : deflate(&s, flush);
    r->length += before - s.avail_out;
    if (limit >= 0 && r->length > limit) {
      if (inflating) inflateEnd(&s); else deflateEnd(&s);
      r->length = 0;
      result[0] = 2;
      result[1] = 0;
      result[2] = 0;
      return r;
    }
    if (err == Z_STREAM_END) {
      // Trailing zero bytes are padding; anything else starts another member.
      if (!inflating || !members || (s.avail_in == 0 && left == 0) || (s.avail_in > 0 ? *s.next_in : *next) == 0) break;
      inflateReset(&s);
      continue;
    }
    // inflateSetDictionary fails with Z_DATA_ERROR, as bad input does; node reports it as
    // Z_NEED_DICT to tell the two apart.
    if (err == Z_NEED_DICT && words > 0) {
      if (inflateSetDictionary(&s, dictionary, (uInt)words) == Z_OK) continue;
      fsh_zlib_fail(&s, r, Z_NEED_DICT, "Bad dictionary", result);
      inflateEnd(&s);
      return r;
    }
    if (err == Z_OK || err == Z_BUF_ERROR) {
      if (s.avail_out == 0 || (s.avail_in == 0 && left > 0)) continue;
    }
    if (inflating == 2 && (err == Z_OK || err == Z_BUF_ERROR) && s.avail_in == 0 && left == 0) break;
    fsh_zlib_fail(&s, r, err, err == Z_NEED_DICT ? "Missing dictionary" : err == Z_OK || err == Z_BUF_ERROR ? "unexpected end of file" : "Zlib error", result);
    if (inflating) inflateEnd(&s); else deflateEnd(&s);
    return r;
  }
  if (inflating) inflateEnd(&s); else deflateEnd(&s);
  result[0] = 0;
  result[1] = 0;
  result[2] = r->length;
  return r;
}

// Copies a run's bytes, its output or its message, to out, and frees the run.
void fsh_rt_zlib_take(fsh_zlib_run *r, uint8_t *out) {
  if (r->length > 0) memcpy(out, r->data, (size_t)r->length);
  free(r->data);
  free(r);
}

// A deflate stream kept open across a streamed body's chunks; bits picks the format as above.
int64_t fsh_rt_zlib_open(int64_t bits, int64_t level) {
  z_stream *s = fsh_zlib_grow(NULL, sizeof *s);
  memset(s, 0, sizeof *s);
  if (deflateInit2(s, (int)level, Z_DEFLATED, (int)bits, 8, Z_DEFAULT_STRATEGY) != Z_OK) {
    fputs("out of memory\n", stderr);
    exit(101);
  }
  return (int64_t)(intptr_t)s;
}

// Deflates one chunk, flushed with Z_SYNC_FLUSH so what it gives can be sent at once, or with
// finish the last, ending the stream. result is as fsh_rt_zlib_run's; take the bytes with
// fsh_rt_zlib_take.
fsh_zlib_run *fsh_rt_zlib_push(int64_t stream, const uint8_t *data, int64_t length, int64_t finish, int64_t *result) {
  z_stream *s = (z_stream *)(intptr_t)stream;
  fsh_zlib_run *r = fsh_zlib_grow(NULL, sizeof *r);
  size_t cap = deflateBound(s, (uLong)length) + 64;
  r->data = fsh_zlib_grow(NULL, cap);
  r->length = 0;
  const uint8_t *next = data;
  int64_t left = length;
  for (;;) {
    if (s->avail_in == 0 && left > 0) {
      s->next_in = (Bytef *)next;
      s->avail_in = left > FSH_ZLIB_CHUNK ? FSH_ZLIB_CHUNK : (uInt)left;
      next += s->avail_in;
      left -= s->avail_in;
    }
    if ((size_t)r->length == cap) {
      cap *= 2;
      r->data = fsh_zlib_grow(r->data, cap);
    }
    size_t room = cap - (size_t)r->length;
    s->next_out = r->data + r->length;
    s->avail_out = room > UINT_MAX ? UINT_MAX : (uInt)room;
    uInt before = s->avail_out;
    int err = deflate(s, left > 0 ? Z_NO_FLUSH : finish ? Z_FINISH : Z_SYNC_FLUSH);
    r->length += before - s->avail_out;
    if (err == Z_STREAM_END) break;
    if (err != Z_OK && err != Z_BUF_ERROR) return fsh_zlib_fail(s, r, err, "Zlib error", result);
    // A flush is complete once deflate leaves room in the output.
    if (!finish && left == 0 && s->avail_in == 0 && s->avail_out != 0) break;
  }
  result[0] = 0;
  result[1] = 0;
  result[2] = r->length;
  return r;
}

void fsh_rt_zlib_close(int64_t stream) {
  z_stream *s = (z_stream *)(intptr_t)stream;
  deflateEnd(s);
  free(s);
}
