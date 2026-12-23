
#include <png.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <turbojpeg.h>
#include <webp/decode.h>
#include <webp/encode.h>

typedef struct { uint8_t *data; int64_t length; } fsh_image_run;

static void *fsh_image_alloc(size_t n) {
  void *p = malloc(n ? n : 1);
  if (!p) {
    fputs("out of memory\n", stderr);
    exit(101);
  }
  return p;
}

static fsh_image_run *fsh_image_owned(uint8_t *data, int64_t length) {
  fsh_image_run *r = fsh_image_alloc(sizeof *r);
  r->data = data;
  r->length = length;
  return r;
}

// A failed run: its bytes are the message, and result[0] is 1.
static fsh_image_run *fsh_image_failed(const char *message, int64_t *result) {
  size_t n = strlen(message);
  uint8_t *copy = fsh_image_alloc(n);
  memcpy(copy, message, n);
  result[0] = 1;
  result[3] = (int64_t)n;
  return fsh_image_owned(copy, (int64_t)n);
}

static fsh_image_run *fsh_image_limit(int64_t width, int64_t height, int64_t most, int64_t *result) {
  char message[160];
  snprintf(message, sizeof message, "the image is %lldx%lld, %lld pixels, past the limit of %lld", (long long)width, (long long)height, (long long)(width * height), (long long)most);
  return fsh_image_failed(message, result);
}

// Decodes a JPEG, PNG or WebP image, told apart by its first bytes, to RGBA rows. result is
// [failed, width, height, length]; a failed run's bytes are why. An image of more than `most`
// pixels is refused before its pixels are allocated.
fsh_image_run *fsh_rt_image_decode(const uint8_t *data, int64_t length, int64_t most, int64_t *result) {
  memset(result, 0, sizeof(int64_t) * 4);
  // A caller's limit past what memory can address would let the byte counts below wrap.
  if (most > (int64_t)(PTRDIFF_MAX / 4)) most = (int64_t)(PTRDIFF_MAX / 4);
  if (length >= 3 && data[0] == 0xff && data[1] == 0xd8 && data[2] == 0xff) {
    // TurboJPEG's version 2 calls, which 3 keeps, so distributions still on 2 build it too.
    tjhandle tj = tjInitDecompress();
    if (!tj) return fsh_image_failed("the JPEG decoder couldn't start", result);
    int w = 0, h = 0, subsamp = 0, colorspace = 0;
    if (tjDecompressHeader3(tj, data, (unsigned long)length, &w, &h, &subsamp, &colorspace) != 0) {
      fsh_image_run *r = fsh_image_failed(tjGetErrorStr2(tj), result);
      tjDestroy(tj);
      return r;
    }
    if ((int64_t)w * h > most) {
      tjDestroy(tj);
      return fsh_image_limit(w, h, most, result);
    }
    uint8_t *px = fsh_image_alloc((size_t)w * (size_t)h * 4);
    // A warning, such as data that ends early, still leaves every row written.
    if (tjDecompress2(tj, data, (unsigned long)length, px, w, 0, h, TJPF_RGBA, 0) != 0 && tjGetErrorCode(tj) == TJERR_FATAL) {
      fsh_image_run *r = fsh_image_failed(tjGetErrorStr2(tj), result);
      free(px);
      tjDestroy(tj);
      return r;
    }
    tjDestroy(tj);
    result[1] = w;
    result[2] = h;
    result[3] = (int64_t)w * h * 4;
    return fsh_image_owned(px, (int64_t)w * h * 4);
  }
  if (length >= 8 && memcmp(data, "\x89PNG\r\n\x1a\n", 8) == 0) {
    png_image image;
    memset(&image, 0, sizeof image);
    image.version = PNG_IMAGE_VERSION;
    if (!png_image_begin_read_from_memory(&image, data, (size_t)length)) return fsh_image_failed(image.message, result);
    int64_t w = image.width, h = image.height;
    if (w * h > most) {
      png_image_free(&image);
      return fsh_image_limit(w, h, most, result);
    }
    image.format = PNG_FORMAT_RGBA;
    uint8_t *px = fsh_image_alloc((size_t)(w * h * 4));
    if (!png_image_finish_read(&image, NULL, px, 0, NULL)) {
      fsh_image_run *r = fsh_image_failed(image.message, result);
      free(px);
      return r;
    }
    result[1] = w;
    result[2] = h;
    result[3] = w * h * 4;
    return fsh_image_owned(px, w * h * 4);
  }
  if (length >= 12 && memcmp(data, "RIFF", 4) == 0 && memcmp(data + 8, "WEBP", 4) == 0) {
    int w = 0, h = 0;
    if (!WebPGetInfo(data, (size_t)length, &w, &h)) return fsh_image_failed("the WebP image is malformed", result);
    if ((int64_t)w * h > most) return fsh_image_limit(w, h, most, result);
    uint8_t *px = fsh_image_alloc((size_t)w * (size_t)h * 4);
    if (!WebPDecodeRGBAInto(data, (size_t)length, px, (size_t)w * (size_t)h * 4, w * 4)) {
      free(px);
      return fsh_image_failed("the WebP image is malformed", result);
    }
    result[1] = w;
    result[2] = h;
    result[3] = (int64_t)w * h * 4;
    return fsh_image_owned(px, (int64_t)w * h * 4);
  }
  return fsh_image_failed("the data isn't a JPEG, PNG or WebP image", result);
}

// Encodes RGBA rows as format 0 JPEG, 1 PNG or 2 WebP. quality is 1 to 100, for JPEG and lossy
// WebP; lossless picks WebP's lossless coding. result is as decode's. JPEG has no alpha, so it is
// dropped.
fsh_image_run *fsh_rt_image_encode(int64_t format, const uint8_t *pixels, int64_t width, int64_t height, int64_t quality, int64_t lossless, int64_t *result) {
  memset(result, 0, sizeof(int64_t) * 4);
  // The codecs take each side as an int, and a row's bytes too.
  if (width > INT32_MAX / 4 || height > INT32_MAX) return fsh_image_failed("the image's sides are too large to encode", result);
  if (format == 0) {
    tjhandle tj = tjInitCompress();
    if (!tj) return fsh_image_failed("the JPEG encoder couldn't start", result);
    unsigned char *out = NULL;
    unsigned long n = 0;
    if (tjCompress2(tj, pixels, (int)width, 0, (int)height, TJPF_RGBA, &out, &n, TJSAMP_420, (int)quality, 0) != 0) {
      fsh_image_run *r = fsh_image_failed(tjGetErrorStr2(tj), result);
      tjFree(out);
      tjDestroy(tj);
      return r;
    }
    tjDestroy(tj);
    uint8_t *copy = fsh_image_alloc(n);
    memcpy(copy, out, n);
    tjFree(out);
    result[3] = (int64_t)n;
    return fsh_image_owned(copy, (int64_t)n);
  }
  if (format == 1) {
    png_image image;
    memset(&image, 0, sizeof image);
    image.version = PNG_IMAGE_VERSION;
    image.width = (png_uint_32)width;
    image.height = (png_uint_32)height;
    image.format = PNG_FORMAT_RGBA;
    png_alloc_size_t n = 0;
    if (!png_image_write_to_memory(&image, NULL, &n, 0, pixels, 0, NULL)) return fsh_image_failed(image.message, result);
    uint8_t *out = fsh_image_alloc(n);
    if (!png_image_write_to_memory(&image, out, &n, 0, pixels, 0, NULL)) {
      free(out);
      return fsh_image_failed(image.message, result);
    }
    result[3] = (int64_t)n;
    return fsh_image_owned(out, (int64_t)n);
  }
  static const char *refused = "WebP can't encode the image; each side must be at most 16383 pixels";
  if (width > WEBP_MAX_DIMENSION || height > WEBP_MAX_DIMENSION) return fsh_image_failed(refused, result);
  uint8_t *out = NULL;
  size_t n = lossless ? WebPEncodeLosslessRGBA(pixels, (int)width, (int)height, (int)width * 4, &out) : WebPEncodeRGBA(pixels, (int)width, (int)height, (int)width * 4, (float)quality, &out);
  if (n == 0) {
    WebPFree(out);
    return fsh_image_failed(refused, result);
  }
  uint8_t *copy = fsh_image_alloc(n);
  memcpy(copy, out, n);
  WebPFree(out);
  result[3] = (int64_t)n;
  return fsh_image_owned(copy, (int64_t)n);
}

void fsh_rt_image_take(fsh_image_run *r, uint8_t *out) {
  if (r->length > 0) memcpy(out, r->data, (size_t)r->length);
  free(r->data);
  free(r);
}
