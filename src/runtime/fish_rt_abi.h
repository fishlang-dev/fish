/*
 * Consolidated C runtime ABI prototypes for `fishc bind c`.
 * Grouped by runtime unit markers matching `src/runtime_units.fsh`.
 * As each runtime unit moves to Fish, its section shrinks or is excluded.
 * Callback-taking hooks (`fsh_rt_panic_hook`, `fsh_rt_rc_watch`) stay in std
 * directly because `fishc bind c` does not cross function-pointer parameters.
 */
#ifndef FSH_RT_ABI_H
#define FSH_RT_ABI_H

#include <stdint.h>

/* unit: prelude */
void fsh_rt_black_box(void *at);

/* unit: profile */
const void *fsh_rt_pprof_heap(int64_t *length);
void fsh_rt_pprof_take(const void *b, uint8_t *out);
int64_t fsh_rt_stack_depth(void);
int64_t fsh_rt_stack_depth_from(const char *skip);
void fsh_rt_stack_fill(uint64_t *out, int64_t count);
void fsh_rt_stack_fill_from(const char *skip, uint64_t *out, int64_t count);
int64_t fsh_rt_stack_limit_get(void);
void fsh_rt_stack_limit_set(int64_t limit);
int64_t fsh_rt_stack_text(const uint64_t *frames, int64_t count, char *out, int64_t room);
const char *fsh_rt_unwinding(void);

/* unit: collections */
void fsh_rt_bytes_append(void *a, const uint8_t *from, int64_t count);
void fsh_rt_bytes_copy(void *to, const void *from, int64_t count);

/* unit: sim_fs */
void fsh_rt_sim_fs_reset(void);
void fsh_rt_sim_fs_reset_faults(void);
void fsh_rt_sim_fs_set_faults(int32_t disk_full, int64_t disk_limit, double io_error_rate, double partial_write_rate, int64_t slow_fsync_min_ms, int64_t slow_fsync_max_ms);

/* unit: numbers */
void fsh_rt_json_exact(void);

/* unit: json */
void fsh_rt_json_collect_begin(int64_t limit);
void fsh_rt_json_collect_clear(void);
int64_t fsh_rt_json_collect_count(void);
const char *fsh_rt_json_collect_expected(int64_t i);
const char *fsh_rt_json_collect_message(int64_t i);
const char *fsh_rt_json_collect_path(int64_t i);
int32_t fsh_rt_json_collect_truncated(void);
const char *fsh_rt_os_arch(void);
const char *fsh_rt_os_cpu_model(int64_t *speed);
int64_t fsh_rt_os_cpu_times(int64_t *times, int64_t max);
const char *fsh_rt_os_homedir(void);
const char *fsh_rt_os_hostname(void);
int64_t fsh_rt_os_memory(int64_t free);
const char *fsh_rt_os_platform(void);
const char *fsh_rt_os_tmpdir(void);
const char *fsh_rt_os_uname(int64_t field);
double fsh_rt_os_uptime(void);
const char *fsh_rt_os_user(int64_t field, int64_t *ids);

/* unit: process */
const char *fsh_rt_arg(int64_t i);
int64_t fsh_rt_argc(void);
int64_t fsh_rt_chdir(const char *path);
int64_t fsh_rt_crc32(int64_t crc, const uint8_t *data, int64_t length);
const char *fsh_rt_cwd(void);
const char *fsh_rt_env_at(int64_t i);
int64_t fsh_rt_env_count(void);
void fsh_rt_exit(int64_t code);
int32_t fsh_rt_exit_code(void);
int64_t fsh_rt_exit_code_is_set(void);
void fsh_rt_exit_code_set(int64_t set, int64_t code);
int64_t fsh_rt_get_rlimit(int64_t resource, int64_t *out);
const char *fsh_rt_getenv(const char *name);
int64_t fsh_rt_hrtime(void);
int64_t fsh_rt_isatty(int64_t fd);
void fsh_rt_memory_usage(int64_t *out);
double fsh_rt_metrics_cpu_seconds(void);
int64_t fsh_rt_metrics_max_fds(void);
int64_t fsh_rt_metrics_open_fds(void);
int64_t fsh_rt_metrics_resident_memory_bytes(void);
double fsh_rt_metrics_start_time_seconds(void);
double fsh_rt_performance_now(void);
double fsh_rt_performance_time_origin(void);
int64_t fsh_rt_ppid(void);
void fsh_rt_random_fill(uint8_t *at, int64_t count);
void fsh_rt_resource_usage(int64_t *out);
int64_t fsh_rt_set_rlimit(int64_t resource, int64_t soft, int64_t hard);
int64_t fsh_rt_setenv(const char *name, const char *value);
void fsh_rt_sha(int64_t which, const uint8_t *data, int64_t length, uint8_t *out);
void fsh_rt_sha_end(const uint8_t *state, uint8_t *out);
void fsh_rt_sha_feed(uint8_t *state, const uint8_t *data, int64_t length);
void fsh_rt_sha_start(int64_t which, uint8_t *state);
int32_t fsh_rt_stack_short(void);
void fsh_rt_stdin_fill(int64_t reads);
int64_t fsh_rt_stdin_skip(int64_t n, int64_t taken);
int64_t fsh_rt_stdin_take(uint8_t *at, int64_t cap, int64_t whole, int32_t wait);
void fsh_rt_tty_restore(void);
int64_t fsh_rt_tty_set(int64_t mode);
int64_t fsh_rt_tty_size(int64_t fd, int64_t *cols, int64_t *rows);
int64_t fsh_rt_unix_nanos(void);
int64_t fsh_rt_unsetenv(const char *name);
int64_t fsh_rt_utc_offset(int64_t at);
int64_t fsh_rt_xxhash32(int64_t seed64, const uint8_t *p, int64_t length);
uint64_t fsh_rt_xxhash64(uint64_t seed, const uint8_t *p, int64_t length);

/* unit: tasks */
int64_t fsh_rt_context_enter(void);
int64_t fsh_rt_context_get(void);
void fsh_rt_context_leave(int64_t saved);
int32_t fsh_rt_context_live(int64_t id);
int64_t fsh_rt_context_parent(int64_t id);
void fsh_rt_eld_disable(void);
int64_t fsh_rt_eld_drain(int64_t *cursor, int64_t *out, int64_t cap);
int64_t fsh_rt_eld_enable(int64_t resolution_ns);
int64_t fsh_rt_eld_now_ns(void);
int64_t fsh_rt_eld_seq(void);
int64_t fsh_rt_log_get(void);
void fsh_rt_log_set(int64_t request);
int64_t fsh_rt_metrics_busy_workers(void);
int64_t fsh_rt_metrics_live_tasks(void);
int64_t fsh_rt_metrics_total_workers(void);
void fsh_rt_prompt_write(const char *bytes, int64_t length);
int64_t fsh_rt_started(void);
void fsh_rt_status_set(const char *bytes, int64_t length);
void fsh_rt_stream_write(int32_t stream, const char *bytes, int64_t length);
int32_t fsh_rt_timeout_has_ref(int64_t id);
void fsh_rt_timeout_ref(int64_t id);
void fsh_rt_timeout_unref(int64_t id);
const char *fsh_rt_trace_env(const char *name);
void fsh_rt_trace_get(int64_t *out);
void fsh_rt_trace_ids(int64_t *out, int64_t count);
void fsh_rt_trace_set(const int64_t *words);

/* unit: signals */
void fsh_rt_budget_answer(int64_t b);
int64_t fsh_rt_budget_answered(int64_t b);
void fsh_rt_budget_cost(int64_t b, int64_t *out);
int64_t fsh_rt_budget_current(void);
void fsh_rt_budget_enter(int64_t b);
int64_t fsh_rt_budget_new(int64_t max_bytes, int64_t max_tasks, int64_t max_cpu_ms);
int64_t fsh_rt_budget_over(int64_t b);
void fsh_rt_budget_release(int64_t b);
int64_t fsh_rt_signal_count(int64_t n);
int64_t fsh_rt_signal_listen(int64_t n);

/* unit: reactor */
int64_t fsh_rt_kill(int64_t pid, int64_t sig);

/* unit: fs */
void fsh_rt_errno_keep(void);
const char *fsh_rt_errno_name(int64_t index);
int64_t fsh_rt_errno_number(int64_t index);
void fsh_rt_errno_words(int64_t number, char *code, int64_t code_size, char *text, int64_t text_size);
void fsh_rt_fd_append(int64_t fd, int64_t position, int64_t count, void *a);
int64_t fsh_rt_fd_begin(void **f);
int64_t fsh_rt_fd_call(int64_t which, int64_t fd, int64_t value);
void fsh_rt_fd_end(void **f);
int64_t fsh_rt_fd_flags(const char *s);
void *fsh_rt_fd_hold(int64_t fd);
int64_t fsh_rt_fd_low(int64_t fd);
int64_t fsh_rt_fd_move(void **f, int64_t by, int64_t from);
int64_t fsh_rt_fd_of(void **f);
int64_t fsh_rt_fd_open(const char *path, int64_t flags, int64_t mode);
int64_t fsh_rt_fd_open_flag(int64_t which);
int64_t fsh_rt_fd_open_static(const char *root, const char *rel, const char *index, int64_t *out, double *times, int32_t *used_index);
int64_t fsh_rt_fd_read(int64_t fd, uint8_t *at, int64_t length, int64_t position);
int32_t fsh_rt_fd_seekable(int64_t fd);
int64_t fsh_rt_fd_stat(int64_t fd, int64_t *out, double *times);
int64_t fsh_rt_fd_take(void **f);
int64_t fsh_rt_fd_write(int64_t fd, const uint8_t *at, int64_t length, int64_t position);
int64_t fsh_rt_last_error(char *code, int64_t code_size, char *text, int64_t text_size);
int64_t fsh_rt_mmap_map(int64_t fd, int64_t length);
void fsh_rt_mmap_unmap(int64_t at, int64_t length);
int64_t fsh_rt_panic_test_write(const char *root, const char *name, const uint8_t *text, int64_t length);
int64_t fsh_rt_path_stat(const char *path, int64_t follow, int64_t *out, double *times);
const char *fsh_rt_signal_name(int64_t number);
void fsh_rt_watch_close(int64_t handle);
void fsh_rt_watch_hold(int64_t handle);
int64_t fsh_rt_watch_open(const char *path, int64_t recursive);
int64_t fsh_rt_watch_wait(int64_t handle, uint8_t *out, int64_t size);

/* unit: child */
void fsh_rt_sim_advance(int64_t ms);
int32_t fsh_rt_sim_enabled(void);
void fsh_rt_sim_heal(const char *a, const char *b);
int64_t fsh_rt_sim_now(void);
void fsh_rt_sim_partition(const char *a, const char *b);
void fsh_rt_sim_reset_faults(void);
uint64_t fsh_rt_sim_seed(void);
void fsh_rt_sim_set_delay(int64_t min_ms, int64_t max_ms);
void fsh_rt_sim_set_drop_rate(double rate);
void fsh_rt_spawn_release(int64_t handle);
int64_t fsh_rt_spawn_stdin(int64_t handle);
int64_t fsh_rt_spawn_write(int64_t fd, const uint8_t *data, int64_t length);

/* unit: pty */
void fsh_rt_pty_close(int64_t handle);
int64_t fsh_rt_pty_kill(int64_t handle, int64_t sig);
int64_t fsh_rt_pty_open(const char *command, const char *args_buf, int64_t args_len, int64_t argc, const char *cwd, const char *env_buf, int64_t env_len, int64_t envc, int32_t use_env, int64_t cols, int64_t rows, void *read_ch_slot, void *write_ch_slot, int64_t *out_pid, char *err_buf, int64_t err_cap);
int64_t fsh_rt_pty_read(int64_t handle, uint8_t *buf, int64_t cap);
void fsh_rt_pty_release(int64_t handle);
int64_t fsh_rt_pty_resize(int64_t handle, int64_t cols, int64_t rows);
int32_t fsh_rt_pty_try_wait(int64_t handle, int64_t *out_code, int64_t *out_signal);
int64_t fsh_rt_pty_write(int64_t handle, const uint8_t *data, int64_t len);

/* unit: net */
int64_t fsh_rt_dns_lookup(const char *host, int64_t family, char *out, int64_t size);
void fsh_rt_restart_ready(void);
int64_t fsh_rt_restart_spawn(int64_t port);
int64_t fsh_rt_restart_wait(int64_t fd, int64_t ms);
int64_t fsh_rt_sd_notify(const char *state);
int32_t fsh_rt_tcp_reuse_port(void);
int32_t fsh_rt_unix_inode(const char *path, int64_t *out);
void fsh_rt_unix_unlink_inode(const char *path, int64_t dev, int64_t ino);

/* unit: inspector */
const void *fsh_rt_pprof_cpu(const void *m, int64_t *length);
void *fsh_rt_pprof_cpu_mark(void);
void fsh_rt_tasks_free(char *p);
char *fsh_rt_tasks_json(void);
char *fsh_rt_tasks_table(void);

/* unit: start */
int64_t fsh_rt_os_parallelism(void);
int64_t fsh_rt_set_user(const char *name, int64_t *call);
int64_t fsh_rt_worker_count(void);

/* unit: zones */
int64_t fsh_rt_zone_offset(const uint8_t *name, int64_t len, int64_t at);

/* unit: tls */
int64_t fsh_rt_crypto_aead(int64_t which, int64_t seal, const uint8_t *key, const uint8_t *nonce, const uint8_t *aad, int64_t aad_length, const uint8_t *data, int64_t length, uint8_t *out);
int64_t fsh_rt_crypto_derive(int64_t kind, int64_t digest, const uint8_t *key, int64_t key_length, const uint8_t *salt, int64_t salt_length, const uint8_t *info, int64_t info_length, int64_t rounds, uint8_t *out, int64_t out_length);
int64_t fsh_rt_crypto_digest(int64_t which, const uint8_t *key, int64_t key_length, const uint8_t *data, int64_t length, int64_t rounds, uint8_t *out);
int64_t fsh_rt_crypto_kdf(int64_t kind, const uint8_t *password, int64_t password_length, const uint8_t *salt, int64_t salt_length, int64_t a, int64_t b, int64_t c, uint8_t *out, int64_t out_length);
int64_t fsh_rt_crypto_key(int64_t op, int64_t kind, int64_t private, const uint8_t *in, int64_t length, uint8_t *out, int64_t cap);
int64_t fsh_rt_crypto_key_sign(const uint8_t *pem, int64_t pem_length, const uint8_t *data, int64_t length, uint8_t *out);
int64_t fsh_rt_crypto_key_verify(const uint8_t *pem, int64_t pem_length, const uint8_t *data, int64_t length, const uint8_t *sig, int64_t sig_length);
const char *fsh_rt_crypto_missing(void);
int64_t fsh_rt_crypto_sign(int64_t which, const uint8_t *key, int64_t key_length, const uint8_t *data, int64_t length, uint8_t *out);
int64_t fsh_rt_crypto_verify(int64_t which, const uint8_t *key, int64_t key_length, const uint8_t *data, int64_t length, const uint8_t *sig, int64_t sig_length);
void fsh_rt_tls_buf_take(void *handle, uint8_t *out);
void *fsh_rt_tls_ciphers(int64_t *out_len);
void *fsh_rt_tls_root_certs(int64_t *out_len);
void *fsh_rt_tls_validate_context(const uint8_t *cert, int64_t cert_len, const uint8_t *key, int64_t key_len, const uint8_t *ca, int64_t ca_len, const uint8_t *passphrase, int64_t pass_len, const uint8_t *ciphers, int64_t ciphers_len, int64_t min_ver, int64_t max_ver, int64_t *out_len);
int64_t fsh_rt_tls_x509_check(int64_t op, const uint8_t *der, int64_t der_len, const uint8_t *arg, int64_t arg_len);
void *fsh_rt_tls_x509_parse(const uint8_t *data, int64_t len, int64_t *out_len);

/* unit: zlib */
void fsh_rt_zlib_close(int64_t stream);
int64_t fsh_rt_zlib_open(int64_t bits, int64_t level);
const void *fsh_rt_zlib_push(int64_t stream, const uint8_t *data, int64_t length, int64_t finish, int64_t *result);
const void *fsh_rt_zlib_run(int64_t inflating, int64_t bits, int64_t level, int64_t memory, int64_t strategy, const uint8_t *dictionary, int64_t words, const uint8_t *data, int64_t length, int64_t limit, int64_t *result);
void fsh_rt_zlib_take(const void *r, uint8_t *out);

/* unit: brotli */
void fsh_rt_brotli_close(int64_t stream);
int64_t fsh_rt_brotli_open(int64_t quality);
const void *fsh_rt_brotli_push(int64_t stream, const uint8_t *data, int64_t length, int64_t finish, int64_t *result);
int64_t fsh_rt_brotli_ready(void);
const void *fsh_rt_brotli_run(int64_t decoding, const int64_t *params, int64_t count, const uint8_t *data, int64_t length, int64_t limit, int64_t *result);
void fsh_rt_brotli_take(const void *r, uint8_t *out);

/* unit: zstd */
void fsh_rt_zstd_close(int64_t stream);
int64_t fsh_rt_zstd_open(int64_t level);
const void *fsh_rt_zstd_push(int64_t stream, const uint8_t *data, int64_t length, int64_t finish, int64_t *result);
int64_t fsh_rt_zstd_ready(void);
const void *fsh_rt_zstd_run(int64_t decoding, const int64_t *params, int64_t count, const uint8_t *data, int64_t length, int64_t limit, int64_t *result);
void fsh_rt_zstd_take(const void *r, uint8_t *out);

/* unit: pixels */
void fsh_rt_image_crop(const uint8_t *src, int64_t width, int64_t x, int64_t y, int64_t w, int64_t h, uint8_t *out);
void fsh_rt_image_resize(const uint8_t *src, int64_t width, int64_t height, uint8_t *out, int64_t toWidth, int64_t toHeight);

/* unit: image */
const void *fsh_rt_image_decode(const uint8_t *data, int64_t length, int64_t most, int64_t *result);
const void *fsh_rt_image_encode(int64_t format, const uint8_t *pixels, int64_t width, int64_t height, int64_t quality, int64_t lossless, int64_t *result);
void fsh_rt_image_take(const void *r, uint8_t *out);

/* unit: wasm */
int64_t fsh_rt_wasm_call(int64_t plugin, const char *name, const int64_t *kinds, const int64_t *ints, const double *floats, int64_t count, int64_t *outInts, double *outFloats, int64_t results, int64_t fuel, char *error, int64_t size);
int64_t fsh_rt_wasm_exports(int64_t plugin, uint8_t *out, int64_t size);
int64_t fsh_rt_wasm_load(const uint8_t *data, int64_t length, int64_t pages, char *error, int64_t size);
void fsh_rt_wasm_unload(int64_t plugin);

/* unit: sqlite */
void fsh_rt_sqlite_abandon(int64_t handle, int64_t transaction);
const char *fsh_rt_sqlite_backup_error(int64_t handle);
int64_t fsh_rt_sqlite_backup_finish(int64_t handle);
int64_t fsh_rt_sqlite_backup_init(int64_t handle, const char *dest_path);
int64_t fsh_rt_sqlite_backup_new(int64_t handle);
void fsh_rt_sqlite_backup_release(int64_t handle);
int64_t fsh_rt_sqlite_backup_remaining(int64_t handle);
void fsh_rt_sqlite_backup_retain(int64_t handle);
int64_t fsh_rt_sqlite_backup_step(int64_t handle, int64_t pages);
int64_t fsh_rt_sqlite_backup_total(int64_t handle);
int64_t fsh_rt_sqlite_begin(int64_t handle);
int64_t fsh_rt_sqlite_bind_blob(int64_t handle, int64_t at, const uint8_t *data, int64_t length);
int64_t fsh_rt_sqlite_bind_double(int64_t handle, int64_t at, double value);
int64_t fsh_rt_sqlite_bind_integer(int64_t handle, int64_t at, int64_t value);
int64_t fsh_rt_sqlite_bind_null(int64_t handle, int64_t at);
int64_t fsh_rt_sqlite_bind_text(int64_t handle, int64_t at, const char *text, int64_t length);
int64_t fsh_rt_sqlite_changes(int64_t handle);
void fsh_rt_sqlite_close(int64_t handle);
int64_t fsh_rt_sqlite_commit(int64_t handle);
int64_t fsh_rt_sqlite_database(void);
const char *fsh_rt_sqlite_error(int64_t handle);
int64_t fsh_rt_sqlite_exec(int64_t handle, const char *sql);
void fsh_rt_sqlite_finalize(int64_t handle);
void fsh_rt_sqlite_forsake(int64_t transaction);
int64_t fsh_rt_sqlite_idle(int64_t handle);
int64_t fsh_rt_sqlite_last_insert_rowid(int64_t handle);
int64_t fsh_rt_sqlite_lock(int64_t handle);
int64_t fsh_rt_sqlite_open(int64_t handle, const char *path, int64_t readonly, int64_t timeout, int64_t wal);
const char *fsh_rt_sqlite_parameter_name(int64_t handle, int64_t at);
int64_t fsh_rt_sqlite_parameters(int64_t handle);
int64_t fsh_rt_sqlite_prepare(int64_t handle, const char *sql, int64_t length);
void fsh_rt_sqlite_release(int64_t handle);
int64_t fsh_rt_sqlite_reset(int64_t handle);
void fsh_rt_sqlite_restore(int64_t handle, int64_t idle);
void fsh_rt_sqlite_retain(int64_t handle);
int64_t fsh_rt_sqlite_rollback(int64_t handle);
const char *fsh_rt_sqlite_row(int64_t handle);
int64_t fsh_rt_sqlite_statement(int64_t handle);
int64_t fsh_rt_sqlite_statement_beside(int64_t handle);
int64_t fsh_rt_sqlite_statement_in(int64_t handle, int64_t transaction);
void fsh_rt_sqlite_statement_release(int64_t handle);
void fsh_rt_sqlite_statement_retain(int64_t handle);
int64_t fsh_rt_sqlite_step(int64_t handle);
int64_t fsh_rt_sqlite_transaction(void);
void fsh_rt_sqlite_transaction_release(int64_t handle);
int64_t fsh_rt_sqlite_unlock(int64_t handle, int64_t finalize);
int64_t fsh_rt_sqlite_writes(int64_t handle);

#endif /* FSH_RT_ABI_H */
