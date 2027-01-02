// `fishc build --pg-extension`: CLI flag registration, `.control` and `.sql` generation,
// `@pg` decorator and type mapping, refusal diagnostics, and end-to-end shared-library
// compilation + `dlopen` execution verifying `Pg_magic_func`, `pg_finfo_*`, Version-1 `Datum`
// functions, nullable `PG_ARGISNULL` / `PG_RETURN_NULL`, thrown errors, and panic-to-`ereport(ERROR)`.
import { spawnSync, which } from "std:child_process";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { commandNamed, flagsOf, usageOf } from "../../src/commands.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { buildLibrary } from "../../src/main.fsh";
import {
  PG_PANIC_HOOK,
  pgExtensionOf,
  type PgExtension,
} from "../../src/pgext.fsh";
import { hostTarget } from "../../src/target.fsh";
import { removed, same, scratch } from "./support.fsh";

const SAMPLE_EXT = `type Counter = i64;

@pg({ volatility: "immutable", parallel: "safe" })
export function add32(a: i32, b: i32): i32 {
  return a + b;
}

@pg
export function add64(a: Counter, b: Counter): Counter {
  return a + b;
}

@pg("scale_val")
export function scale(x: f64, factor: f64): f64 {
  return x * factor;
}

@pg
export function isEven(n: i64): boolean {
  return n % 2 === 0;
}

@pg
export function greet(name: string): string {
  return \`hello, \${name}!\`;
}

@pg
export function maybeDouble(n: i64 | null): i64 | null {
  if (n === null) return null;
  return n! * 2;
}

@pg
export function maybeGreet(name: string | null): string | null {
  if (name === null) return null;
  return \`hi, \${name!}!\`;
}

@pg
export function safeDiv(a: i64, b: i64): i64 throws Error {
  if (b === 0) throw new Error("division by zero");
  return a / b;
}

@pg
export function boom(n: i64): i64 {
  if (n === 0) panic("pg panic test");
  if (n < 0) panic("second pg panic");
  return n + 1;
}

@pg({ strict: false })
export function nonStrictGreet(name: string): string {
  return \`strictless: \${name}\`;
}

@pg
export function pageSlice(order: i32, limit: i32): i32 {
  return order + limit;
}

export function internalHelper(x: i64): i64 {
  return x * 3;
}
`;

function sampleExtension(): PgExtension {
  try {
    return pgExtensionOf(SAMPLE_EXT, "./sample_ext.fsh", "sample_ext", "1.2.0");
  } catch (e) {
    assert(false, `sample extension failed: ${e.message}`);
    return { fish: "", glue: "", sql: "", control: "", exports: [] };
  }
}

test("build command registers --pg-extension flag and usage", () => {
  const buildCmd = commandNamed("build");
  assert(buildCmd !== undefined, "build command exists");
  assert(
    flagsOf("build").includes("--pg-extension"),
    "--pg-extension is registered in build flags",
  );
  assert(
    usageOf("build").includes(
      "fishc build --pg-extension <file.fsh> [-o <dir>] [--release] [-g]",
    ),
    "build usage documents --pg-extension",
  );
});

test("pgExtensionOf generates valid .control, .sql, C glue, and Fish wrappers", () => {
  const made = sampleExtension();

  same(
    made.control,
    `# sample_ext extension
comment = 'sample_ext PostgreSQL extension built with Fish'
default_version = '1.2.0'
module_pathname = '$libdir/sample_ext'
relocatable = true
`,
    "generated .control file",
  );

  // Only @pg-decorated functions are exported when @pg is present.
  assert(
    !made.sql.includes("internalHelper"),
    "non-@pg export is excluded when @pg is used",
  );
  assert(
    made.sql.includes(
      'CREATE FUNCTION add32("a" integer, "b" integer)\nRETURNS integer\nAS \'MODULE_PATHNAME\', \'fishpg_add32\'\nLANGUAGE C STRICT IMMUTABLE PARALLEL SAFE;',
    ),
    "add32 SQL includes quoted params and STRICT IMMUTABLE PARALLEL SAFE",
  );
  assert(
    made.sql.includes(
      'CREATE FUNCTION scale_val("x" double precision, "factor" double precision)\nRETURNS double precision\nAS \'MODULE_PATHNAME\', \'fishpg_scale\'\nLANGUAGE C STRICT;',
    ),
    "@pg custom SQL name maps to fishpg_scale",
  );
  assert(
    made.sql.includes(
      'CREATE FUNCTION maybeDouble("n" bigint)\nRETURNS bigint\nAS \'MODULE_PATHNAME\', \'fishpg_maybeDouble\'\nLANGUAGE C;',
    ),
    "nullable parameter omits STRICT",
  );
  assert(
    made.sql.includes(
      'CREATE FUNCTION greet("name" text)\nRETURNS text\nAS \'MODULE_PATHNAME\', \'fishpg_greet\'\nLANGUAGE C STRICT;',
    ),
    "string maps to text",
  );
  assert(
    made.sql.includes(
      'CREATE FUNCTION pageSlice("order" integer, "limit" integer)\nRETURNS integer\nAS \'MODULE_PATHNAME\', \'fishpg_pageSlice\'\nLANGUAGE C STRICT;',
    ),
    "reserved SQL keyword parameter names are double-quoted",
  );

  // Verify C glue contains required Postgres V1 macros, memory context restore, PG_FREE_IF_COPY, and panic hook.
  assert(made.glue.includes("PG_MODULE_MAGIC;"), "glue emits PG_MODULE_MAGIC");
  assert(
    made.glue.includes("PG_FUNCTION_INFO_V1(fishpg_add32);"),
    "glue emits PG_FUNCTION_INFO_V1",
  );
  assert(
    made.glue.includes("PG_ARGISNULL(0)"),
    "glue checks PG_ARGISNULL for nullable params",
  );
  assert(
    made.glue.includes("PG_RETURN_NULL();"),
    "glue emits PG_RETURN_NULL for nullable returns",
  );
  assert(
    made.glue.includes("void fishpg_panicked(void)") &&
      made.glue.includes("fsh_rt_unwinding()") &&
      made.glue.includes("fsh_rt_unwind_clear();") &&
      made.glue.includes("ereport(ERROR,"),
    "glue converts Fish panics to ereport(ERROR) and clears unwind state",
  );
  assert(
    made.glue.includes("PG_TRY();") &&
      made.glue.includes("PG_CATCH();") &&
      made.glue.includes("text *volatile res = NULL;") &&
      made.glue.includes("MemoryContextSwitchTo(oldcontext);"),
    "glue guards cstring_to_text_with_len with volatile res and MemoryContextSwitchTo",
  );
  assert(
    made.glue.includes("PG_FREE_IF_COPY(t0, 0);"),
    "glue frees detoasted text inputs with PG_FREE_IF_COPY",
  );
  assert(
    made.glue.includes("ERRCODE_NULL_VALUE_NOT_ALLOWED"),
    "glue guards non-nullable params in non-STRICT functions",
  );
});

test("pgExtensionOf falls back to all exported functions when no @pg is present", () => {
  const src = `
export function plainAdd(a: i32, b: i32): i32 {
  return a + b;
}
function privateHelper(x: i32): i32 {
  return x;
}
`;
  let made: PgExtension = {
    fish: "",
    glue: "",
    sql: "",
    control: "",
    exports: [],
  };
  try {
    made = pgExtensionOf(src, "./plain.fsh", "plain", "0.1.0");
  } catch (e) {
    assert(false, `plain extension failed: ${e.message}`);
  }
  assert(made.exports.length === 1, "exports one function");
  same(made.exports[0]!.name, "plainAdd", "exports plainAdd");
  assert(
    !made.sql.includes("privateHelper"),
    "does not export non-exported function",
  );
});

function pgRefusal(src: string): string {
  try {
    pgExtensionOf(src, "./bad.fsh", "bad", "0.1.0");
  } catch (e) {
    return e.message;
  }
  return "";
}

test("pgExtensionOf refuses unsupported signatures cleanly", () => {
  assert(
    pgRefusal(`export function f<T>(x: T): T { return x; }`).includes(
      "generic",
    ),
    "refuses generic functions",
  );
  assert(
    pgRefusal(`export async function f(x: i64): Promise<i64> { return x; }`).includes(
      "async",
    ),
    "refuses async functions",
  );
  assert(
    pgRefusal(`export function f(x: i64 | string): i64 { return 0; }`).includes(
      "T | null",
    ),
    "refuses arbitrary unions",
  );
  assert(
    pgRefusal(`export function f(x: [i64, i64]): i64 { return 0; }`).includes(
      "scalar",
    ),
    "refuses tuples",
  );
  assert(
    pgRefusal(`function hidden(): i64 { return 1; }`).includes(
      "at least one function",
    ),
    "refuses files with no exports",
  );
});

const MOCK_POSTGRES_H = String.raw`#ifndef MOCK_POSTGRES_H
#define MOCK_POSTGRES_H
#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>
#include <stdarg.h>
#include <stdlib.h>
#include <string.h>

typedef uintptr_t Datum;

typedef struct {
  int32_t vl_len_;
  char vl_dat[1];
} text;

#define ERROR 21
#define ERRCODE_INTERNAL_ERROR 1001
#define ERRCODE_EXTERNAL_ROUTINE_EXCEPTION 1002
#define ERRCODE_OUT_OF_MEMORY 1003
#define ERRCODE_NULL_VALUE_NOT_ALLOWED 1004

typedef void *MemoryContext;
#define CurrentMemoryContext ((MemoryContext)0)
static inline MemoryContext MemoryContextSwitchTo(MemoryContext ctx) { return ctx; }

extern void mock_pg_ereport(int32_t code, const char *msg);

static inline int32_t mock_pg_set_code(int32_t *slot, int32_t c) {
  *slot = c;
  return c;
}

static inline const char *mock_pg_errmsg(const char *fmt, ...) {
  if (strcmp(fmt, "%s") == 0) {
    va_list ap;
    va_start(ap, fmt);
    const char *s = va_arg(ap, const char *);
    va_end(ap);
    return s ? s : "";
  }
  return fmt;
}

#define errcode(c) mock_pg_set_code(&_mock_code, (c))
#define errmsg(...) (_mock_msg = mock_pg_errmsg(__VA_ARGS__))
#define ereport(elevel, rest) do { int32_t _mock_code = 0; const char *_mock_msg = ""; rest; mock_pg_ereport(_mock_code, _mock_msg); } while (0)

#define PG_TRY() do {
#define PG_CATCH() } while (0); if (0) {
#define PG_END_TRY() }
#define FlushErrorState() ((void)0)

#define VARDATA_ANY(p) ((char *)((p)->vl_dat))
#define VARSIZE_ANY_EXHDR(p) ((size_t)((p)->vl_len_))

#endif
`;

const MOCK_FMGR_H = String.raw`#ifndef MOCK_FMGR_H
#define MOCK_FMGR_H
#include "postgres.h"

typedef struct {
  int len;
  int version;
  int funcmaxargs;
  int indexmaxkeys;
  int namedatalen;
  int float8byval;
} Pg_magic_struct;

#define PG_MODULE_MAGIC \
  const Pg_magic_struct *Pg_magic_func(void); \
  const Pg_magic_struct *Pg_magic_func(void) { \
    static const Pg_magic_struct Pg_magic_data = { \
      (int)sizeof(Pg_magic_struct), 1700, 100, 32, 64, 1 \
    }; \
    return &Pg_magic_data; \
  }

typedef struct {
  int api_version;
} Pg_finfo_record;

#define PG_FUNCTION_INFO_V1(funcname) \
  const Pg_finfo_record *pg_finfo_##funcname(void); \
  const Pg_finfo_record *pg_finfo_##funcname(void) { \
    static const Pg_finfo_record my_finfo = { 1 }; \
    return &my_finfo; \
  }

typedef struct {
  Datum value;
  bool isnull;
} NullableDatum;

typedef struct FunctionCallInfoBaseData {
  bool isnull;
  int16_t nargs;
  NullableDatum args[16];
} FunctionCallInfoBaseData;

typedef FunctionCallInfoBaseData *FunctionCallInfo;

#define PG_FUNCTION_ARGS FunctionCallInfo fcinfo
#define PG_ARGISNULL(n) (fcinfo->args[(n)].isnull)
#define PG_GETARG_INT16(n) ((int16_t)fcinfo->args[(n)].value)
#define PG_GETARG_INT32(n) ((int32_t)fcinfo->args[(n)].value)
#define PG_GETARG_INT64(n) ((int64_t)fcinfo->args[(n)].value)
#define PG_GETARG_BOOL(n) (fcinfo->args[(n)].value != 0)
#define PG_GETARG_TEXT_PP(n) ((text *)(uintptr_t)fcinfo->args[(n)].value)

static inline float mock_datum_to_f32(Datum d) {
  uint32_t u = (uint32_t)d;
  float f = 0.0f;
  memcpy(&f, &u, sizeof(f));
  return f;
}

static inline double mock_datum_to_f64(Datum d) {
  uint64_t u = (uint64_t)d;
  double f = 0.0;
  memcpy(&f, &u, sizeof(f));
  return f;
}

static inline Datum mock_f32_to_datum(float f) {
  uint32_t u = 0;
  memcpy(&u, &f, sizeof(f));
  return (Datum)u;
}

static inline Datum mock_f64_to_datum(double f) {
  uint64_t u = 0;
  memcpy(&u, &f, sizeof(f));
  return (Datum)u;
}

#define PG_GETARG_FLOAT4(n) mock_datum_to_f32(fcinfo->args[(n)].value)
#define PG_GETARG_FLOAT8(n) mock_datum_to_f64(fcinfo->args[(n)].value)

#define PG_RETURN_INT16(x) return (Datum)(intptr_t)(x)
#define PG_RETURN_INT32(x) return (Datum)(intptr_t)(x)
#define PG_RETURN_INT64(x) return (Datum)(intptr_t)(x)
#define PG_RETURN_FLOAT4(x) return mock_f32_to_datum(x)
#define PG_RETURN_FLOAT8(x) return mock_f64_to_datum(x)
#define PG_RETURN_BOOL(x) return (Datum)((x) ? 1 : 0)
#define PG_RETURN_TEXT_P(x) return (Datum)(uintptr_t)(x)
#define PG_RETURN_NULL() do { fcinfo->isnull = true; return (Datum)0; } while (0)
#define PG_RETURN_VOID() return (Datum)0
#define PG_FREE_IF_COPY(ptr, n) ((void)(ptr), (void)(n))

#endif
`;

const MOCK_BUILTINS_H = String.raw`#ifndef MOCK_BUILTINS_H
#define MOCK_BUILTINS_H
#include "postgres.h"

static inline text *cstring_to_text_with_len(const char *s, int len) {
  text *t = (text *)malloc(sizeof(int32_t) + (size_t)len + 1);
  if (!t) return NULL;
  t->vl_len_ = len;
  if (len > 0 && s) memcpy(t->vl_dat, s, (size_t)len);
  t->vl_dat[len] = '\0';
  return t;
}

#endif
`;

const HARNESS_C = String.raw`#include <dlfcn.h>
#include <setjmp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "postgres.h"
#include "fmgr.h"
#include "utils/builtins.h"

static jmp_buf g_err_jmp;
static int g_err_armed = 0;
static int32_t g_last_errcode = 0;
static char g_last_errmsg[1024];

void mock_pg_ereport(int32_t code, const char *msg) {
  g_last_errcode = code;
  if (msg) {
    strncpy(g_last_errmsg, msg, sizeof(g_last_errmsg) - 1);
    g_last_errmsg[sizeof(g_last_errmsg) - 1] = '\0';
  } else {
    g_last_errmsg[0] = '\0';
  }
  if (g_err_armed) {
    g_err_armed = 0;
    longjmp(g_err_jmp, 1);
  }
  fprintf(stderr, "unhandled ereport(%d): %s\n", code, g_last_errmsg);
  abort();
}

typedef const Pg_magic_struct *(*MagicFn)(void);
typedef const Pg_finfo_record *(*FinfoFn)(void);
typedef Datum (*V1Fn)(FunctionCallInfo);

static void check(int cond, const char *msg) {
  if (!cond) {
    fprintf(stderr, "FAIL: %s\n", msg);
    exit(1);
  }
}

int main(int argc, char **argv) {
  check(argc == 2, "expected library path");
  void *h = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
  if (!h) {
    fprintf(stderr, "dlopen failed: %s\n", dlerror());
    return 1;
  }

  MagicFn magic_fn = (MagicFn)dlsym(h, "Pg_magic_func");
  check(magic_fn != NULL, "Pg_magic_func found");
  const Pg_magic_struct *m = magic_fn();
  check(m->version == 1700 && m->float8byval == 1, "Pg_magic_struct fields valid");

  FinfoFn finfo_add32 = (FinfoFn)dlsym(h, "pg_finfo_fishpg_add32");
  check(finfo_add32 != NULL && finfo_add32()->api_version == 1, "pg_finfo_fishpg_add32 api_version == 1");

  V1Fn fn_add32 = (V1Fn)dlsym(h, "fishpg_add32");
  V1Fn fn_add64 = (V1Fn)dlsym(h, "fishpg_add64");
  V1Fn fn_scale = (V1Fn)dlsym(h, "fishpg_scale");
  V1Fn fn_isEven = (V1Fn)dlsym(h, "fishpg_isEven");
  V1Fn fn_greet = (V1Fn)dlsym(h, "fishpg_greet");
  V1Fn fn_maybeDouble = (V1Fn)dlsym(h, "fishpg_maybeDouble");
  V1Fn fn_maybeGreet = (V1Fn)dlsym(h, "fishpg_maybeGreet");
  V1Fn fn_safeDiv = (V1Fn)dlsym(h, "fishpg_safeDiv");
  V1Fn fn_boom = (V1Fn)dlsym(h, "fishpg_boom");
  V1Fn fn_nonStrictGreet = (V1Fn)dlsym(h, "fishpg_nonStrictGreet");
  typedef const char *(*UnwindingFn)(void);
  UnwindingFn fn_unwinding = (UnwindingFn)dlsym(h, "fsh_rt_unwinding");
  check(fn_add32 && fn_add64 && fn_scale && fn_isEven && fn_greet &&
        fn_maybeDouble && fn_maybeGreet && fn_safeDiv && fn_boom &&
        fn_nonStrictGreet && fn_unwinding,
        "all V1 symbols resolved");

  FunctionCallInfoBaseData fc;

  // 1. i32
  memset(&fc, 0, sizeof(fc));
  fc.nargs = 2;
  fc.args[0].value = (Datum)(intptr_t)20;
  fc.args[1].value = (Datum)(intptr_t)22;
  check((int32_t)fn_add32(&fc) == 42 && !fc.isnull, "add32(20, 22) == 42");

  // 2. i64
  memset(&fc, 0, sizeof(fc));
  fc.nargs = 2;
  fc.args[0].value = (Datum)(intptr_t)10000000000LL;
  fc.args[1].value = (Datum)(intptr_t)23456789LL;
  check((int64_t)fn_add64(&fc) == 10023456789LL, "add64 works");

  // 3. f64
  memset(&fc, 0, sizeof(fc));
  fc.nargs = 2;
  fc.args[0].value = mock_f64_to_datum(2.5);
  fc.args[1].value = mock_f64_to_datum(4.0);
  check(mock_datum_to_f64(fn_scale(&fc)) == 10.0, "scale(2.5, 4.0) == 10.0");

  // 4. boolean
  memset(&fc, 0, sizeof(fc));
  fc.nargs = 1;
  fc.args[0].value = (Datum)42;
  check(fn_isEven(&fc) == 1, "isEven(42) == true");
  fc.args[0].value = (Datum)41;
  check(fn_isEven(&fc) == 0, "isEven(41) == false");

  // 5. string -> text*
  memset(&fc, 0, sizeof(fc));
  fc.nargs = 1;
  text *arg_t = cstring_to_text_with_len("postgres", 8);
  fc.args[0].value = (Datum)(uintptr_t)arg_t;
  text *res_t = (text *)(uintptr_t)fn_greet(&fc);
  check(!fc.isnull && res_t != NULL && res_t->vl_len_ == 16 &&
        memcmp(res_t->vl_dat, "hello, postgres!", 16) == 0,
        "greet('postgres') == 'hello, postgres!'");
  free(arg_t);
  free(res_t);

  // 6. nullable i64 | null
  memset(&fc, 0, sizeof(fc));
  fc.nargs = 1;
  fc.args[0].isnull = true;
  (void)fn_maybeDouble(&fc);
  check(fc.isnull, "maybeDouble(NULL) returns NULL");

  memset(&fc, 0, sizeof(fc));
  fc.nargs = 1;
  fc.args[0].value = (Datum)21;
  check((int64_t)fn_maybeDouble(&fc) == 42 && !fc.isnull, "maybeDouble(21) == 42");

  // 7. nullable string | null
  memset(&fc, 0, sizeof(fc));
  fc.nargs = 1;
  fc.args[0].isnull = true;
  (void)fn_maybeGreet(&fc);
  check(fc.isnull, "maybeGreet(NULL) returns NULL");

  memset(&fc, 0, sizeof(fc));
  fc.nargs = 1;
  text *arg_t2 = cstring_to_text_with_len("fish", 4);
  fc.args[0].value = (Datum)(uintptr_t)arg_t2;
  text *res_t2 = (text *)(uintptr_t)fn_maybeGreet(&fc);
  check(!fc.isnull && res_t2 != NULL && res_t2->vl_len_ == 9 &&
        memcmp(res_t2->vl_dat, "hi, fish!", 9) == 0,
        "maybeGreet('fish') == 'hi, fish!'");
  free(arg_t2);
  free(res_t2);

  // 8. thrown Error -> ereport(ERROR)
  memset(&fc, 0, sizeof(fc));
  fc.nargs = 2;
  fc.args[0].value = (Datum)10;
  fc.args[1].value = (Datum)2;
  check((int64_t)fn_safeDiv(&fc) == 5, "safeDiv(10, 2) == 5");

  g_err_armed = 1;
  if (setjmp(g_err_jmp) == 0) {
    memset(&fc, 0, sizeof(fc));
    fc.nargs = 2;
    fc.args[0].value = (Datum)10;
    fc.args[1].value = (Datum)0;
    (void)fn_safeDiv(&fc);
    check(0, "safeDiv(10, 0) should have raised ereport");
  } else {
    check(g_last_errcode == ERRCODE_EXTERNAL_ROUTINE_EXCEPTION, "safeDiv errcode");
    check(strstr(g_last_errmsg, "division by zero") != NULL, "safeDiv errmsg");
  }

  // 9. Fish panic -> fishpg_panicked -> ereport(ERROR), process survives and unwind state clears
  g_err_armed = 1;
  if (setjmp(g_err_jmp) == 0) {
    memset(&fc, 0, sizeof(fc));
    fc.nargs = 1;
    fc.args[0].value = (Datum)0;
    (void)fn_boom(&fc);
    check(0, "boom(0) should have panicked into ereport");
  } else {
    check(g_last_errcode == ERRCODE_INTERNAL_ERROR, "panic errcode");
    check(strstr(g_last_errmsg, "pg panic test") != NULL, "panic reason preserved");
  }
  check(fn_unwinding() == NULL, "fsh_rt_unwinding() cleared after first caught panic");

  // Trigger a second distinct panic to verify unwind state is not poisoned.
  g_err_armed = 1;
  if (setjmp(g_err_jmp) == 0) {
    memset(&fc, 0, sizeof(fc));
    fc.nargs = 1;
    fc.args[0].value = (Datum)(intptr_t)(-1);
    (void)fn_boom(&fc);
    check(0, "boom(-1) should have panicked into ereport");
  } else {
    check(g_last_errcode == ERRCODE_INTERNAL_ERROR, "second panic errcode");
    check(strstr(g_last_errmsg, "second pg panic") != NULL, "second panic reason preserved");
  }
  check(fn_unwinding() == NULL, "fsh_rt_unwinding() cleared after second caught panic");

  // 10. @pg({ strict: false }) with non-nullable string param rejects SQL NULL via ereport(ERROR)
  g_err_armed = 1;
  if (setjmp(g_err_jmp) == 0) {
    memset(&fc, 0, sizeof(fc));
    fc.nargs = 1;
    fc.args[0].isnull = true;
    (void)fn_nonStrictGreet(&fc);
    check(0, "nonStrictGreet(NULL) should have raised ERRCODE_NULL_VALUE_NOT_ALLOWED");
  } else {
    check(g_last_errcode == ERRCODE_NULL_VALUE_NOT_ALLOWED, "non-strict null errcode");
    check(strstr(g_last_errmsg, "argument 1 must not be null") != NULL, "non-strict null errmsg");
  }

  // Verify the extension still works cleanly after catching panics and errors.
  memset(&fc, 0, sizeof(fc));
  fc.nargs = 2;
  fc.args[0].value = (Datum)(intptr_t)7;
  fc.args[1].value = (Datum)(intptr_t)8;
  check((int32_t)fn_add32(&fc) == 15, "add32 works after caught panic");

  dlclose(h);
  printf("OK\n");
  return 0;
}
`;

test("compiled Postgres extension dlopens and executes V1 Datum functions and panic recovery", () => {
  const dir = scratch("fish-pgext-");
  try {
    try {
      const mockInc = join(dir, "mock_inc");
      mkdirSync(join(mockInc, "utils"), { recursive: true });
      writeFileSync(join(mockInc, "postgres.h"), MOCK_POSTGRES_H);
      writeFileSync(join(mockInc, "fmgr.h"), MOCK_FMGR_H);
      writeFileSync(join(mockInc, "utils", "builtins.h"), MOCK_BUILTINS_H);

      const extSrc = join(dir, "sample_ext.fsh");
      writeFileSync(extSrc, SAMPLE_EXT);

      const made = pgExtensionOf(
        SAMPLE_EXT,
        "./sample_ext.fsh",
        "sample_ext",
        "1.0.0",
      );
      const entryPath = join(dir, "pgext_entry.fsh");
      const gluePath = join(dir, "pgext_glue.c");
      writeFileSync(entryPath, made.fish);
      writeFileSync(gluePath, made.glue);

      const suffix = process.platform === "darwin" ? "dylib" : "so";
      const libPath = join(dir, `sample_ext.${suffix}`);
      buildLibrary(
        cachedSession(),
        entryPath,
        libPath,
        "shared",
        false,
        "unwind",
        [],
        hostTarget(),
        false,
        gluePath,
        [`-I${mockInc}`],
        undefined,
        PG_PANIC_HOOK,
        undefined,
      );
      assert(existsSync(libPath), "compiled extension shared library exists");

      const harnessSrc = join(dir, "harness.c");
      const harnessBin = join(dir, "harness");
      writeFileSync(harnessSrc, HARNESS_C);
      const linkFlags =
        process.platform === "darwin"
          ? ["-I", mockInc, harnessSrc, "-o", harnessBin]
          : ["-rdynamic", "-I", mockInc, harnessSrc, "-ldl", "-o", harnessBin];
      const cc = spawnSync("clang", linkFlags);
      const decoder = new TextDecoder();
      assert(
        cc.status === 0,
        `clang harness failed: ${decoder.decode(cc.stderr)}`,
      );

      const run = spawnSync(harnessBin, [libPath]);
      const code = run.status ?? -1;
      assert(
        code === 0,
        `harness failed (status ${code}): stdout=${decoder.decode(run.stdout)} stderr=${decoder.decode(run.stderr)}`,
      );
      same(
        decoder.decode(run.stdout).trim(),
        "OK",
        "harness verified all calls",
      );
    } catch (e) {
      assert(false, `extension build/run failed: ${e.message}`);
    }
  } finally {
    removed(dir);
  }
});

test("compiles against real PostgreSQL server headers when pg_config is available", () => {
  const pgConfig = which("pg_config");
  if (pgConfig === undefined) return;
  const incRes = spawnSync(pgConfig!, ["--includedir-server"]);
  if (incRes.status !== 0) return;
  const decoder = new TextDecoder();
  const incServer = decoder.decode(incRes.stdout).trim();
  if (incServer.length === 0 || !existsSync(incServer)) return;

  let glueFlags: string[] = [`-I${incServer}`];
  const cppRes = spawnSync(pgConfig!, ["--cppflags"]);
  if (cppRes.status === 0) {
    const tokens = decoder
      .decode(cppRes.stdout)
      .trim()
      .split(/\s+/)
      .filter((s) => s.length > 0);
    let i: usize = 0;
    while (i < tokens.length) {
      if (tokens[i]! === "-isysroot" && i + 1 < tokens.length) {
        if (existsSync(tokens[i + 1]!)) {
          glueFlags.push(tokens[i]!);
          glueFlags.push(tokens[i + 1]!);
        }
        i += 2;
        continue;
      }
      glueFlags.push(tokens[i]!);
      i++;
    }
  }
  let bundleLoader: string | undefined = undefined;
  if (process.platform === "darwin") {
    const binRes = spawnSync(pgConfig!, ["--bindir"]);
    if (binRes.status === 0) {
      const pgBin = join(decoder.decode(binRes.stdout).trim(), "postgres");
      if (existsSync(pgBin)) bundleLoader = pgBin;
    }
  }

  const dir = scratch("fish-pgext-real-");
  try {
    try {
      const extSrc = join(dir, "real_ext.fsh");
      writeFileSync(extSrc, SAMPLE_EXT);
      const made = pgExtensionOf(
        SAMPLE_EXT,
        "./real_ext.fsh",
        "real_ext",
        "0.1.0",
      );
      const entryPath = join(dir, "pgext_entry.fsh");
      const gluePath = join(dir, "pgext_glue.c");
      writeFileSync(entryPath, made.fish);
      writeFileSync(gluePath, made.glue);

      const suffix = process.platform === "darwin" ? "dylib" : "so";
      const libPath = join(dir, `real_ext.${suffix}`);
      buildLibrary(
        cachedSession(),
        entryPath,
        libPath,
        "shared",
        false,
        "unwind",
        [],
        hostTarget(),
        false,
        gluePath,
        glueFlags,
        undefined,
        PG_PANIC_HOOK,
        bundleLoader,
      );
      assert(
        existsSync(libPath),
        "compiled real Postgres extension shared library exists",
      );
      writeFileSync(join(dir, "real_ext.control"), made.control);
      writeFileSync(join(dir, "real_ext--0.1.0.sql"), made.sql);
      assert(
        readFileSync(join(dir, "real_ext.control"), "utf8").includes(
          "module_pathname = '$libdir/real_ext'",
        ),
        "control file written",
      );
    } catch (e) {
      assert(false, `real Postgres build failed: ${e.message}`);
    }
  } finally {
    removed(dir);
  }
});
