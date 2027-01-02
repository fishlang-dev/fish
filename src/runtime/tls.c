
#include <openssl/ssl.h>
#include <openssl/err.h>
#include <openssl/pem.h>
#include <openssl/x509v3.h>
#include <openssl/evp.h>
#include <openssl/hmac.h>
#include <openssl/core_names.h>
#include <openssl/kdf.h>
#include <openssl/params.h>
#include <openssl/param_build.h>
#include <openssl/ecdsa.h>

// A stream's SSL object, or a listener's context its connections are made from. A clone of a
// stream may read on one thread while another writes, and OpenSSL's calls on one SSL object
// mustn't overlap, so each call holds the lock; none holds it while waiting.
typedef struct { SSL_CTX *ctx; SSL *ssl; pthread_mutex_t lock; } fsh_tls;

// Custom OpenSSL BIO backed by an in-memory simulated TCP stream (fsh_sim_sock), so TLS runs
// over the simulated network without touching OS sockets while honoring simulated latency,
// drops, partitions, and deterministic replay.
static int fsh_sim_bio_read_ex(BIO *b, char *buf, size_t dlen, size_t *readbytes) {
  fsh_sim_sock *st = (fsh_sim_sock *)BIO_get_data(b);
  BIO_clear_retry_flags(b);
  *readbytes = 0;
  if (!st || st->closed) return 0;
  if (st->rx_len > 0) {
    size_t n = (size_t)st->rx_len < dlen ? (size_t)st->rx_len : dlen;
    memcpy(buf, st->rx + st->rx_head, n);
    st->rx_head += (int64_t)n;
    st->rx_len -= (int64_t)n;
    if (st->rx_len == 0) st->rx_head = 0;
    *readbytes = n;
    return 1;
  }
  if (st->peer_reset) {
    errno = ECONNRESET;
    return 0;
  }
  if (st->peer_eof || !st->peer) {
    return 0;
  }
  BIO_set_retry_read(b);
  return 0;
}

static int fsh_sim_bio_write_ex(BIO *b, const char *buf, size_t dlen, size_t *written) {
  fsh_sim_sock *st = (fsh_sim_sock *)BIO_get_data(b);
  BIO_clear_retry_flags(b);
  *written = 0;
  if (!st || st->closed || st->peer_reset) {
    errno = ECONNRESET;
    return 0;
  }
  if (!st->peer || st->peer->closed || st->wr_shut) {
    errno = EPIPE;
    return 0;
  }
  if (dlen == 0) return 1;
  if (dlen > (size_t)INT64_MAX) {
    errno = EINVAL;
    return 0;
  }
  int64_t len = (int64_t)dlen;
  const char *sh = st->is_unix ? st->unix_path : st->host;
  const char *ph = st->peer->is_unix ? st->peer->unix_path : st->peer->host;
  int64_t at = fsh_sim_next_deliver_at_for(st, sh, st->port, ph, st->peer->port);
  int part = fsh_sim_is_partitioned(sh, st->port, ph, st->peer->port);
  if (part) {
    if (part == 1) {
      st->peer_reset = 1;
      fsh_sim_sock_retain(st->peer);
      fsh_sim_event_push((fsh_sim_event){ at, 0, FSH_SIM_EV_RESET, 0, st->peer, NULL, NULL, 0, "", 0 });
    }
    errno = EHOSTUNREACH;
    return 0;
  }
  if (fsh_sim_should_drop_for(sh, st->port, ph, st->peer->port)) {
    st->peer_reset = 1;
    fsh_sim_sock_retain(st->peer);
    fsh_sim_event_push((fsh_sim_event){ at, 0, FSH_SIM_EV_RESET, 0, st->peer, NULL, NULL, 0, "", 0 });
    errno = ECONNRESET;
    return 0;
  }
  uint8_t *copy = fsh_xmalloc(dlen);
  memcpy(copy, buf, dlen);
  fsh_sim_sock_retain(st->peer);
  fsh_sim_event_push((fsh_sim_event){ at, 0, FSH_SIM_EV_DATA, 0, st->peer, NULL, copy, len, "", 0 });
  *written = dlen;
  return 1;
}

static long fsh_sim_bio_ctrl(BIO *b, int cmd, long num, void *ptr) {
  fsh_sim_sock *st = (fsh_sim_sock *)BIO_get_data(b);
  (void)ptr;
  switch (cmd) {
    case BIO_CTRL_FLUSH: return 1;
    case BIO_CTRL_EOF: return (!st || st->closed || (st->rx_len == 0 && (st->peer_eof || !st->peer))) ? 1 : 0;
    case BIO_CTRL_PENDING: return (st && st->rx_len > 0) ? (long)(st->rx_len > LONG_MAX ? LONG_MAX : st->rx_len) : 0;
    case BIO_CTRL_WPENDING: return 0;
    case BIO_CTRL_GET_CLOSE: return BIO_get_shutdown(b);
    case BIO_CTRL_SET_CLOSE: BIO_set_shutdown(b, (int)num); return 1;
    default: return 0;
  }
}

static int fsh_sim_bio_destroy(BIO *b) {
  if (!b) return 0;
  fsh_sim_sock *st = (fsh_sim_sock *)BIO_get_data(b);
  if (st) {
    BIO_set_data(b, NULL);
    fsh_sim_sock_release(st);
  }
  return 1;
}

static BIO_METHOD *fsh_sim_bio_method = NULL;
static pthread_once_t fsh_sim_bio_once = PTHREAD_ONCE_INIT;

static void fsh_sim_bio_init_method(void) {
  BIO_METHOD *m = BIO_meth_new(BIO_TYPE_SOURCE_SINK | BIO_get_new_index(), "fish_sim_tcp");
  if (!m) return;
  BIO_meth_set_read_ex(m, fsh_sim_bio_read_ex);
  BIO_meth_set_write_ex(m, fsh_sim_bio_write_ex);
  BIO_meth_set_ctrl(m, fsh_sim_bio_ctrl);
  BIO_meth_set_destroy(m, fsh_sim_bio_destroy);
  fsh_sim_bio_method = m;
}

static BIO *fsh_sim_bio_new(fsh_sim_sock *st) {
  pthread_once(&fsh_sim_bio_once, fsh_sim_bio_init_method);
  if (!fsh_sim_bio_method || !st) return NULL;
  BIO *b = BIO_new(fsh_sim_bio_method);
  if (!b) return NULL;
  fsh_sim_sock_retain(st);
  BIO_set_data(b, st);
  BIO_set_shutdown(b, 1);
  BIO_set_init(b, 1);
  return b;
}

// OpenSSL writes to the socket itself, without the MSG_NOSIGNAL Linux needs to keep a closed
// peer from ending the program with SIGPIPE, so the signal is held back on this thread while it
// works, and one that came is taken. macOS sockets are made with SO_NOSIGPIPE.
#ifdef __APPLE__
#define FSH_TLS_QUIET(before) (void)(before)
#define FSH_TLS_LOUD(before) (void)(before)
#else
#define FSH_TLS_QUIET(before) fsh_tls_quiet(&(before))
#define FSH_TLS_LOUD(before) fsh_tls_loud(&(before))
static void fsh_tls_quiet(sigset_t *before) {
  sigset_t pipe_only;
  sigemptyset(&pipe_only);
  sigaddset(&pipe_only, SIGPIPE);
  pthread_sigmask(SIG_BLOCK, &pipe_only, before);
}
static void fsh_tls_loud(sigset_t *before) {
  sigset_t pending, pipe_only;
  sigemptyset(&pipe_only);
  sigaddset(&pipe_only, SIGPIPE);
  sigpending(&pending);
  if (sigismember(&pending, SIGPIPE) && !sigismember(before, SIGPIPE)) {
    int taken;
    sigwait(&pipe_only, &taken);
  }
  pthread_sigmask(SIG_SETMASK, before, NULL);
}
#endif

// The error codes for the certificate failures a client meets most.
static const char *fsh_tls_code(long verify) {
  switch (verify) {
    case X509_V_ERR_HOSTNAME_MISMATCH:
    case X509_V_ERR_IP_ADDRESS_MISMATCH: return "ERR_TLS_CERT_ALTNAME_INVALID";
    case X509_V_ERR_UNABLE_TO_GET_ISSUER_CERT_LOCALLY: return "UNABLE_TO_GET_ISSUER_CERT_LOCALLY";
    case X509_V_ERR_UNABLE_TO_VERIFY_LEAF_SIGNATURE: return "UNABLE_TO_VERIFY_LEAF_SIGNATURE";
    case X509_V_ERR_DEPTH_ZERO_SELF_SIGNED_CERT: return "DEPTH_ZERO_SELF_SIGNED_CERT";
    case X509_V_ERR_SELF_SIGNED_CERT_IN_CHAIN: return "SELF_SIGNED_CERT_IN_CHAIN";
    case X509_V_ERR_CERT_HAS_EXPIRED: return "CERT_HAS_EXPIRED";
    case X509_V_ERR_CERT_NOT_YET_VALID: return "CERT_NOT_YET_VALID";
    case X509_V_ERR_INVALID_PURPOSE: return "ERR_TLS_CERT_INVALID_PURPOSE";
    default: return "EPROTO";
  }
}

// What a failed SSL call means, with the lock held: 0 to wait, the way to wait in *writing; 1 for
// the end of the stream, when reading; or 5 with the reason. number is errno from the call.
static int32_t fsh_tls_failed(fsh_tls *t, int ret, int number, int reading, const char *syscall, int32_t *writing, fsh_str **message) {
  int error = SSL_get_error(t->ssl, ret);
  if (error == SSL_ERROR_WANT_READ || error == SSL_ERROR_WANT_WRITE) {
    *writing = error == SSL_ERROR_WANT_WRITE;
    return 0;
  }
  int handshake = !SSL_is_init_finished(t->ssl);
  if (error == SSL_ERROR_ZERO_RETURN && reading) return 1;
  long verify = SSL_get_verify_result(t->ssl);
  char text[320];
  int32_t failed;
  if (verify != X509_V_OK && SSL_get_verify_mode(t->ssl) != SSL_VERIFY_NONE) {
    snprintf(text, sizeof text, "certificate verify failed: %s", X509_verify_cert_error_string(verify));
    failed = fsh_io_parts(message, text, fsh_tls_code(verify), syscall, NULL);
  } else if (error == SSL_ERROR_SYSCALL && number != 0) {
    errno = number;
    failed = fsh_io_failed(message, reading ? "can't read" : "can't write", syscall);
  } else if (error == SSL_ERROR_SYSCALL || error == SSL_ERROR_ZERO_RETURN
#ifdef SSL_R_UNEXPECTED_EOF_WHILE_READING
             || (handshake && error == SSL_ERROR_SSL && ERR_GET_REASON(ERR_peek_last_error()) == SSL_R_UNEXPECTED_EOF_WHILE_READING)
#endif
  ) {
    failed = fsh_io_parts(message, handshake ? "the connection closed during the TLS handshake" : "the peer closed the TLS connection", "ECONNRESET", syscall, NULL);
  } else {
    const char *why = ERR_reason_error_string(ERR_peek_last_error());
    snprintf(text, sizeof text, "%s: %s", handshake ? "the TLS handshake failed" : "TLS failed", why ? why : "unknown error");
    failed = fsh_io_parts(message, text, "EPROTO", syscall, NULL);
  }
  ERR_clear_error();
  return failed;
}

static int32_t fsh_tls_read(fsh_socket *s, int64_t max, fsh_task *task, fsh_array *out, fsh_str **message) {
  fsh_tls *t = s->tls;
  char buffer[65536];
  size_t n = 0;
  int32_t writing = 0, done = 2;
  sigset_t before;
  pthread_mutex_lock(&t->lock);
  FSH_TLS_QUIET(before);
  ERR_clear_error();
  errno = 0;
  int ok = SSL_read_ex(t->ssl, buffer, (size_t)(max < (int64_t)sizeof buffer ? max : (int64_t)sizeof buffer), &n);
  if (!ok) done = fsh_tls_failed(t, ok, errno, 1, "read", &writing, message);
  FSH_TLS_LOUD(before);
  pthread_mutex_unlock(&t->lock);
  if (done == 2) {
    char *data = fsh_rt_alloc(n);
    memcpy(data, buffer, n);
    *out = (fsh_array){data, (int64_t)n, (int64_t)n};
    return 1;
  }
  if (done == 1) *out = (fsh_array){NULL, 0, 0};
  if (done == 0) {
    if (s->sim) fsh_wait_on(&s->sim->waiters, task, s);
    else fsh_io_wait(s->fd, writing, task);
  }
  return done;
}

// Sends what is left past *written, finishing the handshake first, so writing nothing finishes
// it alone. A retried SSL_write_ex is given the same bytes, as OpenSSL requires.
static int32_t fsh_tls_write(fsh_socket *s, fsh_array *bytes, int64_t *written, fsh_task *task, fsh_str **message) {
  fsh_tls *t = s->tls;
  int32_t writing = 0, done = 1;
  sigset_t before;
  pthread_mutex_lock(&t->lock);
  FSH_TLS_QUIET(before);
  ERR_clear_error();
  errno = 0;
  if (!SSL_is_init_finished(t->ssl)) {
    int ok = SSL_do_handshake(t->ssl);
    if (ok != 1) done = fsh_tls_failed(t, ok, errno, 0, "write", &writing, message);
  }
  while (done == 1 && *written < bytes->length) {
    size_t n = 0;
    errno = 0;
    int ok = SSL_write_ex(t->ssl, bytes->data + *written, (size_t)(bytes->length - *written), &n);
    if (ok) *written += (int64_t)n;
    else done = fsh_tls_failed(t, ok, errno, 0, "write", &writing, message);
  }
  FSH_TLS_LOUD(before);
  pthread_mutex_unlock(&t->lock);
  if (done == 0) {
    if (s->sim) fsh_wait_on(&s->sim->waiters, task, s);
    else fsh_io_wait(s->fd, writing, task);
  }
  return done;
}

static fsh_tls *fsh_tls_new(SSL_CTX *ctx, SSL *ssl) {
  fsh_tls *t = fsh_rt_alloc(sizeof(fsh_tls));
  t->ctx = ctx;
  t->ssl = ssl;
  pthread_mutex_init(&t->lock, NULL);
  return t;
}

static const fsh_tls_ops fsh_tls_calls;

// A listener's new connection, which handshakes as the server inside its first read or write.
static int fsh_tls_accepted(fsh_socket *listener, fsh_socket *conn) {
  fsh_tls *l = listener->tls;
  pthread_mutex_lock(&l->lock);
  SSL *ssl = SSL_new(l->ctx);
  pthread_mutex_unlock(&l->lock);
  if (!ssl) return 0;
  if (conn->sim) {
    BIO *bio = fsh_sim_bio_new(conn->sim);
    if (!bio) {
      SSL_free(ssl);
      return 0;
    }
    SSL_set_bio(ssl, bio, bio);
  } else {
    SSL_set_fd(ssl, conn->fd);
  }
  SSL_set_accept_state(ssl);
  conn->tls = fsh_tls_new(NULL, ssl);
  conn->tls_ops = &fsh_tls_calls;
  return 1;
}

// Sends close_notify when it can without waiting, so the peer sees a clean end.
static void fsh_tls_release(fsh_socket *s) {
  fsh_tls *t = s->tls;
  if (t->ssl) {
    sigset_t before;
    FSH_TLS_QUIET(before);
    if (SSL_is_init_finished(t->ssl)) SSL_shutdown(t->ssl);
    SSL_free(t->ssl);
    ERR_clear_error();
    FSH_TLS_LOUD(before);
  }
  SSL_CTX_free(t->ctx);
  pthread_mutex_destroy(&t->lock);
  fsh_rt_free(t);
  s->tls = NULL;
}

// A half-close's close_notify, sent once the handshake is done; one that would wait is dropped,
// as release drops it, and the FIN that follows still ends the stream.
static void fsh_tls_shutdown(fsh_socket *s) {
  fsh_tls *t = s->tls;
  sigset_t before;
  pthread_mutex_lock(&t->lock);
  FSH_TLS_QUIET(before);
  if (t->ssl && SSL_is_init_finished(t->ssl)) SSL_shutdown(t->ssl);
  ERR_clear_error();
  FSH_TLS_LOUD(before);
  pthread_mutex_unlock(&t->lock);
}

// Non-blocking check that an idle TLS stream is still open with no buffered or incoming
// application data: SSL_peek transparently consumes post-handshake records such as TLS 1.3
// NewSessionTicket without returning them as data.
static int fsh_tls_quiet(fsh_socket *s) {
  fsh_tls *t = s->tls;
  if (!t || !t->ssl) return 0;
  pthread_mutex_lock(&t->lock);
  int ok = 0;
  if (t->ssl && !(SSL_get_shutdown(t->ssl) & SSL_RECEIVED_SHUTDOWN) && !SSL_has_pending(t->ssl)) {
    char b;
    sigset_t before;
    FSH_TLS_QUIET(before);
    int n = SSL_peek(t->ssl, &b, 1);
    int err = n <= 0 ? SSL_get_error(t->ssl, n) : SSL_ERROR_NONE;
    ERR_clear_error();
    FSH_TLS_LOUD(before);
    ok = (n < 0 && err == SSL_ERROR_WANT_READ && !(SSL_get_shutdown(t->ssl) & SSL_RECEIVED_SHUTDOWN));
  }
  pthread_mutex_unlock(&t->lock);
  return ok;
}

static const fsh_tls_ops fsh_tls_calls = { fsh_tls_read, fsh_tls_write, fsh_tls_accepted, fsh_tls_release, fsh_tls_shutdown, fsh_tls_quiet };

static SSL_CTX *fsh_tls_context(int server) {
  SSL_CTX *ctx = SSL_CTX_new(server ? TLS_server_method() : TLS_client_method());
  if (!ctx) return NULL;
  SSL_CTX_set_min_proto_version(ctx, TLS1_2_VERSION);
  if (!server) SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER, NULL);
  return ctx;
}

// The client context trusting the system's certificates, made once, since loading them takes a
// while: OpenSSL's default paths, which a Homebrew OpenSSL points at the bundle it keeps.
static SSL_CTX *fsh_tls_system;
static pthread_once_t fsh_tls_system_once = PTHREAD_ONCE_INIT;
static void fsh_tls_system_load(void) {
  fsh_tls_system = fsh_tls_context(0);
  if (fsh_tls_system) SSL_CTX_set_default_verify_paths(fsh_tls_system);
}

// A BIO holding a copy of a string's bytes (an owning memory BIO, since FSH_OPEN's view for a
// packed small string lives on this frame's stack).
static BIO *fsh_tls_bio(fsh_str *pem) {
  FSH_OPEN(pem);
  if (pem->length < 0 || pem->length > INT_MAX) return NULL;
  BIO *bio = BIO_new(BIO_s_mem());
  if (!bio) return NULL;
  if (pem->length > 0 && BIO_write(bio, pem->bytes, (int)pem->length) != (int)pem->length) {
    BIO_free(bio);
    return NULL;
  }
  return bio;
}

static fsh_str *fsh_tls_said(const char *text) {
  return fsh_rt_str_from_cstring(text);
}

// Whether a name is a DNS host name: dot-separated labels of 1 to 63 letters, digits, hyphens and
// underscores, at most 253 bytes. What isn't one is refused here, before OpenSSL sees it.
// OpenSSL 4 refuses a few more, such as one-character names and labels starting or ending with
// a hyphen, which OpenSSL 3 checks against the certificate; those fail closed with the same error.
static int fsh_tls_host_name(const char *host) {
  size_t length = strlen(host), label = 0;
  if (length == 0 || length > 253) return 0;
  for (const char *c = host; *c; c++) {
    if (*c == '.') {
      if (label == 0) return 0;
      label = 0;
    } else if ((*c >= 'a' && *c <= 'z') || (*c >= 'A' && *c <= 'Z') || (*c >= '0' && *c <= '9') || *c == '-' || *c == '_') {
      if (++label > 63) return 0;
    } else return 0;
  }
  return label > 0;
}

// The client's own certificate chain and key, in PEM, on a context. Gives why they can't be
// used, or NULL.
static const char *fsh_tls_identity(SSL_CTX *ctx, const char *cert, const char *key) {
  BIO *bio = BIO_new_mem_buf(cert, -1);
  X509 *leaf = PEM_read_bio_X509(bio, NULL, NULL, NULL);
  int ok = leaf && SSL_CTX_use_certificate(ctx, leaf);
  X509_free(leaf);
  X509 *more;
  while (ok && (more = PEM_read_bio_X509(bio, NULL, NULL, NULL))) {
    if (!SSL_CTX_add_extra_chain_cert(ctx, more)) {
      X509_free(more);
      ok = 0;
    }
  }
  BIO_free(bio);
  ERR_clear_error();
  if (!ok) return "the 'cert' option holds no PEM certificate OpenSSL can use";
  bio = BIO_new_mem_buf(key, -1);
  EVP_PKEY *pkey = PEM_read_bio_PrivateKey(bio, NULL, NULL, NULL);
  BIO_free(bio);
  ok = pkey && SSL_CTX_use_PrivateKey(ctx, pkey);
  EVP_PKEY_free(pkey);
  if (ok && !SSL_CTX_check_private_key(ctx)) ok = -1;
  ERR_clear_error();
  if (ok == -1) return "the 'key' option's private key doesn't match the 'cert' option's certificate";
  return ok ? NULL : "the 'key' option holds no unencrypted PEM private key";
}

// Starts TLS as the client on a connected stream, verifying the server's certificate for name, a
// host name or an IP address, against the PEM certificates in ca, or the system's when ca is
// empty, as the ca option takes it. Gives why it can't, or an empty string. fetch's other TLS
// options follow the certificates in ca, each after a 0x01 byte, which PEM never holds: the
// client's certificate chain and key for mutual TLS, then "1" when the server goes unverified.
fsh_str *fsh_rt_tls_client(fsh_socket *s, fsh_str *name, fsh_str *packed, fsh_str *alpn) {
  // A second session would replace the first, leaking it and racing a read through a clone.
  if (s->tls) return fsh_tls_said("the stream already speaks TLS");
  char *host = fsh_rt_str_cstring(name);
  if (!host || !host[0]) {
    fsh_rt_free(host);
    return fsh_tls_said("the server name to verify is empty or holds a NUL byte");
  }
  char *ca = fsh_rt_str_cstring(packed);
  if (!ca) {
    fsh_rt_free(host);
    return fsh_tls_said("the TLS options hold a NUL byte");
  }
  char *cert = strchr(ca, 1), *key = NULL;
  int insecure = 0;
  if (cert) {
    *cert++ = 0;
    key = strchr(cert, 1);
    char *flags = key ? strchr(key + 1, 1) : NULL;
    if (key) *key++ = 0;
    if (flags) *flags++ = 0;
    insecure = flags && flags[0] == '1';
  }
  int identity = cert && cert[0];
  SSL_CTX *ctx;
  if (!ca[0] && !identity && !insecure) {
    pthread_once(&fsh_tls_system_once, fsh_tls_system_load);
    ctx = fsh_tls_system;
    if (ctx) SSL_CTX_up_ref(ctx);
  } else {
    ctx = fsh_tls_context(0);
    const char *why = NULL;
    if (ctx && ca[0]) {
      int trusted = 0;
      BIO *bio = BIO_new_mem_buf(ca, -1);
      X509 *one;
      while ((one = PEM_read_bio_X509(bio, NULL, NULL, NULL))) {
        X509_STORE_add_cert(SSL_CTX_get_cert_store(ctx), one);
        X509_free(one);
        trusted++;
      }
      BIO_free(bio);
      ERR_clear_error();
      if (!trusted) why = "the 'ca' option holds no PEM certificate";
    // ponytail: a context with a client certificate loads the system's certificates again for each
    // connection; cache one per identity if mutual TLS connections come often.
    } else if (ctx && !insecure) SSL_CTX_set_default_verify_paths(ctx);
    if (ctx && !why && identity) why = fsh_tls_identity(ctx, cert, key ? key : "");
    if (ctx && insecure) {
      SSL_CTX_set_verify(ctx, SSL_VERIFY_NONE, NULL);
      static int warned;
      if (!__atomic_exchange_n(&warned, 1, __ATOMIC_ACQ_REL)) fputs("warning: TLS certificate verification is off (tls.insecure), so any server can pose as the one a request names\n", stderr);
    }
    if (why) {
      SSL_CTX_free(ctx);
      fsh_rt_free(host);
      fsh_rt_free(ca);
      return fsh_tls_said(why);
    }
  }
  fsh_rt_free(ca);
  SSL *ssl = ctx ? SSL_new(ctx) : NULL;
  if (!ssl) {
    SSL_CTX_free(ctx);
    fsh_rt_free(host);
    ERR_clear_error();
    return fsh_tls_said("can't set up TLS");
  }
  if (s->sim) {
    BIO *bio = fsh_sim_bio_new(s->sim);
    if (!bio) {
      SSL_free(ssl);
      SSL_CTX_free(ctx);
      fsh_rt_free(host);
      ERR_clear_error();
      return fsh_tls_said("can't set up TLS");
    }
    SSL_set_bio(ssl, bio, bio);
  } else {
    SSL_set_fd(ssl, s->fd);
  }
  SSL_set_connect_state(ssl);
  // An absolute name's trailing dot names the same host. An address is checked
  // against the certificate's IP addresses and isn't sent as SNI, which takes only names. Any
  // name OpenSSL can't check against fails here, since a connection without the check would
  // take any certificate a trusted CA signed.
  size_t length = strlen(host);
  if (length > 1 && host[length - 1] == '.') host[--length] = 0;
  unsigned char address[16];
  int checked;
  if (insecure) checked = inet_pton(AF_INET, host, address) == 1 || inet_pton(AF_INET6, host, address) == 1 || !fsh_tls_host_name(host) || SSL_set_tlsext_host_name(ssl, host);
  else if (inet_pton(AF_INET, host, address) == 1 || inet_pton(AF_INET6, host, address) == 1) checked = X509_VERIFY_PARAM_set1_ip_asc(SSL_get0_param(ssl), host);
  else checked = fsh_tls_host_name(host) && SSL_set_tlsext_host_name(ssl, host) && X509_VERIFY_PARAM_set1_host(SSL_get0_param(ssl), host, 0);
  if (!checked) {
    char text[400];
    snprintf(text, sizeof text, "'%.200s' isn't a host name or IP address a certificate can be checked against", host);
    SSL_free(ssl);
    SSL_CTX_free(ctx);
    fsh_rt_free(host);
    ERR_clear_error();
    return fsh_tls_said(text);
  }
  fsh_rt_free(host);
  // The protocols offered, as "h2,http/1.1", in the wire form ALPN sends: each name after its length.
  if (fsh_len(alpn) > 0) {
    char *list = fsh_rt_str_cstring(alpn);
    unsigned char wire[256];
    size_t at = 0, from = 0, n = list ? strlen(list) : 0;
    for (size_t i = 0; list && i <= n; i++) {
      if (i < n && list[i] != ',') continue;
      size_t len = i - from;
      if (len > 0 && len < 256 && at + 1 + len <= sizeof wire) {
        wire[at++] = (unsigned char)len;
        memcpy(wire + at, list + from, len);
        at += len;
      }
      from = i + 1;
    }
    fsh_rt_free(list);
    if (at > 0) SSL_set_alpn_protos(ssl, wire, (unsigned int)at);
  }
  s->tls = fsh_tls_new(ctx, ssl);
  s->tls_ops = &fsh_tls_calls;
  return fsh_tls_said("");
}

// A server's choice from what a client offers: h2 before http/1.1, or acme-tls/1 when the active
// server certificate carries the RFC 8737 id-pe-acmeIdentifier extension (1.3.6.1.5.5.7.1.31),
// and nothing when none match so a client that asked for something else carries on without ALPN.
static int fsh_tls_alpn_select(SSL *ssl, const unsigned char **out, unsigned char *outlen, const unsigned char *in, unsigned int inlen, void *arg) {
  static const unsigned char ours[] = "\x02h2\x08http/1.1";
  static const unsigned char acme[] = "\x0a" "acme-tls/1";
  (void)arg;
  if (SSL_select_next_proto((unsigned char **)out, outlen, ours, sizeof ours - 1, in, inlen) == OPENSSL_NPN_NEGOTIATED) return SSL_TLSEXT_ERR_OK;
  X509 *cert = SSL_get_certificate(ssl);
  if (cert) {
    ASN1_OBJECT *oid = OBJ_txt2obj("1.3.6.1.5.5.7.1.31", 1);
    int has_acme = oid && X509_get_ext_by_OBJ(cert, oid, -1) >= 0;
    ASN1_OBJECT_free(oid);
    if (has_acme && SSL_select_next_proto((unsigned char **)out, outlen, acme, sizeof acme - 1, in, inlen) == OPENSSL_NPN_NEGOTIATED) {
      return SSL_TLSEXT_ERR_OK;
    }
  }
  return SSL_TLSEXT_ERR_NOACK;
}

// The protocol ALPN chose for a stream once its handshake is done, or an empty string.
fsh_str *fsh_rt_tls_protocol(fsh_socket *s) {
  const unsigned char *p = NULL;
  unsigned int n = 0;
  if (s->tls && ((fsh_tls *)s->tls)->ssl) SSL_get0_alpn_selected(((fsh_tls *)s->tls)->ssl, &p, &n);
  char text[256];
  if (!p || n >= sizeof text) n = 0;
  if (n > 0) memcpy(text, p, n);
  text[n] = 0;
  return fsh_tls_said(text);
}

static void fsh_tls_x509_san(BIO *out, const X509 *cert);

static void fsh_tls_x509_san_entries(BIO *out, const X509 *cert) {
  GENERAL_NAMES *sans = (GENERAL_NAMES *)X509_get_ext_d2i(cert, NID_subject_alt_name, NULL, NULL);
  if (!sans) return;
  int count = sk_GENERAL_NAME_num(sans);
  BIO *tmp = BIO_new(BIO_s_mem());
  if (tmp) {
    int emitted = 0;
    for (int i = 0; i < count; i++) {
      GENERAL_NAME *gn = sk_GENERAL_NAME_value(sans, i);
      if (!gn) continue;
      (void)BIO_reset(tmp);
      GENERAL_NAME_print(tmp, gn);
      char *text = NULL;
      long n = BIO_get_mem_data(tmp, &text);
      if (!text || n <= 0) continue;
      if (emitted > 0) BIO_write(out, "\002", 1);
      for (long j = 0; j < n; j++) {
        unsigned char ch = (unsigned char)text[j];
        if (ch == 1 || ch == 2) BIO_write(out, " ", 1);
        else BIO_write(out, &text[j], 1);
      }
      emitted++;
    }
    BIO_free(tmp);
  }
  GENERAL_NAMES_free(sans);
}

// A server context for the PEM certificate chain in cert and its private key in packed_key, or
// NULL with why it can't be made in *why. packed_key may hold optional client-auth settings after
// 0x01 separators (which PEM never contains): key\001mode\001ca where mode is "0" (none), "1"
// (optional), or "2" (require), and ca is the PEM CA bundle trusted for client certificates.
static SSL_CTX *fsh_tls_server(fsh_str *cert, fsh_str *packed_key, const char **why) {
  char *key_buf = fsh_rt_str_cstring(packed_key);
  if (!key_buf) {
    *why = "the TLS options hold a NUL byte";
    return NULL;
  }
  char *mode_str = strchr(key_buf, 1);
  char *ca_str = NULL;
  int client_auth = 0;
  if (mode_str) {
    *mode_str++ = 0;
    ca_str = strchr(mode_str, 1);
    if (ca_str) *ca_str++ = 0;
    if (mode_str[0] == '1' && mode_str[1] == 0) client_auth = 1;
    else if (mode_str[0] == '2' && mode_str[1] == 0) client_auth = 2;
    else if (mode_str[0] != 0 && !(mode_str[0] == '0' && mode_str[1] == 0)) {
      fsh_rt_free(key_buf);
      *why = "invalid TLS clientAuth mode";
      return NULL;
    }
  }
  SSL_CTX *ctx = fsh_tls_context(1);
  if (!ctx) {
    fsh_rt_free(key_buf);
    *why = "can't set up TLS";
    return NULL;
  }
  *why = NULL;
  BIO *bio = fsh_tls_bio(cert);
  X509 *leaf = bio ? PEM_read_bio_X509(bio, NULL, NULL, NULL) : NULL;
  if (!leaf || !SSL_CTX_use_certificate(ctx, leaf)) *why = "the TLS 'cert' holds no PEM certificate";
  X509_free(leaf);
  X509 *more;
  while (!*why && (more = PEM_read_bio_X509(bio, NULL, NULL, NULL))) {
    if (!SSL_CTX_add0_chain_cert(ctx, more)) X509_free(more);
  }
  BIO_free(bio);
  if (!*why) {
    bio = BIO_new_mem_buf(key_buf, -1);
    EVP_PKEY *pkey = bio ? PEM_read_bio_PrivateKey(bio, NULL, NULL, NULL) : NULL;
    BIO_free(bio);
    if (!pkey || !SSL_CTX_use_PrivateKey(ctx, pkey)) *why = "the TLS 'key' holds no PEM private key";
    else if (!SSL_CTX_check_private_key(ctx)) *why = "the TLS 'key' isn't the private key of the 'cert' certificate";
    EVP_PKEY_free(pkey);
  }
  if (!*why) {
    int has_ca = ca_str && ca_str[0];
    if (client_auth > 0 && !has_ca) {
      *why = "client certificate verification requires a non-empty 'ca' PEM bundle";
    } else if (has_ca) {
      int trusted = 0;
      STACK_OF(X509_NAME) *ca_list = sk_X509_NAME_new_null();
      BIO *ca_bio = BIO_new_mem_buf(ca_str, -1);
      X509 *one;
      while (ca_bio && (one = PEM_read_bio_X509(ca_bio, NULL, NULL, NULL))) {
        X509_STORE_add_cert(SSL_CTX_get_cert_store(ctx), one);
        ERR_clear_error();
        if (ca_list) {
          X509_NAME *subj = X509_NAME_dup((X509_NAME *)X509_get_subject_name(one));
          if (subj && !sk_X509_NAME_push(ca_list, subj)) X509_NAME_free(subj);
        }
        X509_free(one);
        trusted++;
      }
      BIO_free(ca_bio);
      ERR_clear_error();
      if (!trusted) {
        if (ca_list) sk_X509_NAME_pop_free(ca_list, X509_NAME_free);
        *why = "the TLS 'ca' holds no PEM certificate";
      } else if (client_auth > 0) {
        if (ca_list) SSL_CTX_set_client_CA_list(ctx, ca_list);
        int verify_mode = SSL_VERIFY_PEER;
        if (client_auth == 2) verify_mode |= SSL_VERIFY_FAIL_IF_NO_PEER_CERT;
        SSL_CTX_set_verify(ctx, verify_mode, NULL);
        SSL_CTX_set_purpose(ctx, X509_PURPOSE_SSL_CLIENT);
      } else {
        if (ca_list) sk_X509_NAME_pop_free(ca_list, X509_NAME_free);
      }
    }
  }
  fsh_rt_free(key_buf);
  ERR_clear_error();
  if (*why) {
    SSL_CTX_free(ctx);
    return NULL;
  }
  SSL_CTX_set_alpn_select_cb(ctx, fsh_tls_alpn_select, NULL);
  return ctx;
}

// A certificate name as Node's X509Certificate gives it: an attribute a line, with control
// characters escaped, so none holds the separator fsh_rt_tls_session puts between fields.
// It takes the name without const, as OpenSSL 1.1's X509_NAME_print_ex does; OpenSSL 3's getters
// give a const one, cast at the call, which only reads it.
static void fsh_tls_name(BIO *out, X509_NAME *name) {
  X509_NAME_print_ex(out, name, 0, (XN_FLAG_SEP_MULTILINE | XN_FLAG_FN_SN | ASN1_STRFLGS_ESC_2253 | ASN1_STRFLGS_ESC_CTRL | ASN1_STRFLGS_UTF8_CONVERT) & ~ASN1_STRFLGS_ESC_MSB);
}

// What a stream's TLS session agreed, once its handshake is done, as fields each ended by a \001
// byte: the version, the cipher suite and the ALPN protocol, then, when the peer sent a
// certificate, its subject, issuer, start and end of validity and SHA-256 fingerprint. Otherwise
// why it can't, with no \001 in it.
fsh_str *fsh_rt_tls_session(fsh_socket *s) {
  fsh_tls *t = s->tls;
  if (!t || !t->ssl) return fsh_tls_said("the stream doesn't speak TLS");
  BIO *out = BIO_new(BIO_s_mem());
  if (!out) return fsh_tls_said("can't read the TLS session");
  pthread_mutex_lock(&t->lock);
  if (!SSL_is_init_finished(t->ssl)) {
    pthread_mutex_unlock(&t->lock);
    BIO_free(out);
    return fsh_tls_said("the TLS handshake hasn't finished; it runs in the stream's first read or write");
  }
  const unsigned char *alpn = NULL;
  unsigned int n = 0;
  SSL_get0_alpn_selected(t->ssl, &alpn, &n);
  BIO_printf(out, "%s\001%s\001", SSL_get_version(t->ssl), SSL_get_cipher_name(t->ssl));
  if (alpn && n > 0) BIO_write(out, alpn, (int)n);
  BIO_write(out, "\001", 1);
  X509 *peer = SSL_get0_peer_certificate(t->ssl);
  if (peer) {
    unsigned char md[EVP_MAX_MD_SIZE];
    unsigned int length = 0;
    fsh_tls_name(out, (X509_NAME *)X509_get_subject_name(peer));
    BIO_write(out, "\001", 1);
    fsh_tls_name(out, (X509_NAME *)X509_get_issuer_name(peer));
    BIO_write(out, "\001", 1);
    ASN1_TIME_print(out, X509_get0_notBefore(peer));
    BIO_write(out, "\001", 1);
    ASN1_TIME_print(out, X509_get0_notAfter(peer));
    BIO_write(out, "\001", 1);
    if (X509_digest(peer, EVP_sha256(), md, &length)) {
      for (unsigned int i = 0; i < length; i++) BIO_printf(out, i == 0 ? "%02X" : ":%02X", md[i]);
    }
    BIO_write(out, "\001", 1);
    fsh_tls_x509_san(out, peer);
    BIO_write(out, "\001", 1);
    const ASN1_INTEGER *serial = X509_get0_serialNumber(peer);
    BIGNUM *bn = serial ? ASN1_INTEGER_to_BN(serial, NULL) : NULL;
    if (bn) {
      char *hex = BN_bn2hex(bn);
      if (hex) {
        BIO_puts(out, hex);
        OPENSSL_free(hex);
      }
      BN_free(bn);
    }
    BIO_write(out, "\001", 1);
    BIO_write(out, SSL_get_verify_result(t->ssl) == X509_V_OK ? "1" : "0", 1);
    BIO_write(out, "\001", 1);
    fsh_tls_x509_san_entries(out, peer);
    BIO_write(out, "\001", 1);
  }
  pthread_mutex_unlock(&t->lock);
  BIO_write(out, "", 1);
  char *text = NULL;
  BIO_get_mem_data(out, &text);
  fsh_str *said = fsh_tls_said(text);
  BIO_free(out);
  ERR_clear_error();
  return said;
}

// Has a listener's connections speak TLS as the server, with the PEM certificate chain in cert
// and its private key in key. Gives why it can't, or an empty string.
fsh_str *fsh_rt_tls_listen(fsh_socket *listener, fsh_str *cert, fsh_str *key) {
  if (listener->tls) return fsh_tls_said("the listener already speaks TLS");
  const char *why;
  SSL_CTX *ctx = fsh_tls_server(cert, key, &why);
  if (!ctx) return fsh_tls_said(why);
  listener->tls = fsh_tls_new(ctx, NULL);
  listener->tls_ops = &fsh_tls_calls;
  return fsh_tls_said("");
}

// Swaps a TLS listener's context for one made from a new certificate chain and key, once they're
// checked, so connections accepted from then on use them. Each open connection's SSL object holds
// its own reference to the context it was made from, so freeing the old one here drops none.
fsh_str *fsh_rt_tls_reload(fsh_socket *listener, fsh_str *cert, fsh_str *key) {
  fsh_tls *t = listener->tls;
  if (!t || t->ssl) return fsh_tls_said("the listener doesn't speak TLS");
  const char *why;
  SSL_CTX *ctx = fsh_tls_server(cert, key, &why);
  if (!ctx) return fsh_tls_said(why);
  pthread_mutex_lock(&t->lock);
  SSL_CTX *old = t->ctx;
  t->ctx = ctx;
  pthread_mutex_unlock(&t->lock);
  SSL_CTX_free(old);
  return fsh_tls_said("");
}

// Into out, 32 bytes, 16 for MD5 and 20 for SHA-1: SHA-256 of data (0), HMAC-SHA-256 of data keyed by key (1),
// PBKDF2-HMAC-SHA-256 of the password key salted with data over rounds (2), MD5 of data (3), or
// SHA-1 of data (4).
// 1 when OpenSSL did it; each call's own success value is checked, as they differ.
int64_t fsh_rt_crypto_digest(int64_t which, const uint8_t *key, int64_t key_length, const uint8_t *data, int64_t length, int64_t rounds, uint8_t *out) {
  unsigned int n = 0;
  int ok = 0;
  switch (which) {
    case 0: ok = length >= 0 && EVP_Digest(data, (size_t)length, out, &n, EVP_sha256(), NULL) == 1 && n == 32; break;
    case 1: ok = key_length >= 0 && key_length <= INT_MAX && length >= 0 && HMAC(EVP_sha256(), key, (int)key_length, data, (size_t)length, out, &n) != NULL && n == 32; break;
    case 2: ok = key_length >= 0 && key_length <= INT_MAX && length >= 0 && length <= INT_MAX && rounds > 0 && rounds <= INT_MAX && PKCS5_PBKDF2_HMAC((const char *)key, (int)key_length, data, (int)length, (int)rounds, EVP_sha256(), 32, out) == 1; break;
    case 3: ok = length >= 0 && EVP_Digest(data, (size_t)length, out, &n, EVP_md5(), NULL) == 1 && n == 16; break;
    case 4: ok = length >= 0 && EVP_Digest(data, (size_t)length, out, &n, EVP_sha1(), NULL) == 1 && n == 20; break;
  }
  ERR_clear_error();
  return ok;
}

// std:auth's JWT algorithms by number: HS256 (0), HS384 (1), HS512 (2), RS256 (3), ES256 (4) and
// EdDSA (5), whose Ed25519 hashes inside the signature.
static const EVP_MD *fsh_jwt_md(int64_t which) {
  return which == 1 ? EVP_sha384() : which == 2 ? EVP_sha512() : which == 5 ? NULL : EVP_sha256();
}

// A PEM key of the kind the algorithm signs with: RSA, P-256 or Ed25519, or NULL.
static EVP_PKEY *fsh_jwt_key(int64_t which, const uint8_t *key, int64_t length, int private) {
  if (length < 0 || length > INT_MAX) return NULL;
  BIO *b = BIO_new_mem_buf(key, (int)length);
  if (b == NULL) return NULL;
  EVP_PKEY *k = private ? PEM_read_bio_PrivateKey(b, NULL, NULL, NULL) : PEM_read_bio_PUBKEY(b, NULL, NULL, NULL);
  BIO_free(b);
  if (k == NULL) return NULL;
  char group[32] = "";
  size_t n = 0;
  int fits = which == 3 ? EVP_PKEY_is_a(k, "RSA") && EVP_PKEY_get_bits(k) >= 2048
    : which == 4 ? EVP_PKEY_is_a(k, "EC") && EVP_PKEY_get_utf8_string_param(k, OSSL_PKEY_PARAM_GROUP_NAME, group, sizeof group, &n) == 1 && strcmp(group, "prime256v1") == 0
    : EVP_PKEY_is_a(k, "ED25519");
  if (!fits) { EVP_PKEY_free(k); return NULL; }
  return k;
}

// Signs data with the key into out, which holds 1024 bytes, giving the signature's length; -1
// when the key isn't one the algorithm takes. ES256's is JWS's 64 bytes of r then s, not DER.
int64_t fsh_rt_crypto_sign(int64_t which, const uint8_t *key, int64_t key_length, const uint8_t *data, int64_t length, uint8_t *out) {
  int64_t made = -1;
  if (which <= 2) {
    unsigned int n = 0;
    if (key_length >= 0 && key_length <= INT_MAX && length >= 0 && HMAC(fsh_jwt_md(which), key, (int)key_length, data, (size_t)length, out, &n) != NULL) made = n;
    ERR_clear_error();
    return made;
  }
  EVP_PKEY *k = fsh_jwt_key(which, key, key_length, 1);
  EVP_MD_CTX *ctx = EVP_MD_CTX_new();
  uint8_t der[1024];
  size_t n = sizeof der;
  if (k != NULL && ctx != NULL && EVP_DigestSignInit(ctx, NULL, fsh_jwt_md(which), NULL, k) == 1 && EVP_DigestSign(ctx, der, &n, data, (size_t)length) == 1) {
    if (which != 4) { memcpy(out, der, n); made = (int64_t)n; }
    else {
      const uint8_t *at = der;
      ECDSA_SIG *sig = d2i_ECDSA_SIG(NULL, &at, (long)n);
      if (sig != NULL && BN_bn2binpad(ECDSA_SIG_get0_r(sig), out, 32) == 32 && BN_bn2binpad(ECDSA_SIG_get0_s(sig), out + 32, 32) == 32) made = 64;
      ECDSA_SIG_free(sig);
    }
  }
  EVP_MD_CTX_free(ctx);
  EVP_PKEY_free(k);
  ERR_clear_error();
  return made;
}

// Whether sig is data's signature under the key: 1 when it is, 0 when it isn't, -1 when the key
// isn't one the algorithm takes. An HMAC is compared in constant time.
int64_t fsh_rt_crypto_verify(int64_t which, const uint8_t *key, int64_t key_length, const uint8_t *data, int64_t length, const uint8_t *sig, int64_t sig_length) {
  if (which <= 2) {
    uint8_t mac[EVP_MAX_MD_SIZE];
    unsigned int n = 0;
    int64_t ok = key_length >= 0 && key_length <= INT_MAX && length >= 0 && HMAC(fsh_jwt_md(which), key, (int)key_length, data, (size_t)length, mac, &n) != NULL && (int64_t)n == sig_length && CRYPTO_memcmp(mac, sig, n) == 0;
    ERR_clear_error();
    return ok;
  }
  EVP_PKEY *k = fsh_jwt_key(which, key, key_length, 0);
  if (k == NULL) { ERR_clear_error(); return -1; }
  uint8_t der[128];
  const uint8_t *given = sig;
  size_t given_length = (size_t)sig_length;
  int64_t ok = 0;
  int shaped = 1;
  if (which == 4) {
    shaped = 0;
    ECDSA_SIG *es = sig_length == 64 ? ECDSA_SIG_new() : NULL;
    BIGNUM *r = es != NULL ? BN_bin2bn(sig, 32, NULL) : NULL;
    BIGNUM *s = es != NULL ? BN_bin2bn(sig + 32, 32, NULL) : NULL;
    if (r != NULL && s != NULL && ECDSA_SIG_set0(es, r, s) == 1) {
      uint8_t *at = der;
      int n = i2d_ECDSA_SIG(es, &at);
      if (n > 0) { given = der; given_length = (size_t)n; shaped = 1; }
    } else { BN_free(r); BN_free(s); }
    ECDSA_SIG_free(es);
  }
  EVP_MD_CTX *ctx = EVP_MD_CTX_new();
  if (shaped && ctx != NULL && EVP_DigestVerifyInit(ctx, NULL, fsh_jwt_md(which), NULL, k) == 1) ok = EVP_DigestVerify(ctx, given, given_length, data, (size_t)length) == 1;
  EVP_MD_CTX_free(ctx);
  EVP_PKEY_free(k);
  ERR_clear_error();
  return ok;
}

// A password's hash into out: argon2id (0) with a KiB of memory, b passes and c lanes, run on one
// thread, or scrypt (1) with N = a, r = b and p = c. 1 when done, 0 when the parameters were
// refused, -1 when this OpenSSL has no Argon2, which came in 3.2.
int64_t fsh_rt_crypto_kdf(int64_t kind, const uint8_t *password, int64_t password_length, const uint8_t *salt, int64_t salt_length, int64_t a, int64_t b, int64_t c, uint8_t *out, int64_t out_length) {
  int64_t ok = 0;
  if (kind == 1) ok = EVP_PBE_scrypt((const char *)password, (size_t)password_length, salt, (size_t)salt_length, (uint64_t)a, (uint64_t)b, (uint64_t)c, (uint64_t)1 << 31, out, (size_t)out_length) == 1;
  else {
#if OPENSSL_VERSION_NUMBER >= 0x30200000L
    EVP_KDF *kdf = EVP_KDF_fetch(NULL, "ARGON2ID", NULL);
    EVP_KDF_CTX *ctx = kdf != NULL ? EVP_KDF_CTX_new(kdf) : NULL;
    if (ctx == NULL) ok = -1;
    else {
      uint32_t memory = (uint32_t)a, passes = (uint32_t)b, lanes = (uint32_t)c, threads = 1;
      OSSL_PARAM params[] = {
        OSSL_PARAM_construct_octet_string(OSSL_KDF_PARAM_PASSWORD, (void *)password, (size_t)password_length),
        OSSL_PARAM_construct_octet_string(OSSL_KDF_PARAM_SALT, (void *)salt, (size_t)salt_length),
        OSSL_PARAM_construct_uint32(OSSL_KDF_PARAM_ITER, &passes),
        OSSL_PARAM_construct_uint32(OSSL_KDF_PARAM_THREADS, &threads),
        OSSL_PARAM_construct_uint32(OSSL_KDF_PARAM_ARGON2_LANES, &lanes),
        OSSL_PARAM_construct_uint32(OSSL_KDF_PARAM_ARGON2_MEMCOST, &memory),
        OSSL_PARAM_construct_end(),
      };
      ok = EVP_KDF_derive(ctx, out, (size_t)out_length, params) == 1;
    }
    EVP_KDF_CTX_free(ctx);
    EVP_KDF_free(kdf);
#else
    ok = -1;
#endif
  }
  ERR_clear_error();
  return ok;
}

// Key derivation over HMAC with SHA-1, SHA-256, SHA-384 or SHA-512 (digest 0 to 3): PBKDF2 (kind 0)
// of the password key salted with salt over rounds, or HKDF (1) of the key material with salt and
// info, extracted then expanded. 1 when out holds out_length bytes, 0 when OpenSSL refused. An
// empty salt or info is left unset, which HKDF reads as the same thing.
int64_t fsh_rt_crypto_derive(int64_t kind, int64_t digest, const uint8_t *key, int64_t key_length, const uint8_t *salt, int64_t salt_length, const uint8_t *info, int64_t info_length, int64_t rounds, uint8_t *out, int64_t out_length) {
  static const char *names[] = { "SHA1", "SHA256", "SHA384", "SHA512" };
  if (digest < 0 || digest > 3 || out_length <= 0 || out_length > INT_MAX) return 0;
  int64_t ok = 0;
  if (kind == 0) {
    const EVP_MD *md = digest == 0 ? EVP_sha1() : digest == 1 ? EVP_sha256() : digest == 2 ? EVP_sha384() : EVP_sha512();
    ok = rounds > 0 && rounds <= INT_MAX && key_length >= 0 && key_length <= INT_MAX && salt_length >= 0 && salt_length <= INT_MAX
      && PKCS5_PBKDF2_HMAC((const char *)key, (int)key_length, salt, (int)salt_length, (int)rounds, md, (int)out_length, out) == 1;
  } else {
    EVP_KDF *kdf = EVP_KDF_fetch(NULL, "HKDF", NULL);
    EVP_KDF_CTX *ctx = kdf != NULL ? EVP_KDF_CTX_new(kdf) : NULL;
    if (ctx != NULL) {
      OSSL_PARAM params[5];
      int n = 0;
      params[n++] = OSSL_PARAM_construct_utf8_string(OSSL_KDF_PARAM_DIGEST, (char *)names[digest], 0);
      params[n++] = OSSL_PARAM_construct_octet_string(OSSL_KDF_PARAM_KEY, (void *)key, (size_t)key_length);
      if (salt_length > 0) params[n++] = OSSL_PARAM_construct_octet_string(OSSL_KDF_PARAM_SALT, (void *)salt, (size_t)salt_length);
      if (info_length > 0) params[n++] = OSSL_PARAM_construct_octet_string(OSSL_KDF_PARAM_INFO, (void *)info, (size_t)info_length);
      params[n] = OSSL_PARAM_construct_end();
      ok = EVP_KDF_derive(ctx, out, (size_t)out_length, params) == 1;
    }
    EVP_KDF_CTX_free(ctx);
    EVP_KDF_free(kdf);
  }
  ERR_clear_error();
  return ok;
}

// Authenticated encryption with a 32-byte key and a 12-byte nonce: AES-256-GCM (0) or
// ChaCha20-Poly1305 (1). Sealing writes length bytes of ciphertext then the 16-byte tag into out;
// opening takes the tag from the 16 bytes after data's length bytes and writes the plaintext. 1 when
// done, 0 when the tag doesn't match or OpenSSL refused. Data goes through in pieces EVP's int
// lengths hold.
int64_t fsh_rt_crypto_aead(int64_t which, int64_t seal, const uint8_t *key, const uint8_t *nonce, const uint8_t *aad, int64_t aad_length, const uint8_t *data, int64_t length, uint8_t *out) {
  EVP_CIPHER_CTX *ctx = EVP_CIPHER_CTX_new();
  const EVP_CIPHER *cipher = which == 0 ? EVP_aes_256_gcm() : EVP_chacha20_poly1305();
  int ok = ctx != NULL && EVP_CipherInit_ex(ctx, cipher, NULL, NULL, NULL, (int)seal) == 1
    && EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_AEAD_SET_IVLEN, 12, NULL) == 1
    && EVP_CipherInit_ex(ctx, NULL, NULL, key, nonce, (int)seal) == 1;
  if (ok && !seal) ok = EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_AEAD_SET_TAG, 16, (void *)(data + length)) == 1;
  int n = 0;
  for (int64_t at = 0; ok && at < aad_length; at += 1 << 30) {
    int piece = (int)(aad_length - at < (1 << 30) ? aad_length - at : (1 << 30));
    ok = EVP_CipherUpdate(ctx, NULL, &n, aad + at, piece) == 1;
  }
  for (int64_t at = 0; ok && at < length; at += 1 << 30) {
    int piece = (int)(length - at < (1 << 30) ? length - at : (1 << 30));
    ok = EVP_CipherUpdate(ctx, out + at, &n, data + at, piece) == 1 && n == piece;
  }
  ok = ok && EVP_CipherFinal_ex(ctx, out + length, &n) == 1;
  if (ok && seal) ok = EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_AEAD_GET_TAG, 16, out + length) == 1;
  EVP_CIPHER_CTX_free(ctx);
  ERR_clear_error();
  return ok;
}

// An encrypted PEM key is refused rather than prompting for its password on the terminal.
static int fsh_key_no_password(char *buf, int size, int rw, void *u) {
  (void)buf; (void)size; (void)rw; (void)u;
  return -1;
}

// The signing kind of a key: Ed25519 (0), EC on P-256 (1), or -1 for any other.
static int fsh_key_kind(EVP_PKEY *k) {
  char group[32] = "";
  size_t n = 0;
  if (EVP_PKEY_is_a(k, "ED25519")) return 0;
  if (EVP_PKEY_is_a(k, "EC") && EVP_PKEY_get_utf8_string_param(k, OSSL_PKEY_PARAM_GROUP_NAME, group, sizeof group, &n) == 1 && strcmp(group, "prime256v1") == 0) return 1;
  return -1;
}

// A PEM private key, or a public one when not private, of either kind; NULL otherwise.
static EVP_PKEY *fsh_key_read(const uint8_t *pem, int64_t length, int private) {
  BIO *b = length >= 0 && length <= INT_MAX ? BIO_new_mem_buf(pem, (int)length) : NULL;
  if (b == NULL) return NULL;
  EVP_PKEY *k = private ? PEM_read_bio_PrivateKey(b, NULL, fsh_key_no_password, NULL) : PEM_read_bio_PUBKEY(b, NULL, fsh_key_no_password, NULL);
  BIO_free(b);
  if (k != NULL && fsh_key_kind(k) < 0) { EVP_PKEY_free(k); k = NULL; }
  return k;
}

// The key as PEM into out, PKCS #8 when private and SPKI otherwise: its length, or -1.
static int64_t fsh_key_pem(EVP_PKEY *k, int private, uint8_t *out, int64_t cap) {
  BIO *b = BIO_new(BIO_s_mem());
  int64_t made = -1;
  char *text = NULL;
  if (b != NULL && (private ? PEM_write_bio_PrivateKey(b, k, NULL, NULL, 0, NULL, NULL) : PEM_write_bio_PUBKEY(b, k)) == 1) {
    long n = BIO_get_mem_data(b, &text);
    if (n > 0 && n <= cap) { memcpy(out, text, (size_t)n); made = n; }
  }
  BIO_free(b);
  return made;
}

// The key's public part, x then y for P-256, then its private part when private, each 32 bytes
// as JWK writes them: 32 + 32 for Ed25519 and 64 + 32 for P-256. 1 when done.
static int fsh_key_raw(EVP_PKEY *k, int kind, int private, uint8_t *out) {
  size_t n = 32;
  if (kind == 0) return EVP_PKEY_get_raw_public_key(k, out, &n) == 1 && n == 32 && (!private || (EVP_PKEY_get_raw_private_key(k, out + 32, &n) == 1 && n == 32));
  BIGNUM *x = NULL, *y = NULL, *d = NULL;
  int ok = EVP_PKEY_get_bn_param(k, OSSL_PKEY_PARAM_EC_PUB_X, &x) == 1 && EVP_PKEY_get_bn_param(k, OSSL_PKEY_PARAM_EC_PUB_Y, &y) == 1
    && BN_bn2binpad(x, out, 32) == 32 && BN_bn2binpad(y, out + 32, 32) == 32
    && (!private || (EVP_PKEY_get_bn_param(k, OSSL_PKEY_PARAM_PRIV_KEY, &d) == 1 && BN_bn2binpad(d, out + 64, 32) == 32));
  BN_free(x); BN_free(y); BN_clear_free(d);
  return ok;
}

// A key from fsh_key_raw's layout, checked: a P-256 point on the curve, and a private key whose
// public part is the one given. NULL when it isn't.
static EVP_PKEY *fsh_key_from_raw(int kind, int private, const uint8_t *raw) {
  EVP_PKEY *k = NULL;
  if (kind == 0) {
    k = private ? EVP_PKEY_new_raw_private_key(EVP_PKEY_ED25519, NULL, raw + 32, 32) : EVP_PKEY_new_raw_public_key(EVP_PKEY_ED25519, NULL, raw, 32);
    uint8_t derived[32];
    size_t n = 32;
    if (k != NULL && private && (EVP_PKEY_get_raw_public_key(k, derived, &n) != 1 || CRYPTO_memcmp(derived, raw, 32) != 0)) { EVP_PKEY_free(k); k = NULL; }
    return k;
  }
  uint8_t point[65];
  point[0] = 4;
  memcpy(point + 1, raw, 64);
  OSSL_PARAM_BLD *bld = OSSL_PARAM_BLD_new();
  BIGNUM *d = private ? BN_bin2bn(raw + 64, 32, NULL) : NULL;
  OSSL_PARAM *params = NULL;
  if (bld != NULL && OSSL_PARAM_BLD_push_utf8_string(bld, OSSL_PKEY_PARAM_GROUP_NAME, "prime256v1", 0) == 1
    && OSSL_PARAM_BLD_push_octet_string(bld, OSSL_PKEY_PARAM_PUB_KEY, point, sizeof point) == 1
    && (!private || (d != NULL && OSSL_PARAM_BLD_push_BN(bld, OSSL_PKEY_PARAM_PRIV_KEY, d) == 1)))
    params = OSSL_PARAM_BLD_to_param(bld);
  EVP_PKEY_CTX *ctx = params != NULL ? EVP_PKEY_CTX_new_from_name(NULL, "EC", NULL) : NULL;
  if (ctx != NULL && EVP_PKEY_fromdata_init(ctx) == 1) EVP_PKEY_fromdata(ctx, &k, private ? EVP_PKEY_KEYPAIR : EVP_PKEY_PUBLIC_KEY, params);
  EVP_PKEY_CTX_free(ctx);
  ctx = k != NULL ? EVP_PKEY_CTX_new_from_pkey(NULL, k, NULL) : NULL;
  if (k != NULL && (ctx == NULL || (private ? EVP_PKEY_pairwise_check(ctx) : EVP_PKEY_public_check(ctx)) != 1)) { EVP_PKEY_free(k); k = NULL; }
  EVP_PKEY_CTX_free(ctx);
  OSSL_PARAM_free(params);
  OSSL_PARAM_BLD_free(bld);
  BN_clear_free(d);
  return k;
}

// std:crypto's signing keys, Ed25519 (kind 0) and ECDSA on P-256 (1), passed between calls as PEM:
// PKCS #8 for a private key, SPKI for a public one. By op, into out, which holds cap bytes:
// 0, a new private key of the kind as PEM; 1, the PEM key in, private when private, as PEM again,
// out[0] its kind; 2, a private PEM key's public key as PEM; 3, a PEM key's parts as fsh_key_raw
// lays them out; 4, the PEM key of the parts in. The length written, or -1 when in isn't a key of
// the kind asked for.
int64_t fsh_rt_crypto_key(int64_t op, int64_t kind, int64_t private, const uint8_t *in, int64_t length, uint8_t *out, int64_t cap) {
  EVP_PKEY *k = NULL;
  int64_t made = -1;
  if (op == 0) k = kind == 0 ? EVP_PKEY_Q_keygen(NULL, NULL, "ED25519") : EVP_PKEY_Q_keygen(NULL, NULL, "EC", "P-256");
  else if (op == 4) k = length == (kind == 0 ? 32 : 64) + (private ? 32 : 0) ? fsh_key_from_raw((int)kind, (int)private, in) : NULL;
  else k = fsh_key_read(in, length, op == 2 ? 1 : (int)private);
  if (k != NULL) {
    int found = fsh_key_kind(k);
    if (op == 1 && cap > 1) {
      made = fsh_key_pem(k, (int)private, out + 1, cap - 1);
      if (made >= 0) { out[0] = (uint8_t)found; made++; }
    } else if (op == 3) {
      int size = (found == 0 ? 32 : 64) + (private ? 32 : 0);
      if (found == kind && size <= cap && fsh_key_raw(k, found, (int)private, out)) made = size;
    } else made = fsh_key_pem(k, op == 0 || (op == 4 && private), out, cap);
  }
  EVP_PKEY_free(k);
  ERR_clear_error();
  return made;
}

// Signs data with a PEM private key into out, which holds 80 bytes: Ed25519's 64-byte signature,
// or ECDSA's over SHA-256 as DER, at most 72. Its length, or -1.
int64_t fsh_rt_crypto_key_sign(const uint8_t *pem, int64_t pem_length, const uint8_t *data, int64_t length, uint8_t *out) {
  EVP_PKEY *k = fsh_key_read(pem, pem_length, 1);
  EVP_MD_CTX *ctx = EVP_MD_CTX_new();
  size_t n = 80;
  int64_t made = -1;
  if (k != NULL && ctx != NULL && EVP_DigestSignInit(ctx, NULL, fsh_key_kind(k) == 0 ? NULL : EVP_sha256(), NULL, k) == 1 && EVP_DigestSign(ctx, out, &n, data, (size_t)length) == 1) made = (int64_t)n;
  EVP_MD_CTX_free(ctx);
  EVP_PKEY_free(k);
  ERR_clear_error();
  return made;
}

// Whether sig is data's signature under a PEM public key, as fsh_rt_crypto_key_sign makes them:
// 1 when it is, 0 when it isn't, -1 when the key can't be read.
int64_t fsh_rt_crypto_key_verify(const uint8_t *pem, int64_t pem_length, const uint8_t *data, int64_t length, const uint8_t *sig, int64_t sig_length) {
  EVP_PKEY *k = fsh_key_read(pem, pem_length, 0);
  if (k == NULL) { ERR_clear_error(); return -1; }
  EVP_MD_CTX *ctx = EVP_MD_CTX_new();
  int64_t ok = ctx != NULL && EVP_DigestVerifyInit(ctx, NULL, fsh_key_kind(k) == 0 ? NULL : EVP_sha256(), NULL, k) == 1 && EVP_DigestVerify(ctx, sig, (size_t)sig_length, data, (size_t)length) == 1;
  EVP_MD_CTX_free(ctx);
  EVP_PKEY_free(k);
  ERR_clear_error();
  return ok;
}

// Why the crypto calls can't work: nothing, with OpenSSL linked.
const char *fsh_rt_crypto_missing(void) {
  return "";
}

// Variable-length byte buffer transferred from C to Fish via a two-step call: the operation
// returns a handle and writes its length into *out_len (negative on error), then
// fsh_rt_tls_buf_take copies the bytes into a Fish-owned array and frees the C buffer.
typedef struct {
  uint8_t *data;
  int64_t length;
} fsh_tls_buf;

static fsh_tls_buf *fsh_tls_buf_make(const void *src, int64_t len) {
  fsh_tls_buf *b = (fsh_tls_buf *)malloc(sizeof(fsh_tls_buf));
  if (!b) {
    fputs("out of memory\n", stderr);
    exit(101);
  }
  b->data = NULL;
  b->length = 0;
  if (src && len > 0) {
    b->data = (uint8_t *)malloc((size_t)len);
    if (!b->data) {
      free(b);
      fputs("out of memory\n", stderr);
      exit(101);
    }
    memcpy(b->data, src, (size_t)len);
    b->length = len;
  }
  return b;
}

static fsh_tls_buf *fsh_tls_buf_err(const char *msg, int64_t *out_len) {
  size_t n = strlen(msg);
  *out_len = -(int64_t)n;
  return fsh_tls_buf_make(msg, (int64_t)n);
}

static fsh_tls_buf *fsh_tls_buf_from_bio(BIO *bio, int64_t *out_len) {
  if (!bio) {
    *out_len = 0;
    return fsh_tls_buf_make(NULL, 0);
  }
  char *ptr = NULL;
  long n = BIO_get_mem_data(bio, &ptr);
  if (n <= 0 || !ptr) {
    *out_len = 0;
    return fsh_tls_buf_make(NULL, 0);
  }
  *out_len = (int64_t)n;
  return fsh_tls_buf_make(ptr, (int64_t)n);
}

void fsh_rt_tls_buf_take(void *handle, uint8_t *out) {
  fsh_tls_buf *b = (fsh_tls_buf *)handle;
  if (!b) return;
  if (out && b->data && b->length > 0) memcpy(out, b->data, (size_t)b->length);
  free(b->data);
  free(b);
}

static X509 *fsh_tls_parse_x509(const uint8_t *data, int64_t len) {
  if (!data || len <= 0 || len > INT_MAX) return NULL;
  BIO *bio = BIO_new_mem_buf(data, (int)len);
  if (!bio) return NULL;
  X509 *cert = PEM_read_bio_X509(bio, NULL, fsh_key_no_password, NULL);
  BIO_free(bio);
  if (cert) return cert;
  ERR_clear_error();
  const unsigned char *p = (const unsigned char *)data;
  cert = d2i_X509(NULL, &p, (long)len);
  if (!cert) ERR_clear_error();
  return cert;
}

static void fsh_tls_x509_digest_hex(BIO *out, const X509 *cert, const EVP_MD *md) {
  unsigned char buf[EVP_MAX_MD_SIZE];
  unsigned int len = 0;
  if (X509_digest(cert, md, buf, &len)) {
    for (unsigned int i = 0; i < len; i++) {
      BIO_printf(out, i == 0 ? "%02X" : ":%02X", buf[i]);
    }
  }
}

static void fsh_tls_write_san_value(BIO *out, const char *val, long len) {
  int needs_quote = 0;
  for (long i = 0; i < len; i++) {
    unsigned char ch = (unsigned char)val[i];
    if (ch == ',' || ch == '"' || ch == '\\' || ch < 0x20 || ch >= 0x7f) {
      needs_quote = 1;
      break;
    }
  }
  if (!needs_quote && len > 0 && (val[0] == ' ' || val[len - 1] == ' ')) {
    needs_quote = 1;
  }
  if (!needs_quote) {
    if (len > 0) BIO_write(out, val, (int)len);
    return;
  }
  BIO_write(out, "\"", 1);
  for (long i = 0; i < len; i++) {
    unsigned char ch = (unsigned char)val[i];
    if (ch == '"') BIO_write(out, "\\\"", 2);
    else if (ch == '\\') BIO_write(out, "\\\\", 2);
    else if (ch == '\n') BIO_write(out, "\\n", 2);
    else if (ch == '\r') BIO_write(out, "\\r", 2);
    else if (ch == '\t') BIO_write(out, "\\t", 2);
    else if (ch < 0x20) BIO_printf(out, "\\u%04x", (unsigned int)ch);
    else BIO_write(out, &val[i], 1);
  }
  BIO_write(out, "\"", 1);
}

static void fsh_tls_x509_san(BIO *out, const X509 *cert) {
  GENERAL_NAMES *sans = (GENERAL_NAMES *)X509_get_ext_d2i(cert, NID_subject_alt_name, NULL, NULL);
  if (!sans) return;
  int count = sk_GENERAL_NAME_num(sans);
  BIO *tmp = BIO_new(BIO_s_mem());
  if (tmp) {
    for (int i = 0; i < count; i++) {
      GENERAL_NAME *gn = sk_GENERAL_NAME_value(sans, i);
      if (!gn) continue;
      if (i > 0) BIO_write(out, ", ", 2);
      (void)BIO_reset(tmp);
      GENERAL_NAME_print(tmp, gn);
      char *text = NULL;
      long n = BIO_get_mem_data(tmp, &text);
      if (!text || n <= 0) continue;
      long colon = -1;
      for (long j = 0; j < n; j++) {
        if (text[j] == ':') { colon = j; break; }
      }
      if (colon > 0) {
        BIO_write(out, text, (int)(colon + 1));
        fsh_tls_write_san_value(out, text + colon + 1, n - (colon + 1));
      } else {
        fsh_tls_write_san_value(out, text, n);
      }
    }
    BIO_free(tmp);
  }
  GENERAL_NAMES_free(sans);
}

// Parses a PEM or DER X.509 certificate and returns 13 fields separated by \001:
// subject, issuer, subjectAltName, validFrom, validTo, serialNumber, fingerprint (SHA-1),
// fingerprint256 (SHA-256), fingerprint512 (SHA-512), ca ("1"/"0"), pem, publicKeyPem, rawHex.
void *fsh_rt_tls_x509_parse(const uint8_t *data, int64_t len, int64_t *out_len) {
  *out_len = 0;
  X509 *cert = fsh_tls_parse_x509(data, len);
  if (!cert) return fsh_tls_buf_err("invalid X.509 certificate", out_len);
  BIO *out = BIO_new(BIO_s_mem());
  if (!out) {
    X509_free(cert);
    ERR_clear_error();
    return fsh_tls_buf_err("out of memory", out_len);
  }
  fsh_tls_name(out, (X509_NAME *)X509_get_subject_name(cert));
  BIO_write(out, "\001", 1);
  fsh_tls_name(out, (X509_NAME *)X509_get_issuer_name(cert));
  BIO_write(out, "\001", 1);
  fsh_tls_x509_san(out, cert);
  BIO_write(out, "\001", 1);
  ASN1_TIME_print(out, X509_get0_notBefore(cert));
  BIO_write(out, "\001", 1);
  ASN1_TIME_print(out, X509_get0_notAfter(cert));
  BIO_write(out, "\001", 1);
  const ASN1_INTEGER *serial = X509_get0_serialNumber(cert);
  BIGNUM *bn = serial ? ASN1_INTEGER_to_BN(serial, NULL) : NULL;
  if (bn) {
    char *hex = BN_bn2hex(bn);
    if (hex) {
      BIO_puts(out, hex);
      OPENSSL_free(hex);
    }
    BN_free(bn);
  }
  BIO_write(out, "\001", 1);
  fsh_tls_x509_digest_hex(out, cert, EVP_sha1());
  BIO_write(out, "\001", 1);
  fsh_tls_x509_digest_hex(out, cert, EVP_sha256());
  BIO_write(out, "\001", 1);
  fsh_tls_x509_digest_hex(out, cert, EVP_sha512());
  BIO_write(out, "\001", 1);
  int is_ca = X509_check_ca(cert) == 1;
  BIO_write(out, is_ca ? "1" : "0", 1);
  BIO_write(out, "\001", 1);
  PEM_write_bio_X509(out, cert);
  BIO_write(out, "\001", 1);
  EVP_PKEY *pkey = X509_get_pubkey(cert);
  if (pkey) {
    PEM_write_bio_PUBKEY(out, pkey);
    EVP_PKEY_free(pkey);
  }
  BIO_write(out, "\001", 1);
  unsigned char *der = NULL;
  int der_len = i2d_X509(cert, &der);
  if (der_len > 0 && der) {
    static const char hex[] = "0123456789abcdef";
    for (int i = 0; i < der_len; i++) {
      char pair[2] = { hex[(der[i] >> 4) & 0xf], hex[der[i] & 0xf] };
      BIO_write(out, pair, 2);
    }
    OPENSSL_free(der);
  }
  fsh_tls_buf *buf = fsh_tls_buf_from_bio(out, out_len);
  BIO_free(out);
  X509_free(cert);
  ERR_clear_error();
  return buf;
}

// X.509 checks on a DER-encoded certificate:
// op 0: checkHost(name), op 1: checkIP(ip), op 2: checkEmail(email),
// op 3: checkIssued(otherDer), op 4: verify(publicKeyPemOrDer).
// Returns 1 on match/valid, 0 on mismatch/invalid, -1 on parse error.
int64_t fsh_rt_tls_x509_check(int64_t op, const uint8_t *der, int64_t der_len, const uint8_t *arg, int64_t arg_len) {
  if (!der || der_len <= 0 || der_len > INT_MAX) return -1;
  const unsigned char *p = (const unsigned char *)der;
  X509 *cert = d2i_X509(NULL, &p, (long)der_len);
  if (!cert) {
    ERR_clear_error();
    return -1;
  }
  int64_t result = 0;
  if (op == 0) {
    if (arg && arg_len > 0 && arg_len <= INT_MAX && memchr(arg, 0, (size_t)arg_len) == NULL) {
      unsigned int flags = X509_CHECK_FLAG_NO_PARTIAL_WILDCARDS | X509_CHECK_FLAG_SINGLE_LABEL_SUBDOMAINS;
      result = X509_check_host(cert, (const char *)arg, (size_t)arg_len, flags, NULL) == 1 ? 1 : 0;
    }
  } else if (op == 1) {
    if (arg && arg_len > 0 && arg_len < 128 && memchr(arg, 0, (size_t)arg_len) == NULL) {
      char ip[128];
      memcpy(ip, arg, (size_t)arg_len);
      ip[arg_len] = '\0';
      result = X509_check_ip_asc(cert, ip, 0) == 1 ? 1 : 0;
    }
  } else if (op == 2) {
    if (arg && arg_len > 0 && arg_len <= INT_MAX && memchr(arg, 0, (size_t)arg_len) == NULL) {
      result = X509_check_email(cert, (const char *)arg, (size_t)arg_len, 0) == 1 ? 1 : 0;
    }
  } else if (op == 3) {
    if (arg && arg_len > 0 && arg_len <= INT_MAX) {
      const unsigned char *q = (const unsigned char *)arg;
      X509 *issuer = d2i_X509(NULL, &q, (long)arg_len);
      if (issuer) {
        result = X509_check_issued(issuer, cert) == X509_V_OK ? 1 : 0;
        X509_free(issuer);
      }
    }
  } else if (op == 4) {
    if (arg && arg_len > 0 && arg_len <= INT_MAX) {
      EVP_PKEY *pkey = NULL;
      BIO *bio = BIO_new_mem_buf(arg, (int)arg_len);
      if (bio) {
        pkey = PEM_read_bio_PUBKEY(bio, NULL, fsh_key_no_password, NULL);
        if (!pkey) {
          ERR_clear_error();
          (void)BIO_reset(bio);
          X509 *holder = PEM_read_bio_X509(bio, NULL, fsh_key_no_password, NULL);
          if (holder) {
            pkey = X509_get_pubkey(holder);
            X509_free(holder);
          }
        }
        BIO_free(bio);
      }
      if (!pkey) {
        ERR_clear_error();
        const unsigned char *q = (const unsigned char *)arg;
        pkey = d2i_PUBKEY(NULL, &q, (long)arg_len);
      }
      if (pkey) {
        result = X509_verify(cert, pkey) == 1 ? 1 : 0;
        EVP_PKEY_free(pkey);
      }
    }
  }
  X509_free(cert);
  ERR_clear_error();
  return result;
}

// Returns OpenSSL's TLS cipher suite names in lowercase, newline-separated.
void *fsh_rt_tls_ciphers(int64_t *out_len) {
  *out_len = 0;
  SSL_CTX *ctx = SSL_CTX_new(TLS_method());
  if (!ctx) {
    ERR_clear_error();
    return fsh_tls_buf_make(NULL, 0);
  }
  SSL *ssl = SSL_new(ctx);
  if (!ssl) {
    SSL_CTX_free(ctx);
    ERR_clear_error();
    return fsh_tls_buf_make(NULL, 0);
  }
  BIO *out = BIO_new(BIO_s_mem());
  STACK_OF(SSL_CIPHER) *ciphers = SSL_get_ciphers(ssl);
  int count = ciphers ? sk_SSL_CIPHER_num(ciphers) : 0;
  int written = 0;
  for (int i = 0; out && i < count; i++) {
    const SSL_CIPHER *c = sk_SSL_CIPHER_value(ciphers, i);
    const char *name = c ? SSL_CIPHER_get_name(c) : NULL;
    if (!name) continue;
    if (written > 0) BIO_write(out, "\n", 1);
    for (const char *p = name; *p; p++) {
      char ch = (*p >= 'A' && *p <= 'Z') ? (char)(*p + ('a' - 'A')) : *p;
      BIO_write(out, &ch, 1);
    }
    written++;
  }
  fsh_tls_buf *buf = fsh_tls_buf_from_bio(out, out_len);
  BIO_free(out);
  SSL_free(ssl);
  SSL_CTX_free(ctx);
  ERR_clear_error();
  return buf;
}

static int fsh_tls_read_bundle(BIO *out, const char *path, int *count) {
  if (!path || !path[0]) return 0;
  BIO *in = BIO_new_file(path, "r");
  if (!in) {
    ERR_clear_error();
    return 0;
  }
  int found = 0;
  X509 *cert = NULL;
  while ((cert = PEM_read_bio_X509(in, NULL, fsh_key_no_password, NULL)) != NULL) {
    if (*count > 0) BIO_write(out, "\001", 1);
    if (PEM_write_bio_X509(out, cert) == 1) {
      (*count)++;
      found++;
    }
    X509_free(cert);
  }
  BIO_free(in);
  ERR_clear_error();
  return found;
}

// Reads trusted system root CA PEM certificates from OpenSSL's default verify store or standard
// platform CA bundles, separated by \001.
void *fsh_rt_tls_root_certs(int64_t *out_len) {
  *out_len = 0;
  BIO *out = BIO_new(BIO_s_mem());
  if (!out) return fsh_tls_buf_make(NULL, 0);
  int count = 0;
  const char *env_name = X509_get_default_cert_file_env();
  const char *env_file = env_name ? getenv(env_name) : NULL;
  if (env_file && env_file[0]) fsh_tls_read_bundle(out, env_file, &count);
  if (count == 0) fsh_tls_read_bundle(out, X509_get_default_cert_file(), &count);
  if (count == 0) {
    static const char *fallbacks[] = {
      "/etc/ssl/cert.pem",
      "/etc/ssl/certs/ca-certificates.crt",
      "/etc/pki/tls/certs/ca-bundle.crt",
      "/etc/ssl/ca-bundle.pem",
      NULL
    };
    for (int i = 0; fallbacks[i] && count == 0; i++) {
      fsh_tls_read_bundle(out, fallbacks[i], &count);
    }
  }
  fsh_tls_buf *buf = fsh_tls_buf_from_bio(out, out_len);
  BIO_free(out);
  ERR_clear_error();
  return buf;
}

typedef struct {
  const uint8_t *pass;
  int64_t len;
} fsh_tls_passphrase;

static int fsh_tls_pass_cb(char *buf, int size, int rw, void *u) {
  (void)rw;
  fsh_tls_passphrase *p = (fsh_tls_passphrase *)u;
  if (!p || !p->pass || p->len <= 0 || p->len > size) return -1;
  memcpy(buf, p->pass, (size_t)p->len);
  return (int)p->len;
}

static int fsh_tls_proto_version(int64_t code) {
  switch (code) {
    case 1: return TLS1_VERSION;
    case 2: return TLS1_1_VERSION;
    case 3: return TLS1_2_VERSION;
    case 4: return TLS1_3_VERSION;
    default: return 0;
  }
}

// Validates createSecureContext options against a temporary OpenSSL SSL_CTX.
// Returns an empty buffer on success, or an error message (negative *out_len) on failure.
void *fsh_rt_tls_validate_context(
    const uint8_t *cert, int64_t cert_len,
    const uint8_t *key, int64_t key_len,
    const uint8_t *ca, int64_t ca_len,
    const uint8_t *passphrase, int64_t pass_len,
    const uint8_t *ciphers, int64_t ciphers_len,
    int64_t min_ver, int64_t max_ver,
    int64_t *out_len) {
  *out_len = 0;
  SSL_CTX *ctx = SSL_CTX_new(TLS_method());
  if (!ctx) {
    ERR_clear_error();
    return fsh_tls_buf_err("failed to create OpenSSL SSL_CTX", out_len);
  }
  const char *why = NULL;
  int min_v = fsh_tls_proto_version(min_ver);
  int max_v = fsh_tls_proto_version(max_ver);
  if (min_v && !SSL_CTX_set_min_proto_version(ctx, min_v)) why = "invalid minVersion";
  if (!why && max_v && !SSL_CTX_set_max_proto_version(ctx, max_v)) why = "invalid maxVersion";
  if (!why && ca && ca_len > 0) {
    if (ca_len > INT_MAX) why = "invalid ca certificate";
    else {
      int trusted = 0;
      BIO *bio = BIO_new_mem_buf(ca, (int)ca_len);
      if (bio) {
        X509 *one = NULL;
        while ((one = PEM_read_bio_X509(bio, NULL, fsh_key_no_password, NULL)) != NULL) {
          X509_STORE_add_cert(SSL_CTX_get_cert_store(ctx), one);
          X509_free(one);
          trusted++;
        }
        BIO_free(bio);
      }
      ERR_clear_error();
      if (trusted == 0) {
        const unsigned char *p = (const unsigned char *)ca;
        X509 *der = d2i_X509(NULL, &p, (long)ca_len);
        if (der) {
          X509_STORE_add_cert(SSL_CTX_get_cert_store(ctx), der);
          X509_free(der);
          trusted = 1;
        }
      }
      if (trusted == 0) why = "invalid ca certificate";
    }
  }
  if (!why && cert && cert_len > 0) {
    if (cert_len > INT_MAX) why = "invalid certificate";
    else {
      int ok = 0;
      BIO *bio = BIO_new_mem_buf(cert, (int)cert_len);
      if (bio) {
        X509 *leaf = PEM_read_bio_X509(bio, NULL, fsh_key_no_password, NULL);
        if (leaf) {
          ok = SSL_CTX_use_certificate(ctx, leaf) == 1;
          X509_free(leaf);
          X509 *more = NULL;
          while (ok && (more = PEM_read_bio_X509(bio, NULL, fsh_key_no_password, NULL)) != NULL) {
            if (!SSL_CTX_add_extra_chain_cert(ctx, more)) {
              X509_free(more);
              ok = 0;
            }
          }
        }
        BIO_free(bio);
      }
      ERR_clear_error();
      if (!ok) {
        const unsigned char *p = (const unsigned char *)cert;
        X509 *der = d2i_X509(NULL, &p, (long)cert_len);
        if (der) {
          ok = SSL_CTX_use_certificate(ctx, der) == 1;
          X509_free(der);
        }
      }
      if (!ok) why = "invalid certificate";
    }
  }
  if (!why && key && key_len > 0) {
    if (key_len > INT_MAX) why = "invalid private key";
    else {
      EVP_PKEY *pkey = NULL;
      fsh_tls_passphrase pp = { passphrase, pass_len };
      BIO *bio = BIO_new_mem_buf(key, (int)key_len);
      if (bio) {
        pkey = PEM_read_bio_PrivateKey(
          bio, NULL, pass_len > 0 ? fsh_tls_pass_cb : fsh_key_no_password, &pp);
        BIO_free(bio);
      }
      ERR_clear_error();
      if (!pkey) {
        const unsigned char *p = (const unsigned char *)key;
        pkey = d2i_AutoPrivateKey(NULL, &p, (long)key_len);
      }
      if (!pkey) {
        why = "invalid private key";
      } else {
        int ok = SSL_CTX_use_PrivateKey(ctx, pkey) == 1;
        EVP_PKEY_free(pkey);
        if (!ok) {
          why = (cert && cert_len > 0)
            ? "private key does not match certificate"
            : "invalid private key";
        } else if (cert && cert_len > 0 && !SSL_CTX_check_private_key(ctx)) {
          why = "private key does not match certificate";
        }
      }
    }
  }
  if (!why && ciphers && ciphers_len > 0) {
    if (ciphers_len > 4095 || memchr(ciphers, 0, (size_t)ciphers_len) != NULL) why = "invalid cipher list";
    else {
      char cbuf[4096];
      memcpy(cbuf, ciphers, (size_t)ciphers_len);
      cbuf[ciphers_len] = '\0';
      int ok = SSL_CTX_set_cipher_list(ctx, cbuf) == 1;
      if (!ok) {
        ERR_clear_error();
        ok = SSL_CTX_set_ciphersuites(ctx, cbuf) == 1;
      }
      if (!ok) why = "invalid cipher list";
    }
  }
  SSL_CTX_free(ctx);
  ERR_clear_error();
  if (why) return fsh_tls_buf_err(why, out_len);
  return fsh_tls_buf_make(NULL, 0);
}
