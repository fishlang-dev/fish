#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "wasm_export.h"

// A loaded plugin: the module's bytes, which the runtime reads from for as long as the module is
// loaded, the module and its one instance.
typedef struct {
  uint8_t *bytes;
  wasm_module_t module;
  wasm_module_inst_t instance;
} fsh_wasm_plugin;

// Each call's operand stack, in bytes. A plugin recursing deeper traps with a stack overflow.
#define FSH_WASM_STACK (256 * 1024)

static pthread_once_t fsh_wasm_once = PTHREAD_ONCE_INIT;
static int fsh_wasm_ready;

static void fsh_wasm_start(void) {
  RuntimeInitArgs args;
  memset(&args, 0, sizeof args);
  args.mem_alloc_type = Alloc_With_System_Allocator;
  fsh_wasm_ready = wasm_runtime_full_init(&args);
  // Its warnings would go to stdout; what fails reaches the program as an error instead.
  if (fsh_wasm_ready) wasm_runtime_set_log_level(WASM_LOG_LEVEL_FATAL);
}

static void fsh_wasm_say(char *out, int64_t size, const char *why) {
  snprintf(out, (size_t)size, "%s", why);
}

void fsh_rt_wasm_unload(int64_t plugin) {
  fsh_wasm_plugin *p = (fsh_wasm_plugin *)(intptr_t)plugin;
  wasm_runtime_deinstantiate(p->instance);
  wasm_runtime_unload(p->module);
  free(p->bytes);
  free(p);
}

// Loads `length` bytes of a core WebAssembly module and instantiates it, running its start
// function. `pages` caps its linear memory in 64 KiB pages, 0 leaving the module's own maximum.
// Gives the plugin, or 0 with why in `error`.
int64_t fsh_rt_wasm_load(const uint8_t *data, int64_t length, int64_t pages, char *error, int64_t size) {
  pthread_once(&fsh_wasm_once, fsh_wasm_start);
  if (!fsh_wasm_ready) {
    fsh_wasm_say(error, size, "the WebAssembly runtime couldn't start");
    return 0;
  }
  if (length > (int64_t)UINT32_MAX) {
    fsh_wasm_say(error, size, "the module is larger than 4 GiB");
    return 0;
  }
  fsh_wasm_plugin *p = calloc(1, sizeof *p);
  if (!p || !(p->bytes = malloc(length ? (size_t)length : 1))) {
    fputs("out of memory\n", stderr);
    exit(101);
  }
  memcpy(p->bytes, data, (size_t)length);
  char why[256] = "";
  p->module = wasm_runtime_load(p->bytes, (uint32_t)length, why, sizeof why);
  if (!p->module) {
    fsh_wasm_say(error, size, why);
    free(p->bytes);
    free(p);
    return 0;
  }
  InstantiationArgs args;
  memset(&args, 0, sizeof args);
  args.default_stack_size = FSH_WASM_STACK;
  args.max_memory_pages = (uint32_t)pages;
  p->instance = wasm_runtime_instantiate_ex(p->module, &args, why, sizeof why);
  if (!p->instance) {
    fsh_wasm_say(error, size, why);
    wasm_runtime_unload(p->module);
    free(p->bytes);
    free(p);
    return 0;
  }
  // The runtime keeps a memory the module starts larger than the cap at its starting size.
  wasm_memory_inst_t memory = wasm_runtime_get_default_memory(p->instance);
  uint64_t start = memory ? wasm_memory_get_cur_page_count(memory) : 0;
  if (pages > 0 && start > (uint64_t)pages) {
    snprintf(error, (size_t)size, "the module starts with %llu pages of memory, more than maxMemoryPages, %lld", (unsigned long long)start, (long long)pages);
    fsh_rt_wasm_unload((int64_t)(intptr_t)p);
    return 0;
  }
  return (int64_t)(intptr_t)p;
}

static char fsh_wasm_letter(wasm_valkind_t kind) {
  switch (kind) {
    case WASM_I32: return 'i';
    case WASM_I64: return 'I';
    case WASM_F32: return 'f';
    case WASM_F64: return 'F';
    default: return '?';
  }
}

// The plugin's exported functions as `name NUL params NUL results NUL` for each, a type a letter:
// i i32, I i64, f f32, F f64, ? any other. Writes at most `size` bytes and gives the length all of
// them take, so a caller whose buffer was short asks again with a longer one.
int64_t fsh_rt_wasm_exports(int64_t plugin, uint8_t *out, int64_t size) {
  fsh_wasm_plugin *p = (fsh_wasm_plugin *)(intptr_t)plugin;
  int64_t at = 0;
  int32_t count = wasm_runtime_get_export_count(p->module);
#define FSH_WASM_PUT(c) do { if (at < size) out[at] = (uint8_t)(c); at++; } while (0)
  for (int32_t i = 0; i < count; i++) {
    wasm_export_t e;
    wasm_runtime_get_export_type(p->module, i, &e);
    if (e.kind != WASM_IMPORT_EXPORT_KIND_FUNC) continue;
    for (const char *c = e.name; *c; c++) FSH_WASM_PUT(*c);
    FSH_WASM_PUT(0);
    uint32_t params = wasm_func_type_get_param_count(e.u.func_type);
    for (uint32_t k = 0; k < params; k++) FSH_WASM_PUT(fsh_wasm_letter(wasm_func_type_get_param_valkind(e.u.func_type, k)));
    FSH_WASM_PUT(0);
    uint32_t results = wasm_func_type_get_result_count(e.u.func_type);
    for (uint32_t k = 0; k < results; k++) FSH_WASM_PUT(fsh_wasm_letter(wasm_func_type_get_result_valkind(e.u.func_type, k)));
    FSH_WASM_PUT(0);
  }
#undef FSH_WASM_PUT
  return at;
}

// Calls the exported function `name`, whose signature the caller has checked, with `count`
// arguments: kinds[i] is 0 for i32, 1 for i64, 2 for f32 and 3 for f64, its value in ints[i] or
// floats[i]. Its `results` results are written to ints and floats the same way. `fuel` bounds the
// instructions the call runs, -1 for no bound. Gives 0, or -1 with why the plugin trapped in
// `error`; the plugin can be called again after a trap.
int64_t fsh_rt_wasm_call(int64_t plugin, const char *name, const int64_t *kinds, const int64_t *ints, const double *floats, int64_t count, int64_t *outInts, double *outFloats, int64_t results, int64_t fuel, char *error, int64_t size) {
  fsh_wasm_plugin *p = (fsh_wasm_plugin *)(intptr_t)plugin;
  wasm_function_inst_t f = wasm_runtime_lookup_function(p->instance, name);
  if (!f) {
    fsh_wasm_say(error, size, "the plugin exports no such function");
    return -1;
  }
  wasm_val_t *args = calloc((size_t)count + 1, sizeof *args);
  wasm_val_t *outs = calloc((size_t)results + 1, sizeof *outs);
  if (!args || !outs) {
    fputs("out of memory\n", stderr);
    exit(101);
  }
  for (int64_t i = 0; i < count; i++) {
    switch (kinds[i]) {
      case 0: args[i].kind = WASM_I32; args[i].of.i32 = (int32_t)ints[i]; break;
      case 1: args[i].kind = WASM_I64; args[i].of.i64 = ints[i]; break;
      case 2: args[i].kind = WASM_F32; args[i].of.f32 = (float)floats[i]; break;
      default: args[i].kind = WASM_F64; args[i].of.f64 = floats[i]; break;
    }
  }
  // A call's own environment, made on the calling thread, which the runtime reads its native stack
  // bounds from.
  wasm_exec_env_t env = wasm_runtime_create_exec_env(p->instance, FSH_WASM_STACK);
  if (!env) {
    fsh_wasm_say(error, size, "the WebAssembly runtime couldn't make the call's stack");
    free(args);
    free(outs);
    return -1;
  }
  wasm_runtime_set_instruction_count_limit(env, (int)fuel);
  int64_t status = 0;
  if (!wasm_runtime_call_wasm_a(env, f, (uint32_t)results, outs, (uint32_t)count, args)) {
    const char *why = wasm_runtime_get_exception(p->instance);
    if (!why) why = "the call failed";
    if (strncmp(why, "Exception: ", 11) == 0) why += 11;
    if (strcmp(why, "instruction limit exceeded") == 0) why = "the plugin ran out of fuel";
    fsh_wasm_say(error, size, why);
    wasm_runtime_clear_exception(p->instance);
    status = -1;
  } else {
    for (int64_t i = 0; i < results; i++) {
      switch (outs[i].kind) {
        case WASM_I32: outInts[i] = outs[i].of.i32; break;
        case WASM_I64: outInts[i] = outs[i].of.i64; break;
        case WASM_F32: outFloats[i] = outs[i].of.f32; break;
        default: outFloats[i] = outs[i].of.f64; break;
      }
    }
  }
  wasm_runtime_destroy_exec_env(env);
  free(args);
  free(outs);
  return status;
}
