
// Each stub has its real counterpart's parameters and uses none of them.
#pragma GCC diagnostic ignored "-Wunused-parameter"
#include <stdint.h>
_Noreturn void fsh_rt_panic(const char *message);
void *fsh_rt_image_decode(const uint8_t *data, int64_t length, int64_t most, int64_t *result) { fsh_rt_panic(FSH_STUB_REASON); return 0; }
void *fsh_rt_image_encode(int64_t format, const uint8_t *pixels, int64_t width, int64_t height, int64_t quality, int64_t lossless, int64_t *result) { fsh_rt_panic(FSH_STUB_REASON); return 0; }
void fsh_rt_image_take(void *r, uint8_t *out) { fsh_rt_panic(FSH_STUB_REASON); }
