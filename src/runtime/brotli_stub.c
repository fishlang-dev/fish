
// Each stub has its real counterpart's parameters and uses none of them.
#pragma GCC diagnostic ignored "-Wunused-parameter"
#include <stdint.h>
_Noreturn void fsh_rt_panic(const char *message);
int64_t fsh_rt_brotli_open(int64_t quality) { fsh_rt_panic(FSH_STUB_REASON); return 0; }
void *fsh_rt_brotli_push(int64_t s, const uint8_t *data, int64_t length, int64_t finish, int64_t *result) { fsh_rt_panic(FSH_STUB_REASON); return 0; }
void fsh_rt_brotli_take(void *r, uint8_t *out) { fsh_rt_panic(FSH_STUB_REASON); }
void fsh_rt_brotli_close(int64_t s) {}
int64_t fsh_rt_brotli_ready(void) { return 0; }
void *fsh_rt_brotli_run(int64_t decoding, const int64_t *params, int64_t count, const uint8_t *data, int64_t length, int64_t limit, int64_t *result) { fsh_rt_panic(FSH_STUB_REASON); return 0; }
