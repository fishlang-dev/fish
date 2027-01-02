import { ARRAY, llvmOf, type Slots } from "./layout.fsh";
import { nullPointerMember } from "./sizes.fsh";
import {
  integerInfo,
  isInteger,
  literalText,
  type ArrayType,
  type LiteralType,
  type Type,
  type Typing,
  type UnionType,
} from "./typing.fsh";

// What compiled programs call into: libc's printf, and the C runtime. A panic is the runtime's
// `fsh_rt_panic`, which prints its message, then aborts or unwinds, as the build chose.
export const RUNTIME = [
  "declare i32 @printf(ptr, ...)",
  "declare i32 @dprintf(i32, ptr, ...)",
  "declare i32 @fflush(ptr)",
  "declare void @exit(i32) noreturn",
  "declare void @abort() noreturn",
  "declare ptr @fsh_rt_format_f64(double, ptr)",
  "declare ptr @fsh_rt_format_i128(i128, ptr)",
  "declare ptr @fsh_rt_format_u128(i128, ptr)",
  "declare ptr @fsh_rt_format_f32(float, ptr)",
  "declare void @fsh_rt_str_retain(ptr)",
  "declare void @fsh_rt_str_release(ptr)",
  "declare ptr @fsh_rt_str_concat(ptr, ptr)",
  "declare void @fsh_rt_str_append(ptr, ptr, ptr)",
  "declare ptr @fsh_rt_str_join(ptr, i64)",
  "declare ptr @fsh_rt_join_start()",
  "declare void @fsh_rt_join_push(ptr, ptr)",
  "declare ptr @fsh_rt_join_end(ptr)",
  "declare i32 @fsh_rt_str_compare(ptr, ptr)",
  "declare i32 @fsh_rt_str_hash(ptr, i32)",
  "declare ptr @fsh_rt_str_next(ptr, ptr)",
  "declare void @fsh_rt_str_print(i32, ptr)",
  "declare i64 @fsh_rt_str_units(ptr)",
  "declare i32 @fsh_rt_str_fits(ptr, ptr)",
  "declare i16 @fsh_rt_str_unit(ptr, i64)",
  "declare ptr @fsh_rt_str_at(ptr, i64)",
  "declare i64 @fsh_rt_str_index_of(ptr, ptr, i64)",
  "declare i64 @fsh_rt_str_last_index_of(ptr, ptr, i64)",
  "declare ptr @fsh_rt_str_replace_all(ptr, ptr, ptr)",
  "declare i32 @fsh_rt_fs_read_sync(ptr, ptr, ptr)",
  "declare i32 @fsh_rt_fs_write_sync(ptr, ptr, ptr)",
  "declare i32 @fsh_rt_fs_exists(ptr)",
  "declare i32 @fsh_rt_fs_stat(ptr, i32, ptr, ptr, ptr)",
  "declare i32 @fsh_rt_fs_readdir(ptr, ptr, ptr)",
  "declare i32 @fsh_rt_fs_realpath(ptr, ptr, ptr)",
  "declare i32 @fsh_rt_fs_mkdtemp(ptr, ptr, ptr)",
  "declare i32 @fsh_rt_fs_rm(ptr, i32, i32, ptr)",
  "declare i32 @fsh_rt_fs_mkdir(ptr, i32, i64, ptr, ptr)",
  "declare i32 @fsh_rt_fs_rename(ptr, ptr, ptr)",
  "declare i32 @fsh_rt_fs_copyfile(ptr, ptr, i64, ptr)",
  "declare i32 @fsh_rt_fs_unlink(ptr, ptr)",
  "declare i32 @fsh_rt_fs_access(ptr, i64, ptr)",
  "declare i32 @fsh_rt_fs_chmod(ptr, i64, ptr)",
  "declare i32 @fsh_rt_fs_link(ptr, ptr, i32, ptr)",
  "declare i32 @fsh_rt_fs_readlink(ptr, ptr, ptr)",
  "declare i32 @fsh_rt_fs_realpath_native(ptr, ptr, ptr)",
  "declare i32 @fsh_rt_fs_utimes(ptr, double, double, i32, ptr)",
  "declare i32 @fsh_rt_spawn_sync(ptr, ptr, ptr, ptr, i64, ptr, ptr, ptr, ptr, ptr)",
  "declare i32 @fsh_rt_spawn_finish(i64, ptr, ptr, ptr, ptr)",
  "declare ptr @fsh_rt_str_from_units(ptr, i64)",
  "declare ptr @fsh_rt_str_from_points(ptr, i64, ptr)",
  "declare ptr @fsh_rt_str_at_or_null(ptr, i64)",
  "declare ptr @fsh_rt_str_char_at(ptr, i64)",
  "declare i64 @fsh_rt_str_code_point_at(ptr, i64)",
  "declare i32 @fsh_rt_str_starts_with(ptr, ptr, i64)",
  "declare i32 @fsh_rt_str_ends_with(ptr, ptr, i64)",
  "declare void @fsh_rt_str_split(ptr, ptr, ptr, i64)",
  "declare ptr @fsh_rt_str_trim(ptr, i32)",
  "declare i32 @fsh_rt_str_form(ptr, ptr)",
  "declare ptr @fsh_uni_normalize(ptr, i32)",
  "declare void @fsh_uni_graphemes(ptr, ptr)",
  "declare i32 @fsh_rt_str_well_formed(ptr)",
  "declare ptr @fsh_rt_str_to_well_formed(ptr)",
  "declare ptr @fsh_rt_str_case(ptr, i32)",
  "declare ptr @fsh_rt_str_replace(ptr, ptr, ptr)",
  "declare ptr @fsh_rt_str_pad(ptr, i64, ptr, i32, ptr)",
  "declare ptr @fsh_rt_str_repeat(ptr, i64, ptr)",
  "declare ptr @fsh_rt_str_slice(ptr, i64, i64, i32)",
  "declare ptr @fsh_rt_str_substring(ptr, i64, i64, i32)",
  "declare void @fsh_rt_panic(ptr) noreturn cold",
  "declare void @fsh_rt_errno_keep()",
  "declare ptr @fsh_rt_array_alloc(i64)",
  "declare ptr @fsh_rt_map_new(i64, i64, i64, i32, ptr, ptr)",
  "declare i64 @fsh_rt_map_find(ptr, i64)",
  "declare ptr @fsh_rt_map_insert(ptr, i64, ptr)",
  "declare ptr @fsh_rt_map_remove(ptr, i64)",
  "declare ptr @fsh_rt_map_at(ptr, i64)",
  "declare ptr @fsh_rt_dict_order(ptr)",
  "declare ptr @fsh_rt_dict_at(ptr, ptr, i64)",
  "declare i64 @fsh_rt_map_used(ptr)",
  "declare i64 @fsh_rt_map_first(ptr)",
  "declare i64 @fsh_rt_map_size(ptr)",
  "declare void @fsh_rt_map_clear(ptr)",
  "declare void @fsh_rt_map_free(ptr)",
  "declare ptr @fsh_rt_map_take(ptr)",
  "declare ptr @fsh_rt_map_copy(ptr)",
  "declare void @fsh_rt_map_copied(ptr, i64, i64)",
  "declare void @fsh_rt_map_keyed(ptr, ptr, ptr)",
  "declare void @fsh_rt_array_detach(ptr, i64)",
  "declare void @fsh_rt_array_reserve(ptr, i64)",
  "declare void @fsh_rt_array_extend(ptr, ptr, i64)",
  "declare void @fsh_rt_array_grow(ptr, i64, i64, ptr)",
  "declare void @fsh_rt_array_shrink(ptr, i64)",
  "declare void @fsh_rt_array_open(ptr, i64, i64, i64)",
  "declare void @fsh_rt_array_take(ptr, i64, i64, i64, ptr)",
  "declare void @fsh_rt_array_splice(ptr, i64, i64, i64, i64, ptr)",
  "declare void @fsh_rt_array_reverse(ptr, i64)",
  "declare i16 @fsh_rt_f64_to_f16(double)",
  "declare double @fsh_rt_f16_to_f64(i16)",
  "declare ptr @fsh_rt_alloc(i64)",
  "declare void @fsh_rt_alloc_budget_enter(ptr, ptr, i64)",
  "declare void @fsh_rt_alloc_budget_exit(ptr)",
  "declare void @fsh_rt_alloc_budget_resume(ptr, ptr, i64, i32)",
  "declare void @fsh_rt_alloc_budget_leave(ptr, i8)",
  "declare void @fsh_rt_alloc_budget_drop(ptr)",
  "declare void @fsh_rt_hotpatch_register(ptr, ptr)",
  "declare i32 @fsh_rt_hotpatch_apply(ptr)",
  "declare void @fsh_rt_hotpatch_init()",
  // fishc dev's handlers library: the state the host kept under a key, and keeping a block there.
  "declare ptr @fishdev_state(ptr)",
  "declare void @fishdev_keep(ptr, ptr)",
  "declare void @fsh_rt_print_begin(i32)",
  "declare i32 @fsh_rt_print_f(i32, ptr, ...)",
  "declare void @fsh_rt_console_group(i32)",
  "declare void @fsh_rt_console_time(ptr)",
  "declare void @fsh_rt_console_time_end(ptr)",
  "declare void @fsh_rt_console_count(ptr)",
  "declare void @fsh_rt_print_end(i32)",
  "declare void @fsh_rt_free(ptr)",
  "declare void @fsh_rt_panic_bounds(ptr, i64, i64) noreturn cold",
  "declare void @fsh_rt_panic_index(ptr, i64, i64) noreturn cold",
  "declare void @fsh_rt_panic_assert(ptr, ptr) noreturn cold",
  "declare void @fsh_rt_panic_power(ptr, ptr, i64, ptr, ptr) noreturn cold",
  "declare void @fsh_rt_panic_rust(ptr, ptr) noreturn cold",
  "declare void @fsh_rt_rust_dropped(ptr, ptr)",
  "declare i32 @__gcc_personality_v0(...)",
  "declare ptr @fsh_rt_str_from_i64(i64)",
  "declare ptr @fsh_rt_str_cstring(ptr)",
  "declare void @fsh_rt_wake(ptr)",
  "declare i32 @fsh_rt_preempt()",
  "declare i32 @fsh_rt_sleep(ptr, ptr)",
  "declare i32 @fsh_rt_join(ptr, ptr, ptr, ptr, ptr)",
  "declare void @fsh_rt_handle_drop(ptr)",
  "declare void @fsh_rt_task_abort(ptr)",
  "declare i32 @fsh_rt_task_finished(ptr)",
  "declare void @fsh_rt_handle_retain(ptr)",
  "declare i32 @fsh_rt_lock(ptr)",
  "declare i32 @fsh_rt_lock_at(ptr, ptr)",
  "declare i32 @fsh_rt_lock_new(ptr)",
  "declare void @fsh_rt_unlock(ptr)",
  "declare i32 @fsh_rt_read_lock(ptr)",
  "declare void @fsh_rt_read_unlock(ptr)",
  "declare i32 @fsh_rt_write_lock(ptr)",
  "declare i32 @fsh_rt_try_lock(ptr, ptr)",
  "declare i32 @fsh_rt_try_write_lock(ptr, ptr)",
  "declare ptr @fsh_rt_shared_new(i64)",
  "declare void @fsh_rt_shared_retain(ptr)",
  "declare i32 @fsh_rt_shared_release(ptr)",
  "declare ptr @fsh_rt_rc_new(i64)",
  "declare void @fsh_rt_rc_retain(ptr)",
  "declare i32 @fsh_rt_rc_release(ptr)",
  "declare void @fsh_rt_weak_retain(ptr)",
  "declare void @fsh_rt_weak_release(ptr)",
  "declare ptr @fsh_rt_rc_upgrade(ptr)",
  "declare i32 @fsh_rt_rc_read(ptr)",
  "declare void @fsh_rt_rc_read_end(ptr)",
  "declare i32 @fsh_rt_rc_write(ptr)",
  "declare void @fsh_rt_rc_write_end(ptr)",
  "declare ptr @fsh_rt_semaphore_new(i64)",
  "declare void @fsh_rt_block_retain(ptr)",
  "declare void @fsh_rt_held_release(ptr)",
  "declare void @fsh_rt_semaphore_release(ptr)",
  "declare i64 @fsh_rt_semaphore_available(ptr)",
  "declare i32 @fsh_rt_semaphore_acquire(ptr, i64, ptr, ptr, ptr)",
  "declare void @fsh_rt_semaphore_add(ptr, i64)",
  "declare ptr @fsh_rt_semaphore_try_acquire(ptr)",
  "declare void @fsh_rt_permit_drop(ptr)",
  "declare ptr @fsh_rt_channel_new(i64, i64, ptr)",
  "declare i64 @fsh_rt_channel_inspect(ptr, i32)",
  "declare void @fsh_rt_channel_release(ptr)",
  "declare i32 @fsh_rt_channel_send(ptr, ptr, ptr, ptr)",
  "declare i32 @fsh_rt_channel_receive(ptr, ptr, ptr, ptr)",
  "declare void @fsh_rt_channel_close(ptr)",
  "declare i32 @fsh_rt_channel_try_send(ptr, ptr)",
  "declare i32 @fsh_rt_channel_try_receive(ptr, ptr)",
  "declare i32 @fsh_rt_channel_settle(ptr, ptr)",
  "declare i32 @fsh_rt_timeouts_claim()",
  "declare void @fsh_rt_timeouts_task(ptr)",
  "declare i64 @fsh_rt_timeout_set(ptr, ptr, i64, i32)",
  "declare void @fsh_rt_timeout_clear(i64)",
  "declare i32 @fsh_rt_timeout_next(ptr, ptr)",
  "declare ptr @fsh_rt_signal_new()",
  "declare void @fsh_rt_signal_release(ptr)",
  "declare i32 @fsh_rt_signal_aborted(ptr)",
  "declare void @fsh_rt_signal_abort(ptr)",
  "declare void @fsh_rt_signal_abort_with(ptr, ptr)",
  "declare void @fsh_rt_abort_listen(ptr, ptr, ptr, i32)",
  "declare ptr @fsh_rt_signal_reason(ptr)",
  "declare ptr @fsh_rt_signal_aborted_new(ptr)",
  "declare ptr @fsh_rt_signal_timeout(i64)",
  "declare ptr @fsh_rt_signal_any(ptr, i64)",
  "declare ptr @fsh_rt_signal_shutdown()",
  "declare ptr @fsh_rt_budget_signal(i64)",
  "declare void @fsh_rt_socket_release(ptr)",
  "declare void @fsh_rt_js_release(ptr)",
  "declare void @fsh_rt_fd_release(ptr)",
  "declare ptr @fsh_rt_js_evaluate(ptr, ptr)",
  "declare i32 @fsh_rt_js_typeof(ptr, ptr)",
  "declare ptr @fsh_rt_js_string(ptr)",
  "declare double @fsh_rt_js_number(ptr)",
  "declare i32 @fsh_rt_js_boolean(ptr)",
  "declare ptr @fsh_rt_js_get(ptr, ptr, ptr)",
  "declare ptr @fsh_rt_js_at(ptr, i64, ptr)",
  "declare i32 @fsh_rt_js_has(ptr, ptr, ptr)",
  "declare ptr @fsh_rt_js_export(ptr, i64, ptr, ptr)",
  "declare ptr @fsh_rt_js_call(ptr, ptr, i64, ptr, ptr)",
  "declare ptr @fsh_rt_js_try_call(ptr, ptr, i64, ptr, ptr, ptr)",
  "declare void @fsh_rt_js_raise(ptr)",
  "declare i32 @fsh_rt_js_raising()",
  "declare ptr @fsh_rt_js_error(ptr, ptr)",
  "declare void @fsh_rt_js_attach_error(ptr, ptr, ptr, ptr)",
  "declare ptr @fsh_rt_js_take_error(ptr, ptr)",
  "declare ptr @fsh_rt_js_apply(ptr, i64, ptr, ptr, ptr)",
  "declare ptr @fsh_rt_js_invoke(ptr, ptr, i64, ptr, ptr, ptr)",
  "declare ptr @fsh_rt_js_of_string(ptr)",
  "declare ptr @fsh_rt_js_of_number(double)",
  "declare ptr @fsh_rt_js_of_boolean(i32)",
  "declare ptr @fsh_rt_js_of_empty(i32)",
  "declare i32 @fsh_rt_js_is(ptr, i32, ptr, double)",
  "declare i32 @fsh_rt_js_field_is(ptr, ptr, i32, ptr, double)",
  "declare ptr @fsh_rt_js_peek(ptr, ptr, i64)",
  "declare i64 @fsh_rt_js_count(ptr)",
  "declare i32 @fsh_rt_js_await(ptr, ptr, ptr, ptr)",
  "declare ptr @fsh_rt_js_message(ptr)",
  "declare ptr @fsh_rt_js_function(ptr, ptr, ptr, i32)",
  "declare ptr @fsh_rt_js_promise(ptr)",
  "declare void @fsh_rt_js_settle(ptr, ptr)",
  "declare double @fsh_rt_js_as_integer(ptr, double, double, ptr, ptr, ptr)",
  "declare void @fsh_rt_js_mismatch(ptr, ptr, ptr, ptr)",
  "declare void @fsh_rt_js_callable(ptr, ptr, ptr, ptr)",
  "declare ptr @fsh_rt_js_array()",
  "declare void @fsh_rt_js_set(ptr, ptr, ptr, ptr)",
  "declare void @fsh_rt_js_set_at(ptr, i64, ptr, ptr)",
  "declare ptr @fsh_rt_js_new(ptr, i64, ptr, ptr)",
  "declare ptr @fsh_rt_js_object()",
  "declare void @fsh_rt_js_push(ptr, ptr)",
  "declare void @fsh_rt_js_put(ptr, ptr, ptr)",
  "declare void @fsh_rt_js_object_is(ptr, ptr, ptr, ptr)",
  "declare i64 @fsh_rt_js_length(ptr, ptr, ptr, ptr)",
  "declare ptr @fsh_rt_js_array_alloc(i64, i64, ptr)",
  "declare ptr @fsh_rt_js_as_string(ptr, ptr, ptr, ptr)",
  "declare double @fsh_rt_js_as_number(ptr, ptr, ptr, ptr)",
  "declare i32 @fsh_rt_js_as_boolean(ptr, ptr, ptr, ptr)",
  "declare i32 @fsh_rt_tcp_bind(ptr, i64, ptr, ptr)",
  "declare i64 @fsh_rt_tcp_port(ptr)",
  "declare i32 @fsh_rt_socket_shutdown(ptr, ptr)",
  "declare i32 @fsh_rt_socket_addr(ptr, i32, ptr, ptr, ptr)",
  "declare i32 @fsh_rt_unix_bind(ptr, ptr, ptr)",
  "declare ptr @fsh_rt_tls_client(ptr, ptr, ptr, ptr)",
  "declare ptr @fsh_rt_tls_protocol(ptr)",
  "declare ptr @fsh_rt_tls_session(ptr)",
  "declare ptr @fsh_rt_tls_listen(ptr, ptr, ptr)",
  "declare ptr @fsh_rt_tls_reload(ptr, ptr, ptr)",
  "declare i32 @fsh_rt_unix_connect(ptr, ptr, ptr, ptr, ptr)",
  "declare void @fsh_rt_unix_unlink(ptr)",
  "declare i32 @fsh_rt_udp_bind(ptr, i64, ptr, ptr)",
  "declare i32 @fsh_rt_udp_connect(ptr, ptr, i64, ptr)",
  "declare i32 @fsh_rt_udp_option(ptr, i32, i64, ptr, ptr, ptr)",
  "declare i32 @fsh_rt_tcp_option(ptr, i32, i64, i64, ptr)",
  "declare i1 @fsh_rt_tcp_quiet(ptr)",
  "declare i32 @fsh_rt_udp_send(ptr, ptr, ptr, i64, ptr, ptr)",
  "declare i32 @fsh_rt_udp_receive(ptr, ptr, ptr, ptr, ptr, ptr)",
  "declare i32 @fsh_rt_tcp_accept(ptr, ptr, ptr, ptr)",
  "declare i32 @fsh_rt_tcp_read(ptr, i64, ptr, ptr, ptr, ptr)",
  "declare void @fsh_rt_socket_leave(ptr, ptr, ptr, i32)",
  "declare void @fsh_rt_utf8_encode(ptr, ptr)",
  "declare ptr @fsh_rt_utf8_decode(ptr)",
  "declare i32 @fsh_rt_parse_int(ptr, i64, ptr)",
  "declare i32 @fsh_rt_parse_float(ptr, ptr)",
  "declare i32 @fsh_rt_parse_number(ptr, ptr)",
  "declare ptr @fsh_rt_to_fixed(double, i64)",
  "declare ptr @fsh_rt_to_precision(double, i64)",
  "declare ptr @fsh_rt_to_exponential(double, i64)",
  "declare ptr @fsh_rt_float_radix(double, i32, i64)",
  "declare ptr @fsh_rt_int_radix(i128, i32, i64)",
  "declare i32 @fsh_rt_regex_test(ptr, ptr)",
  "declare i32 @fsh_rt_regex_match(ptr, ptr, ptr)",
  "declare i32 @fsh_rt_regex_test_at(ptr, ptr, i64)",
  "declare i32 @fsh_rt_regex_match_at(ptr, ptr, i64, ptr)",
  "declare i64 @fsh_rt_regex_search(ptr, ptr)",
  "declare i32 @fsh_rt_regex_match_all(ptr, ptr, ptr)",
  "declare void @fsh_rt_regex_split(ptr, ptr, ptr, i64, i32, i32, i32)",
  "declare ptr @fsh_rt_regex_iter(ptr, ptr, i32)",
  "declare i32 @fsh_rt_regex_next(ptr)",
  "declare ptr @fsh_rt_regex_slots(ptr)",
  "declare void @fsh_rt_regex_put(ptr, ptr)",
  "declare void @fsh_rt_regex_put_pattern(ptr, ptr)",
  "declare ptr @fsh_rt_regex_finish(ptr)",
  "declare void @fsh_rt_regex_close(ptr)",
  "declare ptr @fsh_rt_regex_new(ptr, ptr, ptr, i64)",
  "declare void @fsh_rt_regex_retain(ptr)",
  "declare void @fsh_rt_regex_release(ptr)",
  "declare void @fsh_rt_regex_captures(ptr, ptr, ptr, i32, i32, i32, i32)",
  "declare i32 @fsh_rt_regex_match_any(ptr, ptr, ptr, i32, i32, i32)",
  "declare ptr @fsh_rt_int_to_fixed(i128, i32, i64)",
  "declare ptr @fsh_rt_http_date()",
  "declare i64 @fsh_rt_now_ms()",
  "declare i64 @fsh_rt_key_hash(i64, i32)",
  "declare i64 @fsh_rt_key_hash_by(i64, ptr)",
  "declare void @fsh_rt_key_word(ptr, i64)",
  "declare void @fsh_rt_key_text(ptr, ptr)",
  "declare void @fsh_rt_constants(ptr)",
  "declare void @fsh_rt_made(ptr)",
  "declare i32 @fsh_rt_emptied()",
  "declare i32 @fsh_rt_once_begin(ptr)",
  "declare void @fsh_rt_once_end(ptr)",
  "declare ptr @fsh_rt_dyn_alloc(i64)",
  "declare ptr @fsh_rt_dyn_retain(ptr)",
  "declare i1 @fsh_rt_dyn_release(ptr)",
  "declare void @fsh_rt_dyn_free(ptr)",
  "declare i64 @fsh_rt_fn_next_id()",
  "declare i32 @fsh_rt_tcp_write(ptr, ptr, ptr, ptr, ptr, ptr)",
  "declare i32 @fsh_rt_tcp_connect(ptr, ptr, i64, ptr, ptr, ptr)",
  "declare i32 @fsh_rt_signal_enter(ptr, ptr, ptr)",
  "declare void @fsh_rt_signal_leave(ptr, ptr, ptr)",
  "declare void @fsh_rt_semaphore_leave(ptr, ptr, ptr)",
  "declare void @fsh_rt_channel_leave(ptr, ptr, ptr)",
  "declare ptr @fsh_rt_spawn(ptr, ptr, ptr, ptr, i64, i64, ptr, ptr)",
  "declare ptr @fsh_rt_group_new(i64)",
  "declare void @fsh_rt_group_scope(ptr, i64, ptr)",
  "declare ptr @fsh_rt_group_signal(ptr)",
  "declare void @fsh_rt_group_abort(ptr)",
  "declare void @fsh_rt_group_release(ptr)",
  "declare void @fsh_rt_group_drop(ptr)",
  "declare void @fsh_rt_group_spawn(ptr, ptr, ptr, ptr, ptr, ptr, i64, i64, ptr, ptr)",
  "declare i32 @fsh_rt_group_wait(ptr, ptr, ptr, ptr, i32)",
  "declare void @fsh_rt_group_leave(ptr)",
  "declare void @fsh_rt_cancel_failed(ptr)",
  "declare void @fsh_rt_cancel_end(ptr, i32)",
  "declare ptr @fsh_rt_spawn_now(ptr, ptr, ptr, ptr, i64, i64, ptr, ptr)",
  "declare ptr @fsh_rt_spawn_blocking(ptr, ptr, ptr, ptr, i64, i64, ptr, ptr)",
  "declare i32 @fsh_rt_run(ptr, ptr, ptr, ptr, i64, i64, ptr, ptr, ptr)",
  "declare void @fsh_rt_on_start(ptr)",
  "declare void @fsh_rt_main_code_at(i64)",
  "declare ptr @fsh_rt_str_from_cstring(ptr)",
  "declare ptr @fsh_rt_str_from_u64(i64)",
  "declare ptr @fsh_rt_str_from_i128(i128)",
  "declare void @fsh_rt_big_retain(ptr)",
  "declare void @fsh_rt_big_release(ptr)",
  "declare ptr @fsh_rt_big_from_u128(i128, i32)",
  "declare ptr @fsh_rt_big_from_i128(i128)",
  "declare i32 @fsh_rt_big_compare(ptr, ptr)",
  "declare i1 @fsh_rt_big_equal(ptr, ptr)",
  "declare ptr @fsh_rt_big_add(ptr, ptr)",
  "declare ptr @fsh_rt_big_sub(ptr, ptr)",
  "declare ptr @fsh_rt_big_mul(ptr, ptr)",
  "declare ptr @fsh_rt_big_div(ptr, ptr, i32, ptr)",
  "declare ptr @fsh_rt_big_neg(ptr)",
  "declare ptr @fsh_rt_big_pow(ptr, ptr, ptr)",
  "declare ptr @fsh_rt_big_shift(ptr, ptr, i32, ptr)",
  "declare ptr @fsh_rt_big_bitwise(ptr, ptr, i32)",
  "declare ptr @fsh_rt_big_not(ptr)",
  "declare ptr @fsh_rt_big_as_n(ptr, i64, i32, ptr)",
  "declare ptr @fsh_rt_big_text(ptr, i64)",
  "declare ptr @fsh_rt_big_to_string(ptr, i64, ptr)",
  "declare i128 @fsh_rt_big_low(ptr)",
  "declare double @fsh_rt_big_f64(ptr)",
  "declare i64 @fsh_rt_symbol_new(i32, ptr)",
  "declare i64 @fsh_rt_symbol_for(ptr)",
  "declare ptr @fsh_rt_symbol_description(i64)",
  "declare ptr @fsh_rt_symbol_key_for(i64)",
  "declare ptr @fsh_rt_symbol_to_string(i64)",
  "declare ptr @fsh_rt_str_from_u128(i128)",
  "declare ptr @fsh_rt_str_from_f64(double)",
  "declare ptr @fsh_rt_str_from_f32(float)",
  "declare ptr @fsh_rt_json_new()",
  "declare void @fsh_rt_json_raw(ptr, ptr, i64)",
  "declare void @fsh_rt_json_i64(ptr, i64)",
  "declare void @fsh_rt_json_i128(ptr, i128)",
  "declare void @fsh_rt_json_u128(ptr, i128)",
  "declare void @fsh_rt_json_u64(ptr, i64)",
  "declare void @fsh_rt_json_f64(ptr, double, i32)",
  "declare void @fsh_rt_json_string(ptr, ptr)",
  "declare void @fsh_rt_json_write_raw(ptr, ptr)",
  "declare void @fsh_rt_json_date(ptr, i64)",
  "declare ptr @fsh_rt_json_done(ptr)",
  "declare ptr @fsh_rt_json_shape(ptr, ptr, i64, i64, ptr, i64)",
  "declare ptr @fsh_rt_json_shape_gap(ptr, ptr, i64, i64, ptr)",
  "declare ptr @fsh_rt_json_shape_spaces(ptr, ptr, i64, i64, double)",
  "declare ptr @fsh_rt_json_in(ptr)",
  "declare ptr @fsh_rt_json_close(ptr)",
  "declare i64 @fsh_rt_json_field_path(ptr, ptr)",
  "declare i64 @fsh_rt_json_index_path(ptr, i64)",
  "declare void @fsh_rt_json_back(ptr, i64)",
  "declare void @fsh_rt_json_save(ptr, ptr)",
  "declare void @fsh_rt_json_restore(ptr, ptr)",
  "declare i32 @fsh_rt_json_union(ptr, ptr, ptr, ptr)",
  "declare i32 @fsh_rt_json_lost(ptr, ptr, ptr, ptr)",
  "declare i32 @fsh_rt_json_won(ptr, ptr, ptr)",
  "declare i32 @fsh_rt_json_expected(ptr, ptr)",
  "declare i32 @fsh_rt_json_missing(ptr, ptr)",
  "declare i32 @fsh_rt_json_missing_as(ptr, ptr, ptr)",
  "declare i32 @fsh_rt_json_collecting(ptr)",
  "declare i64 @fsh_rt_json_pos(ptr)",
  "declare i64 @fsh_rt_json_depth(ptr)",
  "declare i32 @fsh_rt_json_recover(ptr, i64, i64, i32)",
  "declare i32 @fsh_rt_json_unexpected(ptr, ptr, ptr, i64)",
  "declare i32 @fsh_rt_json_unlike(ptr, ptr)",
  "declare i32 @fsh_rt_json_peek(ptr)",
  "declare i64 @fsh_rt_json_peek_version(ptr)",
  "declare i32 @fsh_rt_json_version_error(ptr, i64, i64)",
  "declare i32 @fsh_rt_json_null(ptr)",
  "declare i32 @fsh_rt_json_bool(ptr, ptr)",
  "declare i32 @fsh_rt_json_int(ptr, ptr, i32, i32, ptr)",
  "declare i32 @fsh_rt_json_float(ptr, ptr, ptr)",
  "declare i32 @fsh_rt_json_text(ptr, ptr, ptr)",
  "declare i32 @fsh_rt_json_date_in(ptr, ptr)",
  "declare i32 @fsh_rt_json_same(ptr, ptr, i64)",
  "declare i32 @fsh_rt_json_open(ptr, i32, ptr)",
  "declare i32 @fsh_rt_json_more(ptr, i32, i32)",
  "declare i32 @fsh_rt_json_key(ptr, ptr)",
  "declare i32 @fsh_rt_json_skip(ptr)",
  "declare void @fsh_rt_json_empty(ptr, i32)",
  "declare i32 @fsh_rt_json_end(ptr)",
  "declare ptr @fsh_rt_insp_text(ptr)",
  "declare ptr @fsh_rt_insp_i64(i64)",
  "declare ptr @fsh_rt_insp_i128(i128)",
  "declare ptr @fsh_rt_insp_bigint(ptr)",
  "declare ptr @fsh_rt_insp_u128(i128)",
  "declare ptr @fsh_rt_insp_u64(i64)",
  "declare ptr @fsh_rt_insp_f64(double, i32)",
  "declare ptr @fsh_rt_insp_string(ptr)",
  "declare ptr @fsh_rt_insp_raw(ptr)",
  "declare ptr @fsh_rt_insp_object(ptr)",
  "declare ptr @fsh_rt_insp_error(ptr, ptr, ptr)",
  "declare void @fsh_rt_insp_field(ptr, ptr, ptr)",
  "declare void @fsh_rt_insp_entry(ptr, ptr, ptr)",
  "declare ptr @fsh_rt_insp_list(i32, i64)",
  "declare void @fsh_rt_insp_push(ptr, ptr)",
  "declare void @fsh_rt_insp_append(ptr, ptr)",
  "declare ptr @fsh_rt_insp_variant(ptr)",
  "declare void @fsh_rt_insp_named(ptr, ptr)",
  "declare ptr @fsh_rt_insp_buffer(ptr, i64)",
  "declare ptr @fsh_rt_insp_node_buffer(ptr, i64)",
  "declare ptr @fsh_rt_insp_done(ptr)",
  "declare ptr @fsh_rt_console_table(ptr)",
  "declare void @fsh_rt_sleep_cancel(ptr, ptr)",
  "declare ptr @fsh_rt_array_zeroed(i64)",
  "declare ptr @fsh_rt_text_new()",
  "declare void @fsh_rt_text_add(ptr, ptr)",
  "declare void @fsh_rt_text_raw(ptr, ptr)",
  "declare void @fsh_rt_text_i64(ptr, i64)",
  "declare void @fsh_rt_text_i128(ptr, i128)",
  "declare void @fsh_rt_text_u128(ptr, i128)",
  "declare void @fsh_rt_text_u64(ptr, i64)",
  "declare void @fsh_rt_text_f64(ptr, double)",
  "declare void @fsh_rt_text_f32(ptr, float)",
  "declare ptr @fsh_rt_text_done(ptr)",
  "declare ptr @fsh_rt_format(ptr, i64, ptr)",
  "declare ptr @fsh_rt_inspect_with(ptr, i64, double, i32, double)",
  "declare i64 @fsh_rt_insp_start(double)",
  "declare void @fsh_rt_args(i32, ptr)",
  "declare i32 @fsh_rt_exiting(i32, i32)",
  "declare void @fsh_rt_exit_hook(ptr, ptr, i32)",
  "declare i64 @fsh_rt_date_now()",
  "declare i32 @fsh_rt_file_poll(ptr, ptr, ptr, i32, ptr, ptr, ptr)",
  "declare void @fsh_rt_file_job_release(ptr)",
  "declare double @fsh_rt_performance_now()",
  "declare double @fsh_rt_math_random()",
  "",
  '@.true = private unnamed_addr constant [5 x i8] c"true\\00"',
  '@.false = private unnamed_addr constant [6 x i8] c"false\\00"',
];

// `console.log` and `print` are the same: arguments joined by spaces, then a newline. String
// literals and literal values are folded into the printf format at compile time. A union is
// printed by branching on its tag, so the format is flushed before it and each branch prints
// its member.

// What printing needs from the function being emitted, besides its slots.
export interface PrintHost extends Slots {
  convert(this: Mut<this>, v: string, from: Type, to: Type): string;
}

// Writes text and values, joined by spaces and ending in a newline, to stdout (1) or stderr (2).
// A value of a type with no printed form, like an object, prints as its type's name. In a program
// that groups its output with `console.group`, the runtime holds each line until it ends, to
// indent it.
export class Printer<H extends PrintHost> {
  host: Mut<H>;
  stream: 1 | 2;
  held: boolean;
  format: string = "";
  values: string[] = [];

  constructor(host: Mut<H>, stream: 1 | 2, held = false) {
    this.host = host;
    this.stream = stream;
    this.held = held;
  }

  // `suffix` is text after the last part, before the newline. A part whose value `spreads` holds
  // is an array whose elements print as parts of their own.
  write(
    this: Mut<this>,
    parts: (string | [string, Type])[],
    suffix = "",
    spreads: Set<string> = new Set<string>(),
  ): void {
    this.host.emit(`call void @fsh_rt_print_begin(i32 ${this.stream})`);
    // Whether a part has printed, known while compiling until a spread that may print nothing;
    // after one, a flag the spread sets says so while running.
    let sure = false;
    let some: string | undefined = undefined;
    for (let i: usize = 0; i < parts.length; i++) {
      const part: Ref<string | [string, Type]> = parts[i]!;
      if (typeof part !== "string" && spreads.has(part[0])) {
        if (!sure && some === undefined) {
          some = this.host.alloca("i1");
          this.host.emit(`store i1 false, ptr ${some}`);
        }
        this.spread(part[0], part[1], sure ? undefined : some);
        continue;
      }
      if (sure) this.format += " ";
      else if (some !== undefined) this.space(some);
      if (typeof part === "string") this.literal(part);
      else this.piece(part[0], part[1]);
      sure = true;
    }
    if (suffix !== "") this.literal(suffix);
    this.format += "\n";
    this.flush();
    this.host.emit(`call void @fsh_rt_print_end(i32 ${this.stream})`);
  }

  // An array's elements in turn, each after a space unless nothing has printed: never when
  // `some` is undefined, or as the flag it names says, which an element sets.
  private spread(
    this: Mut<this>,
    array: string,
    type: Type,
    some: string | undefined,
  ): void {
    const element = this.host.tables.typing.rec(type as ArrayType).element;
    const t = llvmOf(this.host.tables.typing, element);
    this.flush();
    const [data, length, index] = [
      this.host.temp(),
      this.host.temp(),
      this.host.alloca("i64"),
    ];
    this.host.emit(`${data} = extractvalue ${ARRAY} ${array}, 0`);
    this.host.emit(`${length} = extractvalue ${ARRAY} ${array}, 1`);
    this.host.emit(`store i64 0, ptr ${index}`);
    const [head, body, done] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br label %${head}`);
    this.host.startBlock(head);
    const [i, more] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${i} = load i64, ptr ${index}`);
    this.host.emit(`${more} = icmp slt i64 ${i}, ${length}`);
    this.host.emit(`br i1 ${more}, label %${body}, label %${done}`);
    this.host.startBlock(body);
    if (some === undefined) this.format += " ";
    else this.space(some);
    const [slot, v, next] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${slot} = getelementptr ${t}, ptr ${data}, i64 ${i}`);
    this.host.emit(`${v} = load ${t}, ptr ${slot}`);
    this.piece(v, element);
    this.flush();
    if (some !== undefined) this.host.emit(`store i1 true, ptr ${some}`);
    this.host.emit(`${next} = add i64 ${i}, 1`);
    this.host.emit(`store i64 ${next}, ptr ${index}`);
    this.host.emit(`br label %${head}`);
    this.host.startBlock(done);
  }

  // A space when the flag `some` names says a part has printed.
  private space(this: Mut<this>, some: string): void {
    this.flush();
    const [was, yes, no] = [
      this.host.temp(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`${was} = load i1, ptr ${some}`);
    this.host.emit(`br i1 ${was}, label %${yes}, label %${no}`);
    this.host.startBlock(yes);
    this.format = " ";
    this.flush();
    this.host.emit(`br label %${no}`);
    this.host.startBlock(no);
  }

  piece(this: Mut<this>, v: string, type: Type): void {
    const kind =
      typeof type === "string" ? "" : this.host.tables.typing.kindOf(type);
    // Objects, arrays, Maps, Sets and unions holding them print as Node's util.inspect would.
    if (!plain(this.host.tables.typing, type)) {
      this.flush();
      const text = this.host.inspect(v, type);
      this.host.emit(
        `call void @fsh_rt_str_print(i32 ${this.stream}, ptr ${text})`,
      );
      this.host.emit(`call void @fsh_rt_str_release(ptr ${text})`);
    } else if (kind === "literal") {
      this.literal(
        literalText(this.host.tables.typing.rec(type as LiteralType).value),
      );
    } else if (type === "string") {
      // Written by the runtime, since its bytes may hold anything printf would read as format.
      this.flush();
      this.host.emit(
        `call void @fsh_rt_str_print(i32 ${this.stream}, ptr ${v})`,
      );
    } else if (type === "bigint") {
      // Written as console.log writes one, with its 'n'.
      this.flush();
      const digits = this.host.temp();
      this.host.emit(`${digits} = call ptr @fsh_rt_big_text(ptr ${v}, i64 10)`);
      this.host.emit(
        `call void @fsh_rt_str_print(i32 ${this.stream}, ptr ${digits})`,
      );
      this.host.emit(`call void @fsh_rt_str_release(ptr ${digits})`);
      this.format += "n";
    } else if (type === "symbol") {
      this.flush();
      const text = this.host.temp();
      this.host.emit(`${text} = call ptr @fsh_rt_symbol_to_string(i64 ${v})`);
      this.host.emit(
        `call void @fsh_rt_str_print(i32 ${this.stream}, ptr ${text})`,
      );
      this.host.emit(`call void @fsh_rt_str_release(ptr ${text})`);
    } else if (type === "never") {
      // Printing never happens: the value's throw has left already.
    } else if (type === "null") {
      this.format += "null";
    } else if (kind !== "" && kind !== "union") {
      this.format += escape(this.host.tables.typing.show(type));
    } else if (type === "boolean") {
      const text = this.host.temp();
      this.host.emit(`${text} = select i1 ${v}, ptr @.true, ptr @.false`);
      this.format += "%s";
      this.values.push(`, ptr ${text}`);
    } else if (kind === "union") {
      this.flush();
      let members: Type[] = [];
      const union = this.host.tables.typing.rec(type as UnionType);
      for (const m of union.members) members.push(m);
      const tag = this.host.temp();
      if (nullPointerMember(this.host.tables.typing, type) !== undefined) {
        const nullIdx = members.indexOf("null");
        const otherIdx = 1 - nullIdx;
        const isNull = this.host.temp();
        this.host.emit(`${isNull} = icmp eq ptr ${v}, null`);
        this.host.emit(
          `${tag} = select i1 ${isNull}, i32 ${nullIdx}, i32 ${otherIdx}`,
        );
      } else {
        this.host.emit(
          `${tag} = extractvalue ${llvmOf(this.host.tables.typing, type)} ${v}, 0`,
        );
      }
      let cases: string[] = [];
      for (let i: usize = 0; i < members.length; i++)
        cases.push(this.host.label());
      const end = this.host.label();
      this.host.emit(
        `switch i32 ${tag}, label %${end} [ ${cases.map((c, i) => `i32 ${i}, label %${c}`).join(" ")} ]`,
      );
      for (let i: usize = 0; i < members.length; i++) {
        const member = members[i]!;
        this.host.startBlock(cases[i]!);
        const part = this.host.convert(v, type, member);
        this.piece(part, member);
        this.flush();
        this.host.emit(`br label %${end}`);
      }
      this.host.startBlock(end);
    } else if (type === "f32" || type === "f64") {
      // A float is written out by the runtime, as JavaScript would.
      const text = this.host.temp();
      const buffer = this.host.alloca("[32 x i8]");
      this.host.emit(
        `${text} = call ptr @fsh_rt_format_${type}(${llvmOf(this.host.tables.typing, type)} ${v}, ptr ${buffer})`,
      );
      this.format += "%s";
      this.values.push(`, ptr ${text}`);
    } else {
      // Every integer prints as a 64-bit one, extended by its signedness, but for the 128-bit
      // ones, which the runtime writes.
      if (!isInteger(type)) return;
      const { bits, signed } = integerInfo(type);
      if (bits === 128) {
        const text = this.host.temp();
        const buffer = this.host.alloca("[41 x i8]");
        this.host.emit(
          `${text} = call ptr @fsh_rt_format_${signed ? "i" : "u"}128(i128 ${v}, ptr ${buffer})`,
        );
        this.format += "%s";
        this.values.push(`, ptr ${text}`);
        return;
      }
      let wide = v;
      if (bits < 64) {
        wide = this.host.temp();
        this.host.emit(
          `${wide} = ${signed ? "sext" : "zext"} i${bits} ${v} to i64`,
        );
      }
      this.format += signed ? "%lld" : "%llu";
      this.values.push(`, i64 ${wide}`);
    }
  }

  // Text holding a NUL would end printf's format early, so the runtime writes it.
  literal(this: Mut<this>, text: string): void {
    if (!text.includes("\0")) {
      this.format += escape(text);
      return;
    }
    this.flush();
    const bytes = this.host.text(text);
    this.host.emit(
      `call void @fsh_rt_str_print(i32 ${this.stream}, ptr ${bytes})`,
    );
  }

  flush(this: Mut<this>): void {
    if (this.format === "") return;
    const format = this.host.cString(this.format);
    if (this.held)
      this.host.emit(
        `call i32 (i32, ptr, ...) @fsh_rt_print_f(i32 ${this.stream}, ptr ${format}${this.values.join("")})`,
      );
    else
      this.host.emit(
        this.stream === 1
          ? `call i32 (ptr, ...) @printf(ptr ${format}${this.values.join("")})`
          : `call i32 (i32, ptr, ...) @dprintf(i32 2, ptr ${format}${this.values.join("")})`,
      );
    this.format = "";
    this.values = [];
  }
}

const escape = (text: string) => text.replaceAll("%", "%%");

// Adds LLVM allocator attributes to the runtime allocation declarations in non-instrumented
// release builds so LLVM -O2 can eliminate non-escaping heap allocations and boxes.
export function withAllocatorAttrs(lines: Ref<string[]>): string[] {
  return lines.map((line): string => {
    if (line === "declare ptr @fsh_rt_alloc(i64)")
      return 'declare noalias ptr @fsh_rt_alloc(i64) allockind("alloc,uninitialized") allocsize(0) "alloc-family"="fsh"';
    if (line === "declare ptr @fsh_rt_array_alloc(i64)")
      return 'declare noalias ptr @fsh_rt_array_alloc(i64) allockind("alloc,uninitialized") allocsize(0) "alloc-family"="fsh"';
    if (line === "declare ptr @fsh_rt_array_zeroed(i64)")
      return 'declare noalias ptr @fsh_rt_array_zeroed(i64) allockind("alloc,zeroed") allocsize(0) "alloc-family"="fsh"';
    if (line === "declare void @fsh_rt_free(ptr)")
      return 'declare void @fsh_rt_free(ptr allocptr) allockind("free") "alloc-family"="fsh"';
    return line;
  });
}

// Whether a value prints as text folded into the format: a primitive, a literal, a pattern, or
// a union of those.
export function plain(typing: Ref<Typing>, t: Type): boolean {
  if (typeof t === "string") return true;
  const r = typing.rec(t);
  if (r.kind === "literal" || r.kind === "pattern") return true;
  if (r.kind !== "union") return false;
  for (const m of r.members) if (!plain(typing, m)) return false;
  return true;
}
