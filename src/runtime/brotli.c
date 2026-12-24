
#include <brotli/decode.h>
#include <brotli/encode.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct { uint8_t *data; int64_t length; } fsh_brotli_run;

static void *fsh_brotli_grow(void *p, size_t n) {
  void *q = realloc(p, n ? n : 1);
  if (!q) {
    fputs("out of memory\n", stderr);
    exit(101);
  }
  return q;
}

// Whether libbrotli is linked; the stub built where it is missing gives 0.
int64_t fsh_rt_brotli_ready(void) { return 1; }

int64_t fsh_rt_brotli_open(int64_t quality) {
  BrotliEncoderState *s = BrotliEncoderCreateInstance(NULL, NULL, NULL);
  if (!s) {
    fputs("out of memory\n", stderr);
    exit(101);
  }
  BrotliEncoderSetParameter(s, BROTLI_PARAM_QUALITY, (uint32_t)quality);
  return (int64_t)(intptr_t)s;
}

// Compresses one chunk, flushed so what it gives can be sent at once, or with finish the last,
// ending the stream. result is [failed, 0, length]; take the bytes with fsh_rt_brotli_take.
fsh_brotli_run *fsh_rt_brotli_push(int64_t stream, const uint8_t *data, int64_t length, int64_t finish, int64_t *result) {
  BrotliEncoderState *s = (BrotliEncoderState *)(intptr_t)stream;
  fsh_brotli_run *r = fsh_brotli_grow(NULL, sizeof *r);
  size_t cap = (size_t)length + 1024;
  r->data = fsh_brotli_grow(NULL, cap);
  r->length = 0;
  size_t in = (size_t)length;
  const uint8_t *next = data;
  BrotliEncoderOperation op = finish ? BROTLI_OPERATION_FINISH : BROTLI_OPERATION_FLUSH;
  result[0] = 0;
  for (;;) {
    if ((size_t)r->length == cap) {
      cap *= 2;
      r->data = fsh_brotli_grow(r->data, cap);
    }
    size_t room = cap - (size_t)r->length;
    uint8_t *at = r->data + r->length;
    if (!BrotliEncoderCompressStream(s, op, &in, &next, &room, &at, NULL)) {
      result[0] = 1;
      break;
    }
    r->length = at - r->data;
    if (in == 0 && !BrotliEncoderHasMoreOutput(s) && (!finish || BrotliEncoderIsFinished(s))) break;
  }
  result[1] = 0;
  result[2] = r->length;
  return r;
}

void fsh_rt_brotli_take(fsh_brotli_run *r, uint8_t *out) {
  if (r->length > 0) memcpy(out, r->data, (size_t)r->length);
  free(r->data);
  free(r);
}

void fsh_rt_brotli_close(int64_t stream) {
  BrotliEncoderState *s = (BrotliEncoderState *)(intptr_t)stream;
  BrotliEncoderDestroyInstance(s);
}

// Compresses, or with decoding decompresses, data whole. params holds a value for each parameter
// id, -1 for one not given. result is [failed, errno, length]: failed is 1 for a decoder error,
// whose name the run holds, 2 for output past limit, 3 for input that ends early, and 4 for a
// parameter the coder refused.
fsh_brotli_run *fsh_rt_brotli_run(int64_t decoding, const int64_t *params, int64_t count, const uint8_t *data, int64_t length, int64_t limit, int64_t *result) {
  fsh_brotli_run *r = fsh_brotli_grow(NULL, sizeof *r);
  r->data = NULL;
  r->length = 0;
  result[0] = 0;
  result[1] = 0;
  result[2] = 0;
  BrotliEncoderState *enc = decoding ? NULL : BrotliEncoderCreateInstance(NULL, NULL, NULL);
  BrotliDecoderState *dec = decoding ? BrotliDecoderCreateInstance(NULL, NULL, NULL) : NULL;
  if (!enc && !dec) {
    fputs("out of memory\n", stderr);
    exit(101);
  }
  for (int64_t i = 0; i < count; i++) {
    if (params[i] < 0) continue;
    int set = decoding ? BrotliDecoderSetParameter(dec, (BrotliDecoderParameter)i, (uint32_t)params[i]) : BrotliEncoderSetParameter(enc, (BrotliEncoderParameter)i, (uint32_t)params[i]);
    if (!set) {
      result[0] = 4;
      goto done;
    }
  }
  // The buffer never grows past one byte more than the limit, the byte that shows it was passed.
  size_t most = limit >= 0 && (uint64_t)limit < SIZE_MAX ? (size_t)limit + 1 : SIZE_MAX;
  size_t cap = decoding ? (size_t)length * 4 + 64 : BrotliEncoderMaxCompressedSize((size_t)length) + 64;
  if (cap > most) cap = most;
  r->data = fsh_brotli_grow(NULL, cap);
  size_t in = (size_t)length;
  const uint8_t *next = data;
  for (;;) {
    if ((size_t)r->length == cap) {
      cap = cap > most / 2 ? most : cap * 2;
      r->data = fsh_brotli_grow(r->data, cap);
    }
    size_t room = cap - (size_t)r->length;
    uint8_t *at = r->data + r->length;
    int finished;
    if (decoding) {
      BrotliDecoderResult got = BrotliDecoderDecompressStream(dec, &in, &next, &room, &at, NULL);
      r->length = at - r->data;
      if (got == BROTLI_DECODER_RESULT_ERROR) {
        BrotliDecoderErrorCode code = BrotliDecoderGetErrorCode(dec);
        const char *name = BrotliDecoderErrorString(code);
        size_t n = strlen(name);
        r->data = fsh_brotli_grow(r->data, n);
        memcpy(r->data, name, n);
        r->length = (int64_t)n;
        result[0] = 1;
        result[1] = (int64_t)code;
        goto done;
      }
      if (got == BROTLI_DECODER_RESULT_NEEDS_MORE_INPUT) {
        r->length = 0;
        result[0] = 3;
        goto done;
      }
      finished = got == BROTLI_DECODER_RESULT_SUCCESS;
    } else {
      if (!BrotliEncoderCompressStream(enc, BROTLI_OPERATION_FINISH, &in, &next, &room, &at, NULL)) {
        r->length = 0;
        result[0] = 4;
        goto done;
      }
      r->length = at - r->data;
      finished = BrotliEncoderIsFinished(enc);
    }
    if (limit >= 0 && r->length > limit) {
      r->length = 0;
      result[0] = 2;
      goto done;
    }
    if (finished) break;
  }
done:
  if (enc) BrotliEncoderDestroyInstance(enc);
  if (dec) BrotliDecoderDestroyInstance(dec);
  result[2] = r->length;
  return r;
}
