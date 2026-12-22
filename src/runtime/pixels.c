
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// Room for a times b elements of `size` bytes, a and b positive. A product past SIZE_MAX is out of
// memory too, rather than a short block.
static void *fsh_pixels_alloc(int64_t a, int64_t b, size_t size) {
  void *p = (uint64_t)a > SIZE_MAX / size / (uint64_t)b ? NULL : malloc((size_t)a * (size_t)b * size);
  if (!p) {
    fputs("out of memory\n", stderr);
    exit(101);
  }
  return p;
}

// One axis of a resize: for each output position, the first input position it reads, how many,
// and their weights. A triangle filter widened by the scale when shrinking, so every input pixel
// counts toward some output pixel and a large reduction doesn't alias.
typedef struct { int64_t *first; int64_t *count; float *weights; int64_t span; } fsh_pixels_axis;

static fsh_pixels_axis fsh_pixels_weights(int64_t from, int64_t to) {
  double scale = (double)from / (double)to;
  double support = scale > 1.0 ? scale : 1.0;
  int64_t span = (int64_t)ceil(support) * 2 + 1;
  fsh_pixels_axis a = { fsh_pixels_alloc(to, 1, sizeof(int64_t)), fsh_pixels_alloc(to, 1, sizeof(int64_t)), fsh_pixels_alloc(to, span, sizeof(float)), span };
  for (int64_t i = 0; i < to; i++) {
    double center = ((double)i + 0.5) * scale;
    int64_t lo = (int64_t)floor(center - support);
    int64_t hi = (int64_t)ceil(center + support);
    if (lo < 0) lo = 0;
    if (hi > from) hi = from;
    if (hi - lo > span) hi = lo + span;
    double total = 0.0;
    int64_t n = 0;
    for (int64_t j = lo; j < hi; j++, n++) {
      double w = 1.0 - fabs(((double)j + 0.5 - center) / support);
      if (w < 0.0) w = 0.0;
      a.weights[i * span + n] = (float)w;
      total += w;
    }
    // Upscaling past an edge can leave one input with no weight; it is then the nearest's alone.
    if (total <= 0.0) {
      lo = (int64_t)center < from ? (int64_t)center : from - 1;
      n = 1;
      a.weights[i * span] = 1.0f;
      total = 1.0;
    }
    for (int64_t k = 0; k < n; k++) a.weights[i * span + k] /= (float)total;
    a.first[i] = lo;
    a.count[i] = n;
  }
  return a;
}

static void fsh_pixels_free(fsh_pixels_axis a) {
  free(a.first);
  free(a.count);
  free(a.weights);
}

// Resizes RGBA `src`, width by height, into `out`, toWidth by toHeight. Colour is weighted by
// alpha, so a transparent pixel's colour never bleeds into its neighbours.
void fsh_rt_image_resize(const uint8_t *src, int64_t width, int64_t height, uint8_t *out, int64_t toWidth, int64_t toHeight) {
  fsh_pixels_axis xs = fsh_pixels_weights(width, toWidth);
  fsh_pixels_axis ys = fsh_pixels_weights(height, toHeight);
  float *rows = fsh_pixels_alloc(toWidth, height, sizeof(float) * 4);
  for (int64_t y = 0; y < height; y++) {
    const uint8_t *line = src + y * width * 4;
    for (int64_t x = 0; x < toWidth; x++) {
      float acc[4] = { 0, 0, 0, 0 };
      for (int64_t k = 0; k < xs.count[x]; k++) {
        const uint8_t *p = line + (xs.first[x] + k) * 4;
        float w = xs.weights[x * xs.span + k];
        float a = (float)p[3] * w;
        acc[0] += (float)p[0] * a;
        acc[1] += (float)p[1] * a;
        acc[2] += (float)p[2] * a;
        acc[3] += a;
      }
      memcpy(rows + (y * toWidth + x) * 4, acc, sizeof acc);
    }
  }
  for (int64_t y = 0; y < toHeight; y++) {
    for (int64_t x = 0; x < toWidth; x++) {
      float acc[4] = { 0, 0, 0, 0 };
      for (int64_t k = 0; k < ys.count[y]; k++) {
        const float *p = rows + ((ys.first[y] + k) * toWidth + x) * 4;
        float w = ys.weights[y * ys.span + k];
        for (int c = 0; c < 4; c++) acc[c] += p[c] * w;
      }
      uint8_t *o = out + (y * toWidth + x) * 4;
      for (int c = 0; c < 3; c++) {
        float v = acc[3] > 0.0f ? acc[c] / acc[3] : 0.0f;
        o[c] = (uint8_t)(v < 0.0f ? 0.0f : v > 255.0f ? 255.0f : v + 0.5f);
      }
      o[3] = (uint8_t)(acc[3] < 0.0f ? 0.0f : acc[3] > 255.0f ? 255.0f : acc[3] + 0.5f);
    }
  }
  free(rows);
  fsh_pixels_free(xs);
  fsh_pixels_free(ys);
}

// Copies the RGBA rectangle at x, y, w by h, of `src`, width pixels wide, into `out`.
void fsh_rt_image_crop(const uint8_t *src, int64_t width, int64_t x, int64_t y, int64_t w, int64_t h, uint8_t *out) {
  for (int64_t row = 0; row < h; row++) memcpy(out + row * w * 4, src + ((y + row) * width + x) * 4, (size_t)(w * 4));
}
