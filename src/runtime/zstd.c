
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <zstd.h>
#include <zstd_errors.h>

typedef struct { uint8_t *data; int64_t length; } fsh_zstd_run;

static void *fsh_zstd_grow(void *p, size_t n) {
  void *q = realloc(p, n ? n : 1);
  if (!q) {
    fputs("out of memory\n", stderr);
    exit(101);
  }
  return q;
}

static void fsh_zstd_fail(fsh_zstd_run *r, size_t rc, int64_t kind, int64_t *result) {
  const char *name = ZSTD_getErrorName(rc);
  size_t n = strlen(name);
  r->data = fsh_zstd_grow(r->data, n);
  memcpy(r->data, name, n);
  r->length = (int64_t)n;
  result[0] = kind;
  result[1] = -(int64_t)ZSTD_getErrorCode(rc);
}

// Whether libzstd is linked; the stub built where it is missing gives 0.
int64_t fsh_rt_zstd_ready(void) { return 1; }

int64_t fsh_rt_zstd_open(int64_t level) {
  ZSTD_CCtx *s = ZSTD_createCCtx();
  if (!s) {
    fputs("out of memory\n", stderr);
    exit(101);
  }
  int lvl = level < INT_MIN ? INT_MIN : level > INT_MAX ? INT_MAX : (int)level;
  ZSTD_CCtx_setParameter(s, ZSTD_c_compressionLevel, lvl);
  return (int64_t)(intptr_t)s;
}

// Compresses one chunk, flushed so what it gives can be sent at once, or with finish the last,
// ending the frame. result is [failed, errno, length]; take the bytes with fsh_rt_zstd_take.
fsh_zstd_run *fsh_rt_zstd_push(int64_t stream, const uint8_t *data, int64_t length, int64_t finish, int64_t *result) {
  ZSTD_CCtx *s = (ZSTD_CCtx *)(intptr_t)stream;
  fsh_zstd_run *r = fsh_zstd_grow(NULL, sizeof *r);
  size_t cap = ZSTD_compressBound((size_t)length) + 1024;
  r->data = fsh_zstd_grow(NULL, cap);
  r->length = 0;
  ZSTD_inBuffer in = { data, (size_t)length, 0 };
  ZSTD_EndDirective op = finish ? ZSTD_e_end : ZSTD_e_flush;
  result[0] = 0;
  result[1] = 0;
  for (;;) {
    if ((size_t)r->length == cap) {
      cap *= 2;
      r->data = fsh_zstd_grow(r->data, cap);
    }
    ZSTD_outBuffer out = { r->data, cap, (size_t)r->length };
    size_t rc = ZSTD_compressStream2(s, &out, &in, op);
    r->length = (int64_t)out.pos;
    if (ZSTD_isError(rc)) {
      fsh_zstd_fail(r, rc, 1, result);
      break;
    }
    if (in.pos == in.size && rc == 0) break;
  }
  result[2] = r->length;
  return r;
}

void fsh_rt_zstd_take(fsh_zstd_run *r, uint8_t *out) {
  if (r->length > 0) memcpy(out, r->data, (size_t)r->length);
  free(r->data);
  free(r);
}

void fsh_rt_zstd_close(int64_t stream) {
  ZSTD_CCtx *s = (ZSTD_CCtx *)(intptr_t)stream;
  ZSTD_freeCCtx(s);
}

// Compresses, or with decoding decompresses, data whole. params holds count (id, value) pairs.
// result is [failed, errno, length]: failed is 1 for a coder error whose message the run holds,
// 2 for output past limit, 3 for input that ends early, and 4 for a parameter the coder refused.
fsh_zstd_run *fsh_rt_zstd_run(int64_t decoding, const int64_t *params, int64_t count, const uint8_t *data, int64_t length, int64_t limit, int64_t *result) {
  fsh_zstd_run *r = fsh_zstd_grow(NULL, sizeof *r);
  r->data = NULL;
  r->length = 0;
  result[0] = 0;
  result[1] = 0;
  result[2] = 0;
  ZSTD_CCtx *cctx = decoding ? NULL : ZSTD_createCCtx();
  ZSTD_DCtx *dctx = decoding ? ZSTD_createDCtx() : NULL;
  if (!cctx && !dctx) {
    fputs("out of memory\n", stderr);
    exit(101);
  }
  for (int64_t i = 0; i < count; i++) {
    int64_t key = params[i * 2];
    int64_t val = params[i * 2 + 1];
    if (key < INT_MIN || key > INT_MAX || val < INT_MIN || val > INT_MAX) {
      const char *msg = "Parameter out of range";
      size_t n = strlen(msg);
      r->data = fsh_zstd_grow(r->data, n);
      memcpy(r->data, msg, n);
      r->length = (int64_t)n;
      result[0] = 4;
      result[1] = 0;
      goto done;
    }
    size_t rc = decoding
      ? ZSTD_DCtx_setParameter(dctx, (ZSTD_dParameter)(int)key, (int)val)
      : ZSTD_CCtx_setParameter(cctx, (ZSTD_cParameter)(int)key, (int)val);
    if (ZSTD_isError(rc)) {
      fsh_zstd_fail(r, rc, 4, result);
      goto done;
    }
  }
  if (decoding && length == 0) {
    result[0] = 3;
    goto done;
  }
  // The buffer never grows past one byte more than the limit, the byte that shows it was passed.
  size_t most = limit >= 0 && (uint64_t)limit < SIZE_MAX ? (size_t)limit + 1 : SIZE_MAX;
  size_t cap = decoding ? ((size_t)length > (SIZE_MAX - 64) / 4 ? SIZE_MAX : (size_t)length * 4 + 64) : ZSTD_compressBound((size_t)length) + 64;
  if (cap > most) cap = most;
  r->data = fsh_zstd_grow(NULL, cap);
  ZSTD_inBuffer in = { data, (size_t)length, 0 };
  for (;;) {
    if ((size_t)r->length == cap) {
      cap = cap > most / 2 ? most : cap * 2;
      r->data = fsh_zstd_grow(r->data, cap);
    }
    ZSTD_outBuffer out = { r->data, cap, (size_t)r->length };
    size_t rc = decoding
      ? ZSTD_decompressStream(dctx, &out, &in)
      : ZSTD_compressStream2(cctx, &out, &in, ZSTD_e_end);
    r->length = (int64_t)out.pos;
    if (ZSTD_isError(rc)) {
      fsh_zstd_fail(r, rc, 1, result);
      goto done;
    }
    if (limit >= 0 && r->length > limit) {
      r->length = 0;
      result[0] = 2;
      goto done;
    }
    if (decoding) {
      if (in.pos == in.size) {
        if (rc == 0) break;
        if (out.pos < out.size) {
          r->length = 0;
          result[0] = 3;
          goto done;
        }
      }
    } else {
      if (in.pos == in.size && rc == 0) break;
    }
  }
done:
  if (cctx) ZSTD_freeCCtx(cctx);
  if (dctx) ZSTD_freeDCtx(dctx);
  result[2] = r->length;
  return r;
}
