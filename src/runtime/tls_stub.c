
// Each stub has its real counterpart's parameters and uses none of them.
#pragma GCC diagnostic ignored "-Wunused-parameter"
fsh_str *fsh_rt_tls_client(fsh_socket *s, fsh_str *name, fsh_str *ca, fsh_str *alpn) {
  return fsh_rt_str_from_cstring(FSH_STUB_REASON);
}

fsh_str *fsh_rt_tls_protocol(fsh_socket *s) {
  return fsh_rt_str_from_cstring("");
}

fsh_str *fsh_rt_tls_listen(fsh_socket *listener, fsh_str *cert, fsh_str *key) {
  return fsh_rt_str_from_cstring(FSH_STUB_REASON);
}

fsh_str *fsh_rt_tls_reload(fsh_socket *listener, fsh_str *cert, fsh_str *key) {
  return fsh_rt_str_from_cstring(FSH_STUB_REASON);
}

fsh_str *fsh_rt_tls_session(fsh_socket *s) {
  return fsh_rt_str_from_cstring(FSH_STUB_REASON);
}

int64_t fsh_rt_crypto_digest(int64_t which, const uint8_t *key, int64_t key_length, const uint8_t *data, int64_t length, int64_t rounds, uint8_t *out) {
  return 0;
}

int64_t fsh_rt_crypto_sign(int64_t which, const uint8_t *key, int64_t key_length, const uint8_t *data, int64_t length, uint8_t *out) {
  return -2;
}

int64_t fsh_rt_crypto_verify(int64_t which, const uint8_t *key, int64_t key_length, const uint8_t *data, int64_t length, const uint8_t *sig, int64_t sig_length) {
  return -2;
}

int64_t fsh_rt_crypto_kdf(int64_t kind, const uint8_t *password, int64_t password_length, const uint8_t *salt, int64_t salt_length, int64_t a, int64_t b, int64_t c, uint8_t *out, int64_t out_length) {
  return -2;
}

int64_t fsh_rt_crypto_aead(int64_t which, int64_t seal, const uint8_t *key, const uint8_t *nonce, const uint8_t *aad, int64_t aad_length, const uint8_t *data, int64_t length, uint8_t *out) {
  return -2;
}

int64_t fsh_rt_crypto_derive(int64_t kind, int64_t digest, const uint8_t *key, int64_t key_length, const uint8_t *salt, int64_t salt_length, const uint8_t *info, int64_t info_length, int64_t rounds, uint8_t *out, int64_t out_length) {
  return -2;
}

int64_t fsh_rt_crypto_key(int64_t op, int64_t kind, int64_t private, const uint8_t *in, int64_t length, uint8_t *out, int64_t cap) {
  return -2;
}

int64_t fsh_rt_crypto_key_sign(const uint8_t *pem, int64_t pem_length, const uint8_t *data, int64_t length, uint8_t *out) {
  return -2;
}

int64_t fsh_rt_crypto_key_verify(const uint8_t *pem, int64_t pem_length, const uint8_t *data, int64_t length, const uint8_t *sig, int64_t sig_length) {
  return -2;
}

const char *fsh_rt_crypto_missing(void) {
  return FSH_STUB_REASON;
}

void fsh_rt_tls_buf_take(void *handle, uint8_t *out) {
  (void)handle;
  (void)out;
}

void *fsh_rt_tls_x509_parse(const uint8_t *data, int64_t len, int64_t *out_len) {
  *out_len = -1;
  return NULL;
}

int64_t fsh_rt_tls_x509_check(int64_t op, const uint8_t *der, int64_t der_len, const uint8_t *arg, int64_t arg_len) {
  return -2;
}

void *fsh_rt_tls_ciphers(int64_t *out_len) {
  *out_len = 0;
  return NULL;
}

void *fsh_rt_tls_root_certs(int64_t *out_len) {
  *out_len = 0;
  return NULL;
}

void *fsh_rt_tls_validate_context(
    const uint8_t *cert, int64_t cert_len,
    const uint8_t *key, int64_t key_len,
    const uint8_t *ca, int64_t ca_len,
    const uint8_t *passphrase, int64_t pass_len,
    const uint8_t *ciphers, int64_t ciphers_len,
    int64_t min_ver, int64_t max_ver,
    int64_t *out_len) {
  *out_len = -1;
  return NULL;
}
