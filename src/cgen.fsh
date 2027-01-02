// `--emit-c`: emits portable ISO C11 from a checked Fish program.
// Reaches every concrete instance from `main` (and `@init` functions), emits C11 type
// definitions in dependency order, forward declarations, function/method/closure bodies,
// and a C `main()` entry point. Signed integer operations avoid C undefined behavior via
// unsigned arithmetic and explicit overflow/division/shift checks. Unsupported constructs
// fail cleanly with a compile-time diagnostic at their source span.
import {
  bodyOf,
  statementsOf,
  type Instance,
  type InstanceId,
  type LocalId,
} from "./arenas.fsh";
import type { Checked } from "./check.fsh";
import { CompileError, type Source } from "./diag.fsh";
import { Hir, lowerInstance } from "./hir.fsh";
import type { LiteralValue, PatternInfo } from "./match.fsh";
import type {
  Declarator,
  Expr,
  MatchArm,
  ObjectProp,
  Pattern,
  Span,
  Stmt,
} from "./parser.fsh";
import {
  idOf,
  isFloat,
  isInteger,
  isNumeric,
  type ArrayType,
  type ClassType,
  type Field,
  type FixedType,
  type Integer,
  type LiteralType,
  type ObjectType,
  type Type,
  type Typing,
  type UnionType,
  type VariantType,
} from "./typing.fsh";

export type COptions = {
  src: string;
  file: string;
  sources: Source[];
  release: boolean;
  overflowChecks: boolean;
};

export type CModule = {
  c: string;
  warnings: CompileError[];
};

const C_RESERVED = new Set<string>([
  "auto",
  "break",
  "case",
  "char",
  "const",
  "continue",
  "default",
  "do",
  "double",
  "else",
  "enum",
  "extern",
  "float",
  "for",
  "goto",
  "if",
  "inline",
  "int",
  "long",
  "register",
  "restrict",
  "return",
  "short",
  "signed",
  "sizeof",
  "static",
  "struct",
  "switch",
  "typedef",
  "union",
  "unsigned",
  "void",
  "volatile",
  "while",
  "bool",
  "true",
  "false",
  "NULL",
  "main",
  "self",
  "stdin",
  "stdout",
  "stderr",
  "errno",
  "exit",
  "abort",
  "malloc",
  "calloc",
  "realloc",
  "free",
  "memcpy",
  "memmove",
  "memset",
  "memcmp",
  "strlen",
  "printf",
  "fprintf",
  "snprintf",
  "puts",
  "putchar",
  "fwrite",
  "fflush",
  "size_t",
  "intptr_t",
  "uintptr_t",
  "int8_t",
  "int16_t",
  "int32_t",
  "int64_t",
  "uint8_t",
  "uint16_t",
  "uint32_t",
  "uint64_t",
  "_Bool",
  "_Complex",
  "_Imaginary",
  "_Alignas",
  "_Alignof",
  "_Atomic",
  "_Generic",
  "_Noreturn",
  "_Static_assert",
  "_Thread_local",
]);

function sp(start: usize, end: usize): Span {
  return { start, end };
}

function pushAll(dst: Mut<string[]>, items: Ref<string[]>): void {
  for (let i: usize = 0; i < items.length; i++) {
    dst.push(items[i]!);
  }
}

// Sanitizes a Fish identifier into a safe C11 identifier fragment.
export function cIdent(raw: string): string {
  let out = "";
  for (let i: usize = 0; i < raw.length; i++) {
    const code = raw.charCodeAt(i);
    const isAlpha =
      (code >= 65 && code <= 90) || (code >= 97 && code <= 122) || code === 95;
    const isDigit = code >= 48 && code <= 57;
    if (isAlpha || (isDigit && i > 0)) {
      out += raw[i]!;
    } else if (isDigit) {
      out += `_${raw[i]!}`;
    } else {
      out += `_x${code.toString(16)}_`;
    }
  }
  if (out.length === 0) return "_v";
  if (
    C_RESERVED.has(out) ||
    out.startsWith("fsh_") ||
    out.startsWith("v_") ||
    out.startsWith("_")
  ) {
    return `v_${out}`;
  }
  return out;
}

// Formats a Fish string as a C11 string literal with byte-accurate length.
export function cStringLit(s: string): { lit: string; byteLen: usize } {
  const bytes = new TextEncoder().encode(s);
  let out = '"';
  let needBreak = false;
  for (let i: usize = 0; i < bytes.length; i++) {
    const b = bytes[i]!;
    if (needBreak) {
      const isHex =
        (b >= 48 && b <= 57) ||
        (b >= 65 && b <= 70) ||
        (b >= 97 && b <= 102);
      if (isHex) out += '""';
      needBreak = false;
    }
    if (b === 34) {
      out += '\\"';
    } else if (b === 92) {
      out += "\\\\";
    } else if (b === 63) {
      out += "\\?";
    } else if (b === 10) {
      out += "\\n";
    } else if (b === 13) {
      out += "\\r";
    } else if (b === 9) {
      out += "\\t";
    } else if (b >= 32 && b <= 126) {
      out += String.fromCharCode(b as u16);
    } else {
      const hex = (b as i64).toString(16).padStart(2, "0");
      out += `\\x${hex}`;
      needBreak = true;
    }
  }
  out += '"';
  return { lit: out, byteLen: bytes.length };
}

type IntSpec = {
  fish: Integer;
  cType: string;
  uType: string;
  bits: i64;
  bitsExpr: string;
  maskExpr: string;
  signed: boolean;
  minExpr: string;
  maxExpr: string;
};

const INT_SPECS: IntSpec[] = [
  {
    fish: "i8",
    cType: "int8_t",
    uType: "uint8_t",
    bits: 8,
    bitsExpr: "8",
    maskExpr: "7u",
    signed: true,
    minExpr: "INT8_MIN",
    maxExpr: "INT8_MAX",
  },
  {
    fish: "i16",
    cType: "int16_t",
    uType: "uint16_t",
    bits: 16,
    bitsExpr: "16",
    maskExpr: "15u",
    signed: true,
    minExpr: "INT16_MIN",
    maxExpr: "INT16_MAX",
  },
  {
    fish: "i32",
    cType: "int32_t",
    uType: "uint32_t",
    bits: 32,
    bitsExpr: "32",
    maskExpr: "31u",
    signed: true,
    minExpr: "INT32_MIN",
    maxExpr: "INT32_MAX",
  },
  {
    fish: "i64",
    cType: "int64_t",
    uType: "uint64_t",
    bits: 64,
    bitsExpr: "64",
    maskExpr: "63u",
    signed: true,
    minExpr: "INT64_MIN",
    maxExpr: "INT64_MAX",
  },
  {
    fish: "isize",
    cType: "intptr_t",
    uType: "uintptr_t",
    bits: 64,
    bitsExpr: "((intptr_t)(sizeof(intptr_t) * 8))",
    maskExpr: "((unsigned)(sizeof(intptr_t) * 8 - 1))",
    signed: true,
    minExpr: "INTPTR_MIN",
    maxExpr: "INTPTR_MAX",
  },
  {
    fish: "u8",
    cType: "uint8_t",
    uType: "uint8_t",
    bits: 8,
    bitsExpr: "8",
    maskExpr: "7u",
    signed: false,
    minExpr: "0",
    maxExpr: "UINT8_MAX",
  },
  {
    fish: "u16",
    cType: "uint16_t",
    uType: "uint16_t",
    bits: 16,
    bitsExpr: "16",
    maskExpr: "15u",
    signed: false,
    minExpr: "0",
    maxExpr: "UINT16_MAX",
  },
  {
    fish: "u32",
    cType: "uint32_t",
    uType: "uint32_t",
    bits: 32,
    bitsExpr: "32",
    maskExpr: "31u",
    signed: false,
    minExpr: "0",
    maxExpr: "UINT32_MAX",
  },
  {
    fish: "u64",
    cType: "uint64_t",
    uType: "uint64_t",
    bits: 64,
    bitsExpr: "64",
    maskExpr: "63u",
    signed: false,
    minExpr: "0",
    maxExpr: "UINT64_MAX",
  },
  {
    fish: "usize",
    cType: "size_t",
    uType: "size_t",
    bits: 64,
    bitsExpr: "(sizeof(size_t) * 8)",
    maskExpr: "((unsigned)(sizeof(size_t) * 8 - 1))",
    signed: false,
    minExpr: "0",
    maxExpr: "SIZE_MAX",
  },
];

function intSpecOf(t: Type): IntSpec | undefined {
  if (typeof t !== "string") return undefined;
  for (let i: usize = 0; i < INT_SPECS.length; i++) {
    if (INT_SPECS[i]!.fish === t) return INT_SPECS[i]!.clone();
  }
  return undefined;
}

function formatFloatC(v: f64): string {
  if (Number.isNaN(v)) return "(0.0 / 0.0)";
  if (!Number.isFinite(v)) return v > 0 ? "(1.0 / 0.0)" : "(-1.0 / 0.0)";
  const s = `${v}`;
  if (s.includes(".") || s.includes("e") || s.includes("E")) return s;
  return `${s}.0`;
}

function emitPrelude(overflowChecks: boolean): string {
  let lines: string[] = [
    "/* Generated by fishc --emit-c (ISO C11) */",
    "#include <stdint.h>",
    "#include <stdbool.h>",
    "#include <stddef.h>",
    "#include <stdio.h>",
    "#include <stdlib.h>",
    "#include <string.h>",
    "#include <inttypes.h>",
    "#include <math.h>",
    "",
    "#if defined(__GNUC__) || defined(__clang__)",
    "#define FSH_MAYBE_UNUSED __attribute__((unused))",
    "#else",
    "#define FSH_MAYBE_UNUSED",
    "#endif",
    "",
    "FSH_MAYBE_UNUSED static _Noreturn void fsh_panic(const char *msg) {",
    '  fprintf(stderr, "panic: %s\\n", msg);',
    "  exit(101);",
    "}",
    "",
    "FSH_MAYBE_UNUSED static inline void *fsh_alloc(size_t n) {",
    "  void *p = malloc(n == 0 ? 1 : n);",
    '  if (p == NULL) fsh_panic("out of memory");',
    "  return p;",
    "}",
    "",
    "FSH_MAYBE_UNUSED static inline void *fsh_realloc(void *p, size_t n) {",
    "  void *q = realloc(p, n == 0 ? 1 : n);",
    '  if (q == NULL) fsh_panic("out of memory");',
    "  return q;",
    "}",
    "",
    "FSH_MAYBE_UNUSED static inline size_t fsh_bounds(int64_t idx, size_t len) {",
    '  if (idx < 0 || (uint64_t)idx >= (uint64_t)len) fsh_panic("index out of bounds");',
    "  return (size_t)idx;",
    "}",
    "",
    "typedef struct { const char *data; size_t len; } fsh_str;",
    "",
    "FSH_MAYBE_UNUSED static inline fsh_str fsh_str_lit(const char *s, size_t len) {",
    "  fsh_str r = { s, len };",
    "  return r;",
    "}",
    "",
    "FSH_MAYBE_UNUSED static inline bool fsh_str_eq(fsh_str a, fsh_str b) {",
    "  return a.len == b.len && (a.len == 0 || memcmp(a.data, b.data, a.len) == 0);",
    "}",
    "",
    "FSH_MAYBE_UNUSED static inline int fsh_str_cmp(fsh_str a, fsh_str b) {",
    "  size_t n = a.len < b.len ? a.len : b.len;",
    "  int c = n == 0 ? 0 : memcmp(a.data, b.data, n);",
    "  if (c != 0) return c;",
    "  return a.len < b.len ? -1 : (a.len > b.len ? 1 : 0);",
    "}",
    "",
    "FSH_MAYBE_UNUSED static inline fsh_str fsh_str_concat(fsh_str a, fsh_str b) {",
    '  if (a.len > SIZE_MAX - 1 || b.len > (SIZE_MAX - 1) - a.len) fsh_panic("allocation overflow");',
    "  size_t n = a.len + b.len;",
    "  char *buf = (char *)fsh_alloc(n + 1);",
    "  if (a.len > 0) memcpy(buf, a.data, a.len);",
    "  if (b.len > 0) memcpy(buf + a.len, b.data, b.len);",
    "  buf[n] = '\\0';",
    "  fsh_str r = { buf, n };",
    "  return r;",
    "}",
    "",
    "FSH_MAYBE_UNUSED static inline fsh_str fsh_str_slice(fsh_str s, int64_t start, int64_t end) {",
    "  int64_t len = (int64_t)s.len;",
    "  if (start < 0) start += len;",
    "  if (end < 0) end += len;",
    "  if (start < 0) start = 0;",
    "  if (end < 0) end = 0;",
    "  if (start > len) start = len;",
    "  if (end > len) end = len;",
    '  if (end <= start) return fsh_str_lit("", 0);',
    "  size_t n = (size_t)(end - start);",
    "  char *buf = (char *)fsh_alloc(n + 1);",
    "  memcpy(buf, s.data + start, n);",
    "  buf[n] = '\\0';",
    "  fsh_str r = { buf, n };",
    "  return r;",
    "}",
    "",
    "FSH_MAYBE_UNUSED static inline fsh_str fsh_str_substring(fsh_str s, int64_t start, int64_t end) {",
    "  int64_t len = (int64_t)s.len;",
    "  if (start < 0) start = 0;",
    "  if (end < 0) end = 0;",
    "  if (start > len) start = len;",
    "  if (end > len) end = len;",
    "  if (start > end) { int64_t tmp = start; start = end; end = tmp; }",
    "  return fsh_str_slice(s, start, end);",
    "}",
    "",
    "FSH_MAYBE_UNUSED static inline fsh_str fsh_str_char_at(fsh_str s, int64_t idx) {",
    '  if (idx < 0 || (size_t)idx >= s.len) return fsh_str_lit("", 0);',
    "  char *buf = (char *)fsh_alloc(2);",
    "  buf[0] = s.data[idx];",
    "  buf[1] = '\\0';",
    "  fsh_str r = { buf, 1 };",
    "  return r;",
    "}",
    "",
    "FSH_MAYBE_UNUSED static inline int64_t fsh_str_index_of(fsh_str s, fsh_str needle) {",
    "  if (needle.len == 0) return 0;",
    "  if (needle.len > s.len) return -1;",
    "  size_t limit = s.len - needle.len;",
    "  for (size_t i = 0; i <= limit; i++) {",
    "    if (memcmp(s.data + i, needle.data, needle.len) == 0) return (int64_t)i;",
    "  }",
    "  return -1;",
    "}",
    "",
    "FSH_MAYBE_UNUSED static inline bool fsh_str_includes(fsh_str s, fsh_str needle) {",
    "  return fsh_str_index_of(s, needle) >= 0;",
    "}",
    "",
    "FSH_MAYBE_UNUSED static inline bool fsh_str_starts_with(fsh_str s, fsh_str prefix) {",
    "  return prefix.len <= s.len && (prefix.len == 0 || memcmp(s.data, prefix.data, prefix.len) == 0);",
    "}",
    "",
    "FSH_MAYBE_UNUSED static inline bool fsh_str_ends_with(fsh_str s, fsh_str suffix) {",
    "  return suffix.len <= s.len && (suffix.len == 0 || memcmp(s.data + (s.len - suffix.len), suffix.data, suffix.len) == 0);",
    "}",
    "",
    "FSH_MAYBE_UNUSED static inline fsh_str fsh_str_trim(fsh_str s) {",
    "  size_t a = 0;",
    "  size_t b = s.len;",
    "  while (a < b && (s.data[a] == ' ' || s.data[a] == '\\t' || s.data[a] == '\\n' || s.data[a] == '\\r')) a++;",
    "  while (b > a && (s.data[b - 1] == ' ' || s.data[b - 1] == '\\t' || s.data[b - 1] == '\\n' || s.data[b - 1] == '\\r')) b--;",
    "  return fsh_str_slice(s, (int64_t)a, (int64_t)b);",
    "}",
    "",
    "FSH_MAYBE_UNUSED static inline fsh_str fsh_str_to_upper(fsh_str s) {",
    "  char *buf = (char *)fsh_alloc(s.len + 1);",
    "  for (size_t i = 0; i < s.len; i++) {",
    "    char c = s.data[i];",
    "    buf[i] = (c >= 'a' && c <= 'z') ? (char)(c - 32) : c;",
    "  }",
    "  buf[s.len] = '\\0';",
    "  fsh_str r = { buf, s.len };",
    "  return r;",
    "}",
    "",
    "FSH_MAYBE_UNUSED static inline fsh_str fsh_str_to_lower(fsh_str s) {",
    "  char *buf = (char *)fsh_alloc(s.len + 1);",
    "  for (size_t i = 0; i < s.len; i++) {",
    "    char c = s.data[i];",
    "    buf[i] = (c >= 'A' && c <= 'Z') ? (char)(c + 32) : c;",
    "  }",
    "  buf[s.len] = '\\0';",
    "  fsh_str r = { buf, s.len };",
    "  return r;",
    "}",
    "",
    "FSH_MAYBE_UNUSED static inline fsh_str fsh_str_repeat(fsh_str s, int64_t count) {",
    '  if (count < 0) fsh_panic("invalid repeat count");',
    '  if (count == 0 || s.len == 0) return fsh_str_lit("", 0);',
    "  size_t cnt = (size_t)count;",
    '  if (cnt > (SIZE_MAX - 1) / s.len) fsh_panic("allocation overflow");',
    "  size_t total = s.len * cnt;",
    "  char *buf = (char *)fsh_alloc(total + 1);",
    "  for (size_t i = 0; i < cnt; i++) memcpy(buf + (i * s.len), s.data, s.len);",
    "  buf[total] = '\\0';",
    "  fsh_str r = { buf, total };",
    "  return r;",
    "}",
    "",
    "FSH_MAYBE_UNUSED static inline fsh_str fsh_i64_to_str(int64_t v) {",
    "  char tmp[32];",
    '  int n = snprintf(tmp, sizeof(tmp), "%lld", (long long)v);',
    "  if (n < 0) n = 0;",
    "  char *buf = (char *)fsh_alloc((size_t)n + 1);",
    "  memcpy(buf, tmp, (size_t)n);",
    "  buf[n] = '\\0';",
    "  fsh_str r = { buf, (size_t)n };",
    "  return r;",
    "}",
    "",
    "FSH_MAYBE_UNUSED static inline fsh_str fsh_u64_to_str(uint64_t v) {",
    "  char tmp[32];",
    '  int n = snprintf(tmp, sizeof(tmp), "%llu", (unsigned long long)v);',
    "  if (n < 0) n = 0;",
    "  char *buf = (char *)fsh_alloc((size_t)n + 1);",
    "  memcpy(buf, tmp, (size_t)n);",
    "  buf[n] = '\\0';",
    "  fsh_str r = { buf, (size_t)n };",
    "  return r;",
    "}",
    "",
    "FSH_MAYBE_UNUSED static inline fsh_str fsh_f64_to_str(double v) {",
    '  if (v != v) return fsh_str_lit("NaN", 3);',
    '  if (v > 1.7976931348623157e+308) return fsh_str_lit("Infinity", 8);',
    '  if (v < -1.7976931348623157e+308) return fsh_str_lit("-Infinity", 9);',
    "  if (v == 0.0) v = 0.0;",
    "  char tmp[64];",
    '  int n = snprintf(tmp, sizeof(tmp), "%.15g", v);',
    "  if (n < 0) n = 0;",
    "  char *buf = (char *)fsh_alloc((size_t)n + 1);",
    "  memcpy(buf, tmp, (size_t)n);",
    "  buf[n] = '\\0';",
    "  fsh_str r = { buf, (size_t)n };",
    "  return r;",
    "}",
    "",
    "FSH_MAYBE_UNUSED static inline fsh_str fsh_bool_to_str(bool v) {",
    '  return v ? fsh_str_lit("true", 4) : fsh_str_lit("false", 5);',
    "}",
    "",
    "FSH_MAYBE_UNUSED static inline void fsh_print_str(FILE *fp, fsh_str s) {",
    "  if (s.len > 0) (void)fwrite(s.data, 1, s.len, fp);",
    "}",
    "",
    "FSH_MAYBE_UNUSED static inline int fsh_cmp_i64_u64(int64_t a, uint64_t b) {",
    "  if (a < 0) return -1;",
    "  uint64_t ua = (uint64_t)a;",
    "  return ua < b ? -1 : (ua > b ? 1 : 0);",
    "}",
    "",
    "FSH_MAYBE_UNUSED static inline double fsh_fmod(double a, double b) {",
    "  return fmod(a, b);",
    "}",
    "",
    "FSH_MAYBE_UNUSED static inline double fsh_floor(double x) {",
    "  if (x != x || x >= 4503599627370496.0 || x <= -4503599627370496.0) return x;",
    "  int64_t i = (int64_t)x;",
    "  return x < (double)i ? (double)(i - 1) : (double)i;",
    "}",
    "",
    "FSH_MAYBE_UNUSED static inline double fsh_ceil(double x) {",
    "  if (x != x || x >= 4503599627370496.0 || x <= -4503599627370496.0) return x;",
    "  int64_t i = (int64_t)x;",
    "  return x > (double)i ? (double)(i + 1) : (double)i;",
    "}",
    "",
    "FSH_MAYBE_UNUSED static inline double fsh_trunc(double x) {",
    "  if (x != x || x >= 4503599627370496.0 || x <= -4503599627370496.0) return x;",
    "  int64_t i = (int64_t)x;",
    "  return (i == 0 && x < 0.0) ? -0.0 : (double)i;",
    "}",
    "",
  ];

  // Emit UB-free integer arithmetic helpers for all sized integer types.
  for (const spec of INT_SPECS) {
    const fn = spec.fish;
    const T = spec.cType;
    const U = spec.uType;
    if (spec.signed) {
      if (overflowChecks) {
        if (spec.bits < 64) {
          pushAll(lines, [
            `FSH_MAYBE_UNUSED static inline ${T} fsh_add_${fn}(${T} a, ${T} b) {`,
            `  int64_t r = (int64_t)a + (int64_t)b;`,
            `  if (r < ${spec.minExpr} || r > ${spec.maxExpr}) fsh_panic("integer overflow");`,
            `  return (${T})r;`,
            `}`,
            `FSH_MAYBE_UNUSED static inline ${T} fsh_sub_${fn}(${T} a, ${T} b) {`,
            `  int64_t r = (int64_t)a - (int64_t)b;`,
            `  if (r < ${spec.minExpr} || r > ${spec.maxExpr}) fsh_panic("integer overflow");`,
            `  return (${T})r;`,
            `}`,
            `FSH_MAYBE_UNUSED static inline ${T} fsh_mul_${fn}(${T} a, ${T} b) {`,
            `  int64_t r = (int64_t)a * (int64_t)b;`,
            `  if (r < ${spec.minExpr} || r > ${spec.maxExpr}) fsh_panic("integer overflow");`,
            `  return (${T})r;`,
            `}`,
          ]);
        } else {
          pushAll(lines, [
            `FSH_MAYBE_UNUSED static inline ${T} fsh_add_${fn}(${T} a, ${T} b) {`,
            `  ${U} ur = (${U})a + (${U})b;`,
            `  ${T} r = (${T})ur;`,
            `  if (((a ^ r) & (b ^ r)) < 0) fsh_panic("integer overflow");`,
            `  return r;`,
            `}`,
            `FSH_MAYBE_UNUSED static inline ${T} fsh_sub_${fn}(${T} a, ${T} b) {`,
            `  ${U} ur = (${U})a - (${U})b;`,
            `  ${T} r = (${T})ur;`,
            `  if (((a ^ b) & (a ^ r)) < 0) fsh_panic("integer overflow");`,
            `  return r;`,
            `}`,
            `FSH_MAYBE_UNUSED static inline ${T} fsh_mul_${fn}(${T} a, ${T} b) {`,
            `  if (a > 0) {`,
            `    if (b > 0) { if (a > ${spec.maxExpr} / b) fsh_panic("integer overflow"); }`,
            `    else if (b < 0) { if (b < ${spec.minExpr} / a) fsh_panic("integer overflow"); }`,
            `  } else if (a < 0) {`,
            `    if (b > 0) { if (a < ${spec.minExpr} / b) fsh_panic("integer overflow"); }`,
            `    else if (b < 0) { if (b < ${spec.maxExpr} / a) fsh_panic("integer overflow"); }`,
            `  }`,
            `  return (${T})((${U})a * (${U})b);`,
            `}`,
          ]);
        }
        pushAll(lines, [
          `FSH_MAYBE_UNUSED static inline ${T} fsh_neg_${fn}(${T} a) {`,
          `  if (a == ${spec.minExpr}) fsh_panic("integer overflow");`,
          `  return (${T})((${U})0 - (${U})a);`,
          `}`,
          `FSH_MAYBE_UNUSED static inline ${T} fsh_div_${fn}(${T} a, ${T} b) {`,
          `  if (b == 0) fsh_panic("division by zero");`,
          `  if (a == ${spec.minExpr} && b == -1) fsh_panic("integer overflow");`,
          `  return (${T})(a / b);`,
          `}`,
          `FSH_MAYBE_UNUSED static inline ${T} fsh_mod_${fn}(${T} a, ${T} b) {`,
          `  if (b == 0) fsh_panic("division by zero");`,
          `  if (a == ${spec.minExpr} && b == -1) fsh_panic("integer overflow");`,
          `  return (${T})(a % b);`,
          `}`,
          `FSH_MAYBE_UNUSED static inline ${T} fsh_shl_${fn}(${T} a, ${T} b) {`,
          `  if (b < 0 || b >= ${spec.bitsExpr}) fsh_panic("shift overflow");`,
          `  return (${T})((${U})a << (unsigned)b);`,
          `}`,
          `FSH_MAYBE_UNUSED static inline ${T} fsh_shr_${fn}(${T} a, ${T} b) {`,
          `  if (b < 0 || b >= ${spec.bitsExpr}) fsh_panic("shift overflow");`,
          `  ${U} ua = (${U})a;`,
          `  unsigned s = (unsigned)b;`,
          `  if (a >= 0 || s == 0) return (${T})(ua >> s);`,
          `  ${U} full = (${U})~(${U})0;`,
          `  return (${T})((ua >> s) | (${U})~(full >> s));`,
          `}`,
          `FSH_MAYBE_UNUSED static inline ${T} fsh_ushr_${fn}(${T} a, ${T} b) {`,
          `  if (b < 0 || b >= ${spec.bitsExpr}) fsh_panic("shift overflow");`,
          `  return (${T})((${U})a >> (unsigned)b);`,
          `}`,
        ]);
      } else {
        const mulExpr =
          spec.bits <= 16
            ? `(${T})((uint32_t)(${U})a * (uint32_t)(${U})b)`
            : `(${T})((${U})a * (${U})b)`;
        pushAll(lines, [
          `FSH_MAYBE_UNUSED static inline ${T} fsh_add_${fn}(${T} a, ${T} b) { return (${T})((${U})a + (${U})b); }`,
          `FSH_MAYBE_UNUSED static inline ${T} fsh_sub_${fn}(${T} a, ${T} b) { return (${T})((${U})a - (${U})b); }`,
          `FSH_MAYBE_UNUSED static inline ${T} fsh_mul_${fn}(${T} a, ${T} b) { return ${mulExpr}; }`,
          `FSH_MAYBE_UNUSED static inline ${T} fsh_neg_${fn}(${T} a) { return (${T})((${U})0 - (${U})a); }`,
          `FSH_MAYBE_UNUSED static inline ${T} fsh_div_${fn}(${T} a, ${T} b) {`,
          `  if (b == 0) fsh_panic("division by zero");`,
          `  if (a == ${spec.minExpr} && b == -1) return ${spec.minExpr};`,
          `  return (${T})(a / b);`,
          `}`,
          `FSH_MAYBE_UNUSED static inline ${T} fsh_mod_${fn}(${T} a, ${T} b) {`,
          `  if (b == 0) fsh_panic("division by zero");`,
          `  if (a == ${spec.minExpr} && b == -1) return 0;`,
          `  return (${T})(a % b);`,
          `}`,
          `FSH_MAYBE_UNUSED static inline ${T} fsh_shl_${fn}(${T} a, ${T} b) {`,
          `  unsigned s = (unsigned)b & ${spec.maskExpr};`,
          `  return (${T})((${U})a << s);`,
          `}`,
          `FSH_MAYBE_UNUSED static inline ${T} fsh_shr_${fn}(${T} a, ${T} b) {`,
          `  unsigned s = (unsigned)b & ${spec.maskExpr};`,
          `  ${U} ua = (${U})a;`,
          `  if (a >= 0 || s == 0) return (${T})(ua >> s);`,
          `  ${U} full = (${U})~(${U})0;`,
          `  return (${T})((ua >> s) | (${U})~(full >> s));`,
          `}`,
          `FSH_MAYBE_UNUSED static inline ${T} fsh_ushr_${fn}(${T} a, ${T} b) {`,
          `  unsigned s = (unsigned)b & ${spec.maskExpr};`,
          `  return (${T})((${U})a >> s);`,
          `}`,
        ]);
      }
    } else {
      const uMulExpr =
        spec.bits <= 16
          ? `(${T})((uint32_t)a * (uint32_t)b)`
          : `(${T})(a * b)`;
      if (overflowChecks) {
        pushAll(lines, [
          `FSH_MAYBE_UNUSED static inline ${T} fsh_add_${fn}(${T} a, ${T} b) {`,
          `  ${T} r = (${T})(a + b);`,
          `  if (r < a) fsh_panic("integer overflow");`,
          `  return r;`,
          `}`,
          `FSH_MAYBE_UNUSED static inline ${T} fsh_sub_${fn}(${T} a, ${T} b) {`,
          `  if (a < b) fsh_panic("integer overflow");`,
          `  return (${T})(a - b);`,
          `}`,
          `FSH_MAYBE_UNUSED static inline ${T} fsh_mul_${fn}(${T} a, ${T} b) {`,
          `  if (b != 0 && a > (${T})(${spec.maxExpr} / b)) fsh_panic("integer overflow");`,
          `  return ${uMulExpr};`,
          `}`,
          `FSH_MAYBE_UNUSED static inline ${T} fsh_div_${fn}(${T} a, ${T} b) {`,
          `  if (b == 0) fsh_panic("division by zero");`,
          `  return (${T})(a / b);`,
          `}`,
          `FSH_MAYBE_UNUSED static inline ${T} fsh_mod_${fn}(${T} a, ${T} b) {`,
          `  if (b == 0) fsh_panic("division by zero");`,
          `  return (${T})(a % b);`,
          `}`,
          `FSH_MAYBE_UNUSED static inline ${T} fsh_shl_${fn}(${T} a, ${T} b) {`,
          `  if (b >= ${spec.bitsExpr}) fsh_panic("shift overflow");`,
          `  return (${T})(a << (unsigned)b);`,
          `}`,
          `FSH_MAYBE_UNUSED static inline ${T} fsh_shr_${fn}(${T} a, ${T} b) {`,
          `  if (b >= ${spec.bitsExpr}) fsh_panic("shift overflow");`,
          `  return (${T})(a >> (unsigned)b);`,
          `}`,
          `FSH_MAYBE_UNUSED static inline ${T} fsh_ushr_${fn}(${T} a, ${T} b) {`,
          `  if (b >= ${spec.bitsExpr}) fsh_panic("shift overflow");`,
          `  return (${T})(a >> (unsigned)b);`,
          `}`,
        ]);
      } else {
        pushAll(lines, [
          `FSH_MAYBE_UNUSED static inline ${T} fsh_add_${fn}(${T} a, ${T} b) { return (${T})(a + b); }`,
          `FSH_MAYBE_UNUSED static inline ${T} fsh_sub_${fn}(${T} a, ${T} b) { return (${T})(a - b); }`,
          `FSH_MAYBE_UNUSED static inline ${T} fsh_mul_${fn}(${T} a, ${T} b) { return ${uMulExpr}; }`,
          `FSH_MAYBE_UNUSED static inline ${T} fsh_div_${fn}(${T} a, ${T} b) {`,
          `  if (b == 0) fsh_panic("division by zero");`,
          `  return (${T})(a / b);`,
          `}`,
          `FSH_MAYBE_UNUSED static inline ${T} fsh_mod_${fn}(${T} a, ${T} b) {`,
          `  if (b == 0) fsh_panic("division by zero");`,
          `  return (${T})(a % b);`,
          `}`,
          `FSH_MAYBE_UNUSED static inline ${T} fsh_shl_${fn}(${T} a, ${T} b) {`,
          `  return (${T})(a << ((unsigned)b & ${spec.maskExpr}));`,
          `}`,
          `FSH_MAYBE_UNUSED static inline ${T} fsh_shr_${fn}(${T} a, ${T} b) {`,
          `  return (${T})(a >> ((unsigned)b & ${spec.maskExpr}));`,
          `}`,
          `FSH_MAYBE_UNUSED static inline ${T} fsh_ushr_${fn}(${T} a, ${T} b) {`,
          `  return (${T})(a >> ((unsigned)b & ${spec.maskExpr}));`,
          `}`,
        ]);
      }
    }
  }
  lines.push("");
  return lines.join("\n");
}

type JumpLabels = {
  breakLabel: string;
  continueLabel: string | undefined;
};

type ClosureSig = {
  id: usize;
  name: string;
  params: Type[];
  returns: Type;
};

// Emits portable C11 for a checked Fish program.
/** @throws {CompileError} */
export function emitC(checked: Checked, options: COptions): CModule {
  let emitter = new CEmitter(checked, options);
  const c = emitter.emit();
  return { c, warnings: [] };
}

class CEmitter {
  checked: Checked;
  options: COptions;
  reachable: InstanceId[] = [];
  reachableSet = new Set<InstanceId>();
  fnNames = new Map<InstanceId, string>();
  takenFnNames = new Set<string>();

  // Type emission state (topological order).
  emittedTypes = new Set<string>();
  emittingTypes = new Set<string>();
  typeDecls: string[] = [];
  closureSigs = new Map<string, ClosureSig>();
  closureSigList: ClosureSig[] = [];
  envDecls: string[] = [];
  envEmitted = new Set<InstanceId>();

  // Per-function emission state.
  current: InstanceId = 0 as InstanceId;
  currentHir: Hir = new Hir(0 as InstanceId);
  lines: string[] = [];
  indent: usize = 1;
  tempCounter: usize = 0;
  labelCounter: usize = 0;
  localNames = new Map<LocalId, string>();
  localTypes = new Map<LocalId, Type>();
  // Locals captured by-ref by any reachable closure are heap-boxed so escaping closures stay valid.
  capturedByRefLocals = new Set<LocalId>();
  boxedPtrNames = new Map<LocalId, string>();
  jumpTargets = new Map<usize, JumpLabels>();
  usedLabels = new Set<string>();
  pipeTopics: string[] = [];

  constructor(checked: Checked, options: COptions) {
    this.checked = checked;
    this.options = options;
  }

  private unsupported(msg: string, at: Ref<Span>): CompileError {
    return new CompileError(
      "E0804",
      `C backend does not support ${msg} yet`,
      at.start,
      at.end,
    );
  }

  private typing(): Ref<Typing> {
    return this.checked.tables.typing;
  }

  private inst(id: InstanceId): Ref<Instance> {
    return this.checked.tables.arenas.instanceOf(id);
  }

  private pad(): string {
    let s = "";
    for (let i: usize = 0; i < this.indent; i++) s += "  ";
    return s;
  }

  private push(this: Mut<this>, line: string): void {
    this.lines.push(`${this.pad()}${line}`);
  }

  private freshTemp(this: Mut<this>): string {
    this.tempCounter++;
    return `_t${this.tempCounter}`;
  }

  private freshLabel(this: Mut<this>, prefix: string): string {
    this.labelCounter++;
    return `_lbl_${prefix}_${this.labelCounter}`;
  }

  private emitGoto(this: Mut<this>, label: string): void {
    this.usedLabels.add(label);
    this.push(`goto ${label};`);
  }

  private emitIfGoto(this: Mut<this>, cond: string, label: string): void {
    this.usedLabels.add(label);
    this.push(`if (${cond}) goto ${label};`);
  }

  private emitLabel(this: Mut<this>, label: string): void {
    if (this.usedLabels.has(label)) {
      this.push(`${label}: ;`);
    }
  }

  // Unwraps BrandType and LiteralType to their underlying runtime representation type.
  private unwrapType(t: Type): Type {
    let cur: Type = t;
    for (;;) {
      if (typeof cur === "string") return cur;
      const r = this.typing().rec(cur);
      if (r.kind === "brand") {
        cur = r.base;
        continue;
      }
      if (r.kind === "literal") {
        if (typeof r.value === "string") return "string";
        if (typeof r.value === "boolean") return "boolean";
        return "i64";
      }
      return cur;
    }
  }

  // Unwraps RefType as well to inspect the underlying value type.
  private derefType(t: Type): Type {
    const u = this.unwrapType(t);
    if (typeof u === "string") return u;
    const r = this.typing().rec(u);
    if (r.kind === "ref") return this.derefType(r.to);
    return u;
  }

  private isRefType(t: Type): boolean {
    const u = this.unwrapType(t);
    if (typeof u === "string") return false;
    return this.typing().rec(u).kind === "ref";
  }

  private fnName(this: Mut<this>, id: InstanceId): string {
    const existing = this.fnNames.get(id);
    if (existing !== undefined) return existing!;
    const inst = this.inst(id);
    const body = bodyOf(this.checked.tables.arenas, inst);
    const base = `fsh_fn_${cIdent(body.name)}_${id}`;
    let candidate = base;
    let n: usize = 1;
    while (this.takenFnNames.has(candidate)) {
      n++;
      candidate = `${base}_${n}`;
    }
    this.takenFnNames.add(candidate);
    this.fnNames.set(id, candidate);
    return candidate;
  }

  // Canonical key for a callable signature (params -> return type).
  /** @throws {CompileError} */
  private closureSig(
    this: Mut<this>,
    params: Ref<Type[]>,
    returns: Type,
    at: Ref<Span>,
  ): ClosureSig {
    let keyParts: string[] = [];
    for (let i: usize = 0; i < params.length; i++) {
      keyParts.push(this.cType(params[i]!, at));
    }
    const retC = this.cType(returns, at);
    const key = `(${keyParts.join(",")})->${retC}`;
    const existing = this.closureSigs.get(key);
    if (existing !== undefined) return existing!;
    const id = this.closureSigList.length + 1;
    const name = `fsh_fn_t_${id}`;
    let pCopy: Type[] = [];
    for (let i: usize = 0; i < params.length; i++) pCopy.push(params[i]!);
    const sig: ClosureSig = { id, name, params: pCopy, returns };
    this.closureSigs.set(key, sig.clone());
    this.closureSigList.push(sig.clone());
    const cParams =
      keyParts.length === 0 ? "void *_env" : `void *_env, ${keyParts.join(", ")}`;
    this.typeDecls.push(
      `typedef struct ${name} { ${retC} (*fn)(${cParams}); void *_env; } ${name};`,
    );
    return sig;
  }

  // Returns the C type name for a Fish type, emitting any required struct/union/array typedefs first.
  /** @throws {CompileError} */
  private cType(this: Mut<this>, t: Type, at: Ref<Span>): string {
    const u = this.unwrapType(t);
    if (typeof u === "string") {
      if (u === "i8") return "int8_t";
      if (u === "i16") return "int16_t";
      if (u === "i32") return "int32_t";
      if (u === "i64") return "int64_t";
      if (u === "isize") return "intptr_t";
      if (u === "u8") return "uint8_t";
      if (u === "u16") return "uint16_t";
      if (u === "u32") return "uint32_t";
      if (u === "u64") return "uint64_t";
      if (u === "usize") return "size_t";
      if (u === "f32") return "float";
      if (u === "f64") return "double";
      if (u === "boolean") return "bool";
      if (u === "string") return "fsh_str";
      if (u === "void") return "void";
      if (u === "null") return "uint8_t";
      if (u === "never") return "void";
      throw this.unsupported(`type '${u}'`, at);
    }

    const r = this.typing().rec(u);
    const id = idOf(u);

    if (r.kind === "ref") {
      const inner = this.cType(r.to, at);
      if (inner === "void") return "void *";
      return `${inner} *`;
    }

    if (r.kind === "object") {
      const key = `obj_${id}`;
      const name = `fsh_${key}`;
      if (!this.emittedTypes.has(key)) {
        if (this.emittingTypes.has(key)) {
          throw this.unsupported("recursive object value types", at);
        }
        this.emittingTypes.add(key);
        const fields = r.fields.clone();
        let fieldLines: string[] = [];
        for (const f of fields) {
          const ft = this.cValueType(f.type, at);
          fieldLines.push(`  ${ft} f_${cIdent(f.name)};`);
        }
        if (fieldLines.length === 0) fieldLines.push("  uint8_t _empty;");
        this.typeDecls.push(
          `typedef struct ${name} {\n${fieldLines.join("\n")}\n} ${name};`,
        );
        this.emittingTypes.delete(key);
        this.emittedTypes.add(key);
      }
      return name;
    }

    if (r.kind === "class") {
      const key = `cls_${id}`;
      const name = `fsh_${key}`;
      if (!this.emittedTypes.has(key)) {
        if (this.emittingTypes.has(key)) {
          throw this.unsupported("recursive class value types", at);
        }
        this.emittingTypes.add(key);
        const base = r.base;
        const fields = r.fields.clone();
        let fieldLines: string[] = [];
        if (base !== undefined) {
          const baseC = this.cType(base!, at);
          fieldLines.push(`  ${baseC} _base;`);
        }
        for (const f of fields) {
          const ft = this.cValueType(f.type, at);
          fieldLines.push(`  ${ft} f_${cIdent(f.name)};`);
        }
        if (fieldLines.length === 0) fieldLines.push("  uint8_t _empty;");
        this.typeDecls.push(
          `typedef struct ${name} {\n${fieldLines.join("\n")}\n} ${name};`,
        );
        this.emittingTypes.delete(key);
        this.emittedTypes.add(key);
      }
      return name;
    }

    if (r.kind === "variant") {
      const key = `var_${id}`;
      const name = `fsh_${key}`;
      if (!this.emittedTypes.has(key)) {
        this.emittingTypes.add(key);
        const fields = r.fields.clone();
        let fieldLines: string[] = [];
        for (const f of fields) {
          const ft = this.cValueType(f.type, at);
          fieldLines.push(`  ${ft} f_${cIdent(f.name)};`);
        }
        if (fieldLines.length === 0) fieldLines.push("  uint8_t _empty;");
        this.typeDecls.push(
          `typedef struct ${name} {\n${fieldLines.join("\n")}\n} ${name};`,
        );
        this.emittingTypes.delete(key);
        this.emittedTypes.add(key);
      }
      return name;
    }

    if (r.kind === "union") {
      const key = `uni_${id}`;
      const name = `fsh_${key}`;
      if (!this.emittedTypes.has(key)) {
        if (this.emittingTypes.has(key)) {
          throw this.unsupported("recursive union value types", at);
        }
        this.emittingTypes.add(key);
        const members = r.members.clone();
        let memberLines: string[] = [];
        for (let i: usize = 0; i < members.length; i++) {
          const mt = this.cValueType(members[i]!, at);
          memberLines.push(`    ${mt} v${i};`);
        }
        if (memberLines.length === 0) memberLines.push("    uint8_t _empty;");
        this.typeDecls.push(
          `typedef struct ${name} {\n  uint32_t tag;\n  union {\n${memberLines.join("\n")}\n  } u;\n} ${name};`,
        );
        this.emittingTypes.delete(key);
        this.emittedTypes.add(key);
      }
      return name;
    }

    if (r.kind === "array") {
      const key = `arr_${id}`;
      const name = `fsh_${key}`;
      if (!this.emittedTypes.has(key)) {
        this.emittingTypes.add(key);
        const elemType = r.element;
        const elemC = this.cValueType(elemType, at);
        pushAll(this.typeDecls, [
          `typedef struct ${name} {\n  ${elemC} *data;\n  size_t len;\n  size_t cap;\n} ${name};`,
          `FSH_MAYBE_UNUSED static inline ${name} ${name}_new(size_t cap) {`,
          `  if (cap > SIZE_MAX / sizeof(${elemC})) fsh_panic("allocation overflow");`,
          `  ${name} a;`,
          `  a.len = 0;`,
          `  a.cap = cap;`,
          `  a.data = cap > 0 ? (${elemC} *)fsh_alloc(cap * sizeof(${elemC})) : NULL;`,
          `  return a;`,
          `}`,
          `FSH_MAYBE_UNUSED static inline void ${name}_push(${name} *a, ${elemC} v) {`,
          `  if (a->len == a->cap) {`,
          `    if (a->cap > SIZE_MAX / 2) fsh_panic("allocation overflow");`,
          `    size_t nc = a->cap == 0 ? 4 : a->cap * 2;`,
          `    if (nc > SIZE_MAX / sizeof(${elemC})) fsh_panic("allocation overflow");`,
          `    a->data = (${elemC} *)fsh_realloc(a->data, nc * sizeof(${elemC}));`,
          `    a->cap = nc;`,
          `  }`,
          `  a->data[a->len++] = v;`,
          `}`,
          `FSH_MAYBE_UNUSED static inline ${elemC} ${name}_get(const ${name} *a, int64_t idx) {`,
          `  return a->data[fsh_bounds(idx, a->len)];`,
          `}`,
          `FSH_MAYBE_UNUSED static inline void ${name}_set(${name} *a, int64_t idx, ${elemC} v) {`,
          `  a->data[fsh_bounds(idx, a->len)] = v;`,
          `}`,
          `FSH_MAYBE_UNUSED static inline ${name} ${name}_slice(const ${name} *a, int64_t start, int64_t end) {`,
          `  int64_t len = (int64_t)a->len;`,
          `  if (start < 0) start += len;`,
          `  if (end < 0) end += len;`,
          `  if (start < 0) start = 0;`,
          `  if (end < 0) end = 0;`,
          `  if (start > len) start = len;`,
          `  if (end > len) end = len;`,
          `  if (end <= start) return ${name}_new(0);`,
          `  size_t n = (size_t)(end - start);`,
          `  ${name} out = ${name}_new(n);`,
          `  memcpy(out.data, a->data + start, n * sizeof(${elemC}));`,
          `  out.len = n;`,
          `  return out;`,
          `}`,
        ]);
        this.emittingTypes.delete(key);
        this.emittedTypes.add(key);
      }
      return name;
    }

    if (r.kind === "fixed") {
      if (r.simd === true) throw this.unsupported("SIMD vector types", at);
      const key = `fix_${id}`;
      const name = `fsh_${key}`;
      if (!this.emittedTypes.has(key)) {
        this.emittingTypes.add(key);
        const elemType = r.element;
        const size = r.size;
        const elemC = this.cValueType(elemType, at);
        const sz = size > 0 ? size : 1;
        this.typeDecls.push(
          `typedef struct ${name} {\n  ${elemC} data[${sz}];\n} ${name};`,
        );
        this.emittingTypes.delete(key);
        this.emittedTypes.add(key);
      }
      return name;
    }

    if (r.kind === "closure") {
      const params = r.params.clone();
      const ret = r.returns;
      const sig = this.closureSig(params, ret, at);
      return sig.name;
    }

    if (r.kind === "function") {
      const params = r.params.clone();
      const ret = r.returns;
      const sig = this.closureSig(params, ret, at);
      return sig.name;
    }

    if (r.kind === "dyn") {
      const iface = this.typing().rec(r.of);
      if (iface.fields.length === 0 && iface.methods.length === 1) {
        const params = iface.methods[0]!.params.clone();
        const ret = iface.methods[0]!.returns;
        const sig = this.closureSig(params, ret, at);
        return sig.name;
      }
    }

    throw this.unsupported(`type kind '${r.kind}'`, at);
  }

  // Value-position C type: turns `void`/`never` into `uint8_t` so it can live in struct fields/locals.
  /** @throws {CompileError} */
  private cValueType(this: Mut<this>, t: Type, at: Ref<Span>): string {
    const c = this.cType(t, at);
    return c === "void" ? "uint8_t" : c;
  }

  // Finds the member index of `member` inside `unionType`, or -1 if not found.
  private unionMemberIndex(unionType: UnionType, member: Type): i64 {
    const urec = this.typing().rec(unionType);
    const unwrapped = this.unwrapType(member);
    for (let i: usize = 0; i < urec.members.length; i++) {
      const m = urec.members[i]!;
      if (m === member || this.unwrapType(m) === unwrapped) {
        return i as i64;
      }
    }
    return -1;
  }

  // Locates a field on a class (including inherited fields), returning the C access path from a pointer.
  private classFieldPath(cls: ClassType, fieldName: string): string | undefined {
    const rec = this.typing().rec(cls);
    for (let i: usize = 0; i < rec.fields.length; i++) {
      if (rec.fields[i]!.name === fieldName) {
        return `f_${cIdent(fieldName)}`;
      }
    }
    if (rec.base !== undefined) {
      const sub = this.classFieldPath(rec.base!, fieldName);
      if (sub !== undefined) return `_base.${sub}`;
    }
    return undefined;
  }

  // Counts how many `_base` steps lead from `derived` up to `ancestor`, or -1 if unrelated.
  private baseDepth(derived: ClassType, ancestor: ClassType): i64 {
    if (derived === ancestor) return 0;
    const rec = this.typing().rec(derived);
    if (rec.base === undefined) return -1;
    const d = this.baseDepth(rec.base!, ancestor);
    return d < 0 ? -1 : d + 1;
  }

  // Collects all concrete instances reachable from `main` and `@init` functions.
  /** @throws {CompileError} */
  private collectReachable(this: Mut<this>): InstanceId | undefined {
    let mainId: InstanceId | undefined = undefined;
    for (let i: usize = 0; i < this.checked.instances.length; i++) {
      const id = this.checked.instances[i]!;
      const inst = this.checked.tables.arenas.instanceOf(id);
      if (!inst.concrete || inst.retired === true) continue;
      const body = bodyOf(this.checked.tables.arenas, inst);
      if (
        body.name === "main" &&
        body.owner === undefined &&
        body.closure === undefined &&
        body.comptime === undefined &&
        body.foreign !== true
      ) {
        mainId = id;
        break;
      }
    }

    let queue: InstanceId[] = [];
    for (let i: usize = 0; i < this.checked.tables.inits.length; i++) {
      const initId = this.checked.tables.inits[i]!;
      if (!this.reachableSet.has(initId)) {
        this.reachableSet.add(initId);
        queue.push(initId);
      }
    }
    if (mainId !== undefined && !this.reachableSet.has(mainId!)) {
      this.reachableSet.add(mainId!);
      queue.push(mainId!);
    }

    let head: usize = 0;
    while (head < queue.length) {
      const id = queue[head]!;
      head++;
      this.reachable.push(id);
      const inst = this.checked.tables.arenas.instanceOf(id);
      const body = bodyOf(this.checked.tables.arenas, inst);
      const bSpan = sp(body.start, body.end);
      if (body.foreign === true) {
        throw this.unsupported(`foreign function '${body.name}'`, bSpan);
      }
      if (body.async === true) {
        throw this.unsupported(`async function '${body.name}'`, bSpan);
      }
      if (body.generator === true) {
        throw this.unsupported(`generator function '${body.name}'`, bSpan);
      }
      if (body.js !== undefined) {
        throw this.unsupported(`JavaScript FFI function '${body.name}'`, bSpan);
      }
      if (body.rust !== undefined) {
        throw this.unsupported(`Rust FFI function '${body.name}'`, bSpan);
      }

      const h = lowerInstance(this.checked.tables.arenas, id);
      for (const node of h.nodes) {
        if (node.call !== undefined && !this.reachableSet.has(node.call!)) {
          this.reachableSet.add(node.call!);
          queue.push(node.call!);
        }
        if (node.setter !== undefined && !this.reachableSet.has(node.setter!)) {
          this.reachableSet.add(node.setter!);
          queue.push(node.setter!);
        }
        const env = h.envOf(node.id);
        if (env !== undefined && !this.reachableSet.has(env!.of)) {
          this.reachableSet.add(env!.of);
          queue.push(env!.of);
        }
      }
    }
    return mainId;
  }

  // Emits the complete C11 translation unit.
  /** @throws {CompileError} */
  emit(this: Mut<this>): string {
    const mainId = this.collectReachable();

    // Assign C names to all reachable instances first, and record all locals captured by-ref
    // by any reachable closure so they can be heap-boxed for safe escaping closures.
    for (let i: usize = 0; i < this.reachable.length; i++) {
      const id = this.reachable[i]!;
      this.fnName(id);
      const caps =
        this.inst(id).captures === undefined
          ? undefined
          : this.inst(id).captures.clone();
      if (caps !== undefined) {
        let capIdx: usize = 0;
        for (const [innerLocal, outerTarget] of caps!) {
          const byRef =
            outerTarget === "this" ||
            this.isCaptureByRef(id, innerLocal, capIdx);
          capIdx++;
          if (byRef && outerTarget !== "this") {
            this.capturedByRefLocals.add(outerTarget as LocalId);
          }
        }
      }
    }

    // Emit function bodies into `fnBodies` and forward declarations into `fnDecls`.
    let fnDecls: string[] = [];
    let fnBodies: string[] = [];

    for (let i: usize = 0; i < this.reachable.length; i++) {
      const id = this.reachable[i]!;
      const emitted = this.emitFunction(id);
      fnDecls.push(`${emitted.sig};`);
      fnBodies.push(emitted.body);
    }

    // Assemble the final C file in strict C11 declaration order.
    let parts: string[] = [];
    parts.push(emitPrelude(this.options.overflowChecks));
    if (this.typeDecls.length > 0) {
      parts.push("/* Types */");
      parts.push(this.typeDecls.join("\n"));
      parts.push("");
    }
    if (this.envDecls.length > 0) {
      parts.push("/* Closure environments */");
      parts.push(this.envDecls.join("\n"));
      parts.push("");
    }
    if (fnDecls.length > 0) {
      parts.push("/* Forward declarations */");
      parts.push(fnDecls.join("\n"));
      parts.push("");
    }
    if (fnBodies.length > 0) {
      parts.push("/* Definitions */");
      parts.push(fnBodies.join("\n\n"));
      parts.push("");
    }

    if (mainId !== undefined) {
      const mainName = this.fnName(mainId!);
      const mainRet = this.unwrapType(this.inst(mainId!).returns);
      let entryLines: string[] = ["int main(void) {"];
      for (let i: usize = 0; i < this.checked.tables.inits.length; i++) {
        const initName = this.fnName(this.checked.tables.inits[i]!);
        entryLines.push(`  ${initName}();`);
      }
      if (isInteger(mainRet)) {
        entryLines.push(`  return (int)${mainName}();`);
      } else {
        entryLines.push(`  ${mainName}();`);
        entryLines.push("  return 0;");
      }
      entryLines.push("}");
      parts.push(entryLines.join("\n"));
      parts.push("");
    }

    return parts.join("\n");
  }

  // Ensures the closure environment struct for `closureId` is declared, returning its C struct name.
  /** @throws {CompileError} */
  private ensureEnvStruct(
    this: Mut<this>,
    closureId: InstanceId,
    at: Ref<Span>,
  ): string {
    const name = `fsh_env_${closureId}`;
    if (this.envEmitted.has(closureId)) return name;
    this.envEmitted.add(closureId);

    const inst = this.inst(closureId);
    const captures =
      inst.captures === undefined ? undefined : inst.captures.clone();
    const closureType = inst.closure;
    const capFields: Field[] =
      closureType !== undefined
        ? this.typing().rec(closureType!).fields.clone()
        : [];
    let fields: string[] = [];
    if (captures !== undefined) {
      let idx: usize = 0;
      for (const [innerLocal, outerTarget] of captures!) {
        const innerT = this.checked.tables.arenas.localOf(innerLocal)!.type;
        const capFieldType =
          idx < capFields.length ? capFields[idx]!.type : innerT;
        idx++;
        const byRef =
          this.isRefType(capFieldType) ||
          this.isCaptureMutated(closureId, innerLocal);
        if (outerTarget === "this" || byRef) {
          const derefT = this.derefType(innerT);
          const baseC = this.cValueType(derefT, at);
          fields.push(`  ${baseC} *c_${innerLocal};`);
        } else {
          const valC = this.cValueType(innerT, at);
          fields.push(`  ${valC} c_${innerLocal};`);
        }
      }
    }
    if (fields.length === 0) fields.push("  uint8_t _empty;");
    this.envDecls.push(
      `typedef struct ${name} {\n${fields.join("\n")}\n} ${name};`,
    );
    return name;
  }

  private isCaptureMutated(closureId: InstanceId, innerLocal: LocalId): boolean {
    const inst = this.inst(closureId);
    if (inst.changed !== undefined && inst.changed!.has(innerLocal)) return true;
    if (inst.assigned !== undefined && inst.assigned!.has(innerLocal)) return true;
    if (inst.mutated !== undefined && inst.mutated!.has(innerLocal)) return true;
    return false;
  }

  private isCaptureByRef(
    closureId: InstanceId,
    innerLocal: LocalId,
    capIdx: usize,
  ): boolean {
    const inst = this.inst(closureId);
    const closureType = inst.closure;
    if (closureType !== undefined) {
      const capFields = this.typing().rec(closureType!).fields;
      if (capIdx < capFields.length && this.isRefType(capFields[capIdx]!.type)) {
        return true;
      }
    }
    return this.isCaptureMutated(closureId, innerLocal);
  }

  // Emits one function/method/constructor/closure instance.
  /** @throws {CompileError} */
  private emitFunction(
    this: Mut<this>,
    id: InstanceId,
  ): { sig: string; body: string } {
    const prev = this.current;
    this.current = id;
    this.currentHir = lowerInstance(this.checked.tables.arenas, id);
    this.lines = [];
    this.indent = 1;
    this.tempCounter = 0;
    this.labelCounter = 0;
    this.localNames = new Map<LocalId, string>();
    this.localTypes = new Map<LocalId, Type>();
    this.boxedPtrNames = new Map<LocalId, string>();
    this.jumpTargets = new Map<usize, JumpLabels>();
    this.usedLabels = new Set<string>();
    this.pipeTopics = [];

    try {
      const bodyStart = bodyOf(
        this.checked.tables.arenas,
        this.checked.tables.arenas.instanceOf(id),
      ).start;
      const bodyEnd = bodyOf(
        this.checked.tables.arenas,
        this.checked.tables.arenas.instanceOf(id),
      ).end;
      const bSpan = sp(bodyStart, bodyEnd);
      const instReturns = this.checked.tables.arenas.instanceOf(id).returns;
      const isClosure =
        bodyOf(
          this.checked.tables.arenas,
          this.checked.tables.arenas.instanceOf(id),
        ).closure !== undefined;
      const isCtor =
        bodyOf(
          this.checked.tables.arenas,
          this.checked.tables.arenas.instanceOf(id),
        ).self !== undefined &&
        bodyOf(
          this.checked.tables.arenas,
          this.checked.tables.arenas.instanceOf(id),
        ).self!.constructor;
      const hasSelf =
        bodyOf(
          this.checked.tables.arenas,
          this.checked.tables.arenas.instanceOf(id),
        ).self !== undefined;
      const selfType = hasSelf
        ? bodyOf(
            this.checked.tables.arenas,
            this.checked.tables.arenas.instanceOf(id),
          ).self!.type
        : undefined;

      const name = this.fnName(id);
      const retType = isCtor ? "void" : this.cType(instReturns, bSpan);
      let cParams: string[] = [];
      let unusedSuppress: string[] = [];

      if (isClosure) {
        cParams.push("void *_env");
      }

      if (hasSelf && selfType !== undefined) {
        const selfC = this.cType(selfType!, bSpan);
        cParams.push(`${selfC} *self`);
        unusedSuppress.push("(void)self;");
      }

      // Register closure captures before parameters/body.
      if (isClosure) {
        const captures =
          this.checked.tables.arenas.instanceOf(id).captures === undefined
            ? undefined
            : this.checked.tables.arenas.instanceOf(id).captures.clone();
        if (captures !== undefined && captures!.size > 0) {
          const envStruct = this.ensureEnvStruct(id, bSpan);
          this.push(`${envStruct} *_cenv = (${envStruct} *)_env;`);
          this.push("(void)_cenv;");
          let capIdx: usize = 0;
          for (const [innerLocal, outerTarget] of captures!) {
            const byRef =
              outerTarget === "this" ||
              this.isCaptureByRef(id, innerLocal, capIdx);
            capIdx++;
            const locType = this.checked.tables.arenas.localOf(innerLocal)!.type;
            this.localTypes.set(innerLocal, locType);
            if (byRef) {
              this.boxedPtrNames.set(innerLocal, `_cenv->c_${innerLocal}`);
              this.localNames.set(innerLocal, `(*_cenv->c_${innerLocal})`);
            } else {
              this.localNames.set(innerLocal, `(_cenv->c_${innerLocal})`);
            }
          }
        } else {
          unusedSuppress.push("(void)_env;");
        }
      }

      // Parameters (skip explicit `this` parameter in Fish AST since `self` is added above).
      const paramCount = bodyOf(
        this.checked.tables.arenas,
        this.checked.tables.arenas.instanceOf(id),
      ).params.length;
      for (let i: usize = 0; i < paramCount; i++) {
        const p = bodyOf(
          this.checked.tables.arenas,
          this.checked.tables.arenas.instanceOf(id),
        ).params[i]!.clone();
        if (p.pattern.kind === "ident" && p.pattern.name === "this") continue;
        const pSpan = sp(p.start, p.end);
        const localId =
          this.currentHir.localOf(p.pattern.id) ?? this.currentHir.localOf(p.id);
        if (localId !== undefined) {
          const locName = this.checked.tables.arenas.localOf(localId!)!.name;
          const locType = this.checked.tables.arenas.localOf(localId!)!.type;
          const pTypeC = this.cValueType(locType, pSpan);
          const pName = `p_${cIdent(locName)}_${localId}`;
          cParams.push(`${pTypeC} ${pName}`);
          unusedSuppress.push(`(void)${pName};`);
          this.localTypes.set(localId!, locType);
          if (
            this.capturedByRefLocals.has(localId!) &&
            !this.isRefType(locType)
          ) {
            const boxName = `box_${cIdent(locName)}_${localId}`;
            this.boxedPtrNames.set(localId!, boxName);
            this.localNames.set(localId!, `(*${boxName})`);
            unusedSuppress.push(
              `${pTypeC} *${boxName} = (${pTypeC} *)fsh_alloc(sizeof(${pTypeC}));`,
            );
            unusedSuppress.push(`*${boxName} = ${pName};`);
          } else {
            this.localNames.set(localId!, pName);
          }
        } else {
          const pt =
            this.currentHir.typeOf(p.pattern.id) ??
            this.currentHir.typeOf(p.id) ??
            "i64";
          const pTypeC = this.cValueType(pt, pSpan);
          const pName = `_p_${i}`;
          cParams.push(`${pTypeC} ${pName}`);
          unusedSuppress.push(`(void)${pName};`);
        }
      }

      for (let i: usize = 0; i < unusedSuppress.length; i++) {
        this.push(unusedSuppress[i]!);
      }

      // Emit body statements.
      const stmts = statementsOf(
        this.checked.tables.arenas,
        this.checked.tables.arenas.instanceOf(id),
      ).clone();
      const closureExpr = isClosure
        ? bodyOf(
            this.checked.tables.arenas,
            this.checked.tables.arenas.instanceOf(id),
          ).closure!.value
        : undefined;
      if (isClosure && closureExpr !== undefined && stmts.length === 0) {
        const valExpr = closureExpr!.clone();
        const val = this.emitExpr(valExpr);
        if (retType === "void") {
          if (val !== "") this.push(`(void)(${val});`);
        } else {
          const exprT = this.exprType(valExpr);
          const coerced = this.coerce(val, exprT, instReturns, bSpan);
          this.push(`return ${coerced};`);
        }
      } else {
        this.emitStmts(stmts);
      }

      if (retType !== "void" && !this.endsWithReturn()) {
        this.push('fsh_panic("reached end of non-void function");');
      }

      const paramList = cParams.length === 0 ? "void" : cParams.join(", ");
      const sig = `static ${retType} ${name}(${paramList})`;
      const fullBody = `${sig} {\n${this.lines.join("\n")}\n}`;
      return { sig, body: fullBody };
    } finally {
      this.current = prev;
    }
  }

  private endsWithReturn(): boolean {
    if (this.lines.length === 0) return false;
    const last = this.lines[this.lines.length - 1]!.trim();
    return (
      last.startsWith("return ") ||
      last === "return;" ||
      last.startsWith("fsh_panic(")
    );
  }

  private localName(this: Mut<this>, id: LocalId): string {
    const existing = this.localNames.get(id);
    if (existing !== undefined) return existing!;
    const locName = this.checked.tables.arenas.localOf(id)!.name;
    const locType = this.checked.tables.arenas.localOf(id)!.type;
    const name = `l_${cIdent(locName)}_${id}`;
    this.localNames.set(id, name);
    this.localTypes.set(id, locType);
    return name;
  }

  private exprType(e: Ref<Expr>): Type {
    const t = this.currentHir.typeOf(e.id);
    if (t !== undefined) return t!;
    if (e.kind === "int") return "i64";
    if (e.kind === "float") return "f64";
    if (e.kind === "bool") return "boolean";
    if (e.kind === "string" || e.kind === "template") return "string";
    if (e.kind === "null") return "null";
    return "void";
  }

  // Coerces a C expression `val` of Fish type `from` into Fish type `to`.
  /** @throws {CompileError} */
  private coerce(
    this: Mut<this>,
    val: string,
    from: Type,
    to: Type,
    at: Ref<Span>,
  ): string {
    const uf = this.unwrapType(from);
    const ut = this.unwrapType(to);
    if (uf === ut) return val;
    if (ut === "void" || ut === "never") return val;

    // Auto-deref Ref<T> -> T
    if (this.isRefType(uf) && !this.isRefType(ut)) {
      const inner = this.derefType(uf);
      const derefed = `(*(${val}))`;
      return this.coerce(derefed, inner, ut, at);
    }

    // Auto-borrow T -> Ref<T>
    if (!this.isRefType(uf) && this.isRefType(ut)) {
      const targetInner = this.derefType(ut);
      const converted = this.coerce(val, uf, targetInner, at);
      const tmp = this.freshTemp();
      const cT = this.cValueType(targetInner, at);
      this.push(`${cT} ${tmp} = ${converted};`);
      return `(&${tmp})`;
    }

    // Ref<Derived> -> Ref<Base>
    if (this.isRefType(uf) && this.isRefType(ut)) {
      const df = this.derefType(uf);
      const dt = this.derefType(ut);
      if (
        typeof df !== "string" &&
        typeof dt !== "string" &&
        this.typing().rec(df).kind === "class" &&
        this.typing().rec(dt).kind === "class"
      ) {
        const depth = this.baseDepth(df as ClassType, dt as ClassType);
        if (depth > 0) {
          let path = `(${val})`;
          for (let i: i64 = 0; i < depth; i++) {
            path = i === 0 ? `&${path}->_base` : `&(${path})->_base`;
          }
          return path;
        }
      }
      return val;
    }

    // Numeric conversions
    if (isNumeric(uf) && isNumeric(ut)) {
      const targetC = this.cType(ut, at);
      return `((${targetC})(${val}))`;
    }

    // Target is a union: wrap `val` into the matching union variant.
    if (typeof ut !== "string" && this.typing().rec(ut).kind === "union") {
      const uTarget = ut as UnionType;
      const targetMembers = this.typing().rec(uTarget).members.clone();
      const targetC = this.cType(uTarget, at);

      // Union -> Union widening
      if (typeof uf !== "string" && this.typing().rec(uf).kind === "union") {
        const uFrom = uf as UnionType;
        const fromMembers = this.typing().rec(uFrom).members.clone();
        const srcTmp = this.freshTemp();
        const dstTmp = this.freshTemp();
        const fromC = this.cType(uFrom, at);
        this.push(`${fromC} ${srcTmp} = ${val};`);
        this.push(`${targetC} ${dstTmp};`);
        this.push(`memset(&${dstTmp}, 0, sizeof(${dstTmp}));`);
        this.push(`switch (${srcTmp}.tag) {`);
        this.indent++;
        for (let i: usize = 0; i < fromMembers.length; i++) {
          const fm = fromMembers[i]!;
          const idx = this.unionMemberIndex(uTarget, fm);
          if (idx >= 0) {
            this.push(`case ${i}u: {`);
            this.indent++;
            const innerVal = this.coerce(
              `${srcTmp}.u.v${i}`,
              fm,
              targetMembers[idx as usize]!,
              at,
            );
            this.push(`${dstTmp}.tag = ${idx}u;`);
            this.push(`${dstTmp}.u.v${idx} = ${innerVal};`);
            this.push("break;");
            this.indent--;
            this.push("}");
          }
        }
        this.push('default: fsh_panic("invalid union tag");');
        this.indent--;
        this.push("}");
        return dstTmp;
      }

      // Non-union -> Union
      let idx = this.unionMemberIndex(uTarget, from);
      if (idx < 0) idx = this.unionMemberIndex(uTarget, uf);
      if (idx < 0) {
        for (let i: usize = 0; i < targetMembers.length; i++) {
          const m = this.unwrapType(targetMembers[i]!);
          if (isNumeric(uf) && isNumeric(m)) {
            idx = i as i64;
            break;
          }
        }
      }
      if (idx >= 0) {
        const memberT = targetMembers[idx as usize]!;
        const innerVal = this.coerce(val, uf, memberT, at);
        const tmp = this.freshTemp();
        this.push(`${targetC} ${tmp};`);
        this.push(`memset(&${tmp}, 0, sizeof(${tmp}));`);
        this.push(`${tmp}.tag = ${idx}u;`);
        this.push(`${tmp}.u.v${idx} = ${innerVal};`);
        return tmp;
      }
    }

    // Union -> Member narrowing
    if (typeof uf !== "string" && this.typing().rec(uf).kind === "union") {
      const uFrom = uf as UnionType;
      const idx = this.unionMemberIndex(uFrom, to);
      if (idx >= 0) {
        const tmp = this.freshTemp();
        const fromC = this.cType(uFrom, at);
        this.push(`${fromC} ${tmp} = ${val};`);
        return `${tmp}.u.v${idx}`;
      }
    }

    // Object -> Object structural subtyping (copy matching fields)
    if (
      typeof uf !== "string" &&
      typeof ut !== "string" &&
      this.typing().rec(uf).kind === "object" &&
      this.typing().rec(ut).kind === "object"
    ) {
      const fFields = this.typing().rec(uf as ObjectType).fields.clone();
      const tFields = this.typing().rec(ut as ObjectType).fields.clone();
      const srcTmp = this.freshTemp();
      const dstTmp = this.freshTemp();
      const fromC = this.cType(uf, at);
      const toC = this.cType(ut, at);
      this.push(`${fromC} ${srcTmp} = ${val};`);
      this.push(`${toC} ${dstTmp};`);
      this.push(`memset(&${dstTmp}, 0, sizeof(${dstTmp}));`);
      for (const tf of tFields) {
        let srcField: Field | undefined = undefined;
        for (let j: usize = 0; j < fFields.length; j++) {
          if (fFields[j]!.name === tf.name) {
            srcField = fFields[j]!.clone();
            break;
          }
        }
        if (srcField !== undefined) {
          const coerced = this.coerce(
            `${srcTmp}.f_${cIdent(srcField!.name)}`,
            srcField!.type,
            tf.type,
            at,
          );
          this.push(`${dstTmp}.f_${cIdent(tf.name)} = ${coerced};`);
        }
      }
      return dstTmp;
    }

    // Class -> BaseClass slicing
    if (
      typeof uf !== "string" &&
      typeof ut !== "string" &&
      this.typing().rec(uf).kind === "class" &&
      this.typing().rec(ut).kind === "class"
    ) {
      const depth = this.baseDepth(uf as ClassType, ut as ClassType);
      if (depth > 0) {
        let expr = `(${val})`;
        for (let i: i64 = 0; i < depth; i++) expr = `${expr}._base`;
        return expr;
      }
    }

    // Closure -> FunctionType / callable DynType (identical fat pointer struct!)
    if (
      typeof uf !== "string" &&
      typeof ut !== "string" &&
      (this.typing().rec(uf).kind === "closure" ||
        this.typing().rec(uf).kind === "function" ||
        this.typing().rec(uf).kind === "dyn") &&
      (this.typing().rec(ut).kind === "closure" ||
        this.typing().rec(ut).kind === "function" ||
        this.typing().rec(ut).kind === "dyn")
    ) {
      return val;
    }

    return val;
  }

  // Emits a sequence of statements.
  /** @throws {CompileError} */
  private emitStmts(this: Mut<this>, stmts: Ref<Stmt[]>): void {
    for (const s of stmts) {
      if (this.currentHir.isUnreached(s.id)) continue;
      this.emitStmt(s);
    }
  }

  /** @throws {CompileError} */
  private emitStmt(this: Mut<this>, s: Ref<Stmt>): void {
    const sSpan = sp(s.start, s.end);
    switch (s.kind) {
      case "empty":
      case "typeAlias":
      case "interface":
      case "enum":
      case "class":
      case "function":
      case "import":
      case "importEquals":
      case "export":
      case "exportDefault":
      case "exportNamed":
      case "exportAll":
      case "exportAssign":
      case "exportAsNamespace":
      case "declare":
      case "namespace":
      case "comptime":
        return;

      case "expr": {
        const v = this.emitExpr(s.expr);
        const et = this.exprType(s.expr);
        const t = this.unwrapType(et);
        if (v !== "" && t !== "void" && t !== "never") {
          this.push(`(void)(${v});`);
        }
        return;
      }

      case "let": {
        if (s.keyword === "using" || s.keyword === "await using") {
          throw this.unsupported(`'${s.keyword}' declarations`, sSpan);
        }
        const stmtLocal =
          s.declarations.length === 1
            ? this.currentHir.localOf(s.id)
            : undefined;
        for (let i: usize = 0; i < s.declarations.length; i++) {
          this.emitDeclarator(s.declarations[i]!, stmtLocal);
        }
        return;
      }

      case "return": {
        const instReturns = this.inst(this.current).returns;
        const isCtor =
          bodyOf(
            this.checked.tables.arenas,
            this.inst(this.current),
          ).self !== undefined &&
          bodyOf(
            this.checked.tables.arenas,
            this.inst(this.current),
          ).self!.constructor;
        if (
          s.value === undefined ||
          isCtor ||
          this.unwrapType(instReturns) === "void"
        ) {
          if (s.value !== undefined) {
            const v = this.emitExpr(s.value!);
            if (v !== "") this.push(`(void)(${v});`);
          }
          this.push("return;");
        } else {
          const raw = this.emitExpr(s.value!);
          const exprT = this.exprType(s.value!);
          const targetT = this.currentHir.coercionOf(s.value!.id) ?? instReturns;
          const coerced = this.coerce(raw, exprT, targetT, sSpan);
          const finalVal = this.coerce(coerced, targetT, instReturns, sSpan);
          this.push(`return ${finalVal};`);
        }
        return;
      }

      case "block": {
        this.push("{");
        this.indent++;
        this.emitStmts(s.body);
        this.indent--;
        this.push("}");
        return;
      }

      case "if": {
        const cond = this.emitCondition(s.cond);
        this.push(`if (${cond}) {`);
        this.indent++;
        this.emitStmts(s.then);
        this.indent--;
        if (s.else !== undefined && s.else!.length > 0) {
          this.push("} else {");
          this.indent++;
          this.emitStmts(s.else!);
          this.indent--;
        }
        this.push("}");
        return;
      }

      case "while": {
        const brk = this.freshLabel("brk");
        const cont = this.freshLabel("cont");
        this.jumpTargets.set(s.id, { breakLabel: brk, continueLabel: cont });
        this.push("for (;;) {");
        this.indent++;
        const cond = this.emitCondition(s.cond);
        this.emitIfGoto(`!(${cond})`, brk);
        this.emitStmts(s.body);
        this.emitLabel(cont);
        this.indent--;
        this.push("}");
        this.emitLabel(brk);
        return;
      }

      case "doWhile": {
        const brk = this.freshLabel("brk");
        const cont = this.freshLabel("cont");
        this.jumpTargets.set(s.id, { breakLabel: brk, continueLabel: cont });
        this.push("for (;;) {");
        this.indent++;
        this.emitStmts(s.body);
        this.emitLabel(cont);
        const cond = this.emitCondition(s.cond);
        this.emitIfGoto(`!(${cond})`, brk);
        this.indent--;
        this.push("}");
        this.emitLabel(brk);
        return;
      }

      case "for": {
        const brk = this.freshLabel("brk");
        const cont = this.freshLabel("cont");
        this.jumpTargets.set(s.id, { breakLabel: brk, continueLabel: cont });
        this.push("{");
        this.indent++;
        if (s.init !== undefined) this.emitStmt(s.init!);
        this.push("for (;;) {");
        this.indent++;
        if (s.test !== undefined) {
          const cond = this.emitCondition(s.test!);
          this.emitIfGoto(`!(${cond})`, brk);
        }
        this.emitStmts(s.body);
        this.emitLabel(cont);
        if (s.update !== undefined) {
          const u = this.emitExpr(s.update!);
          if (u !== "") this.push(`(void)(${u});`);
        }
        this.indent--;
        this.push("}");
        this.emitLabel(brk);
        this.indent--;
        this.push("}");
        return;
      }

      case "forOf": {
        if (s.await) throw this.unsupported("'for await...of' loops", sSpan);
        this.emitForOf(s);
        return;
      }

      case "forIn": {
        throw this.unsupported("'for...in' loops", sSpan);
      }

      case "switch": {
        this.emitSwitch(s);
        return;
      }

      case "labeled": {
        const brk = this.freshLabel("lbl_brk");
        this.jumpTargets.set(s.id, { breakLabel: brk, continueLabel: undefined });
        this.emitStmt(s.body);
        this.emitLabel(brk);
        return;
      }

      case "break": {
        const targetId = this.currentHir.jumpOf(s.id);
        if (targetId !== undefined && this.jumpTargets.has(targetId!)) {
          const lbl = this.jumpTargets.get(targetId!)!.breakLabel;
          this.emitGoto(lbl);
        } else {
          this.push("break;");
        }
        return;
      }

      case "continue": {
        const targetId = this.currentHir.jumpOf(s.id);
        if (targetId !== undefined && this.jumpTargets.has(targetId!)) {
          const cont = this.jumpTargets.get(targetId!)!.continueLabel;
          if (cont !== undefined) {
            this.emitGoto(cont!);
            return;
          }
        }
        this.push("continue;");
        return;
      }

      case "throw":
        throw this.unsupported("'throw' statements", sSpan);
      case "try":
        throw this.unsupported("'try/catch/finally' statements", sSpan);
      case "unsafe":
        throw this.unsupported("'unsafe' blocks", sSpan);
      case "debugger":
        return;
    }
  }

  /** @throws {CompileError} */
  private emitDeclarator(
    this: Mut<this>,
    d: Ref<Declarator>,
    stmtLocal: LocalId | undefined = undefined,
  ): void {
    const dSpan = sp(d.start, d.end);
    if (d.target.kind === "ident") {
      const localId =
        this.currentHir.localOf(d.target.id) ??
        this.currentHir.localOf(d.id) ??
        stmtLocal;
      if (localId === undefined) return;
      const locType = this.checked.tables.arenas.localOf(localId!)!.type;
      const locName = this.checked.tables.arenas.localOf(localId!)!.name;
      const cT = this.cValueType(locType, dSpan);
      if (this.capturedByRefLocals.has(localId!) && !this.isRefType(locType)) {
        const boxName = `box_${cIdent(locName)}_${localId}`;
        this.boxedPtrNames.set(localId!, boxName);
        this.localNames.set(localId!, `(*${boxName})`);
        this.localTypes.set(localId!, locType);
        this.push(`${cT} *${boxName} = (${cT} *)fsh_alloc(sizeof(${cT}));`);
        if (d.init !== undefined) {
          const raw = this.emitExpr(d.init!);
          const exprT = this.exprType(d.init!);
          const coerced = this.coerce(raw, exprT, locType, dSpan);
          this.push(`*${boxName} = ${coerced};`);
        } else {
          this.push(`memset(${boxName}, 0, sizeof(${cT}));`);
        }
        this.push(`(void)${boxName};`);
        return;
      }
      const name = this.localName(localId!);
      if (d.init !== undefined) {
        const raw = this.emitExpr(d.init!);
        const exprT = this.exprType(d.init!);
        const coerced = this.coerce(raw, exprT, locType, dSpan);
        this.push(`${cT} ${name} = ${coerced};`);
      } else {
        this.push(`${cT} ${name};`);
        this.push(`memset(&${name}, 0, sizeof(${name}));`);
      }
      this.push(`(void)${name};`);
      return;
    }
    if (d.init === undefined) {
      throw this.unsupported("uninitialized destructuring declarations", dSpan);
    }
    const raw = this.emitExpr(d.init!);
    const exprT = this.exprType(d.init!);
    const tmp = this.freshTemp();
    const tmpC = this.cValueType(exprT, dSpan);
    this.push(`${tmpC} ${tmp} = ${raw};`);
    this.bindPatternDecl(d.target, tmp, exprT);
  }

  // Binds variables from a destructuring pattern (object, tuple, array) in a `let`/`const`.
  /** @throws {CompileError} */
  private bindPatternDecl(
    this: Mut<this>,
    pat: Ref<Pattern>,
    srcExpr: string,
    srcType: Type,
    fallbackLocal: LocalId | undefined = undefined,
  ): void {
    const pSpan = sp(pat.start, pat.end);
    const uSrc = this.derefType(srcType);

    if (pat.kind === "ident") {
      const localId = this.currentHir.localOf(pat.id) ?? fallbackLocal;
      if (localId === undefined) return;
      const locType = this.checked.tables.arenas.localOf(localId!)!.type;
      const cT = this.cValueType(locType, pSpan);
      const name = this.localName(localId!);
      const coerced = this.coerce(srcExpr, srcType, locType, pSpan);
      this.push(`${cT} ${name} = ${coerced};`);
      this.push(`(void)${name};`);
      return;
    }

    if (pat.kind === "array") {
      if (pat.rest !== undefined) {
        throw this.unsupported("rest elements in destructuring patterns", pSpan);
      }
      if (typeof uSrc !== "string" && this.typing().rec(uSrc).kind === "object") {
        const fields = this.typing().rec(uSrc as ObjectType).fields.clone();
        for (let i: usize = 0; i < pat.elements.length; i++) {
          if (pat.elements[i] === undefined) continue;
          const el: Ref<Pattern> = pat.elements[i]!;
          const key = `${i}`;
          let fType: Type = "i64";
          for (let j: usize = 0; j < fields.length; j++) {
            if (fields[j]!.name === key) {
              fType = fields[j]!.type;
              break;
            }
          }
          const fieldExpr = `${srcExpr}.f_${cIdent(key)}`;
          this.bindPatternDecl(el, fieldExpr, fType);
        }
        return;
      }
      if (typeof uSrc !== "string" && this.typing().rec(uSrc).kind === "array") {
        const elemT = this.typing().rec(uSrc as ArrayType).element;
        const arrC = this.cType(uSrc, pSpan);
        for (let i: usize = 0; i < pat.elements.length; i++) {
          if (pat.elements[i] === undefined) continue;
          const el: Ref<Pattern> = pat.elements[i]!;
          const elemVal = `${arrC}_get(&${srcExpr}, ${i})`;
          this.bindPatternDecl(el, elemVal, elemT);
        }
        return;
      }
      if (typeof uSrc !== "string" && this.typing().rec(uSrc).kind === "fixed") {
        const elemT = this.typing().rec(uSrc as FixedType).element;
        const size = this.typing().rec(uSrc as FixedType).size;
        for (let i: usize = 0; i < pat.elements.length; i++) {
          if (pat.elements[i] === undefined) continue;
          const el: Ref<Pattern> = pat.elements[i]!;
          const elemVal = `${srcExpr}.data[fsh_bounds(${i}, ${size})]`;
          this.bindPatternDecl(el, elemVal, elemT);
        }
        return;
      }
      throw this.unsupported("array destructuring on this type", pSpan);
    }

    if (pat.kind === "object") {
      if (pat.rest !== undefined) {
        throw this.unsupported("rest properties in object destructuring", pSpan);
      }
      for (const prop of pat.props) {
        if (typeof prop.key !== "string") {
          throw this.unsupported(
            "computed keys in object destructuring",
            sp(prop.start, prop.end),
          );
        }
        const key = prop.key as string;
        const fieldAccess = this.readFieldExpr(
          srcExpr,
          uSrc,
          key,
          false,
          sp(prop.start, prop.end),
        );
        this.bindPatternDecl(prop.value, fieldAccess.expr, fieldAccess.type);
      }
      return;
    }

    if (pat.kind === "default") {
      throw this.unsupported("default values in destructuring patterns", pSpan);
    }

    throw this.unsupported(`destructuring pattern '${pat.kind}'`, pSpan);
  }

  /** @throws {CompileError} */
  private emitForOf(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>,
  ): void {
    const sSpan = sp(s.start, s.end);
    const brk = this.freshLabel("brk");
    const cont = this.freshLabel("cont");
    this.jumpTargets.set(s.id, { breakLabel: brk, continueLabel: cont });

    const iterVal = this.emitExpr(s.right);
    const rightT = this.exprType(s.right);
    const iterType = this.derefType(rightT);
    const iterTmp = this.freshTemp();
    const idxTmp = this.freshTemp();

    this.push("{");
    this.indent++;

    let elemType: Type;
    let lenExpr: string;
    let getElemExpr: string;

    if (iterType === "string") {
      const coerced = this.coerce(iterVal, rightT, "string", sSpan);
      this.push(`fsh_str ${iterTmp} = ${coerced};`);
      elemType = "string";
      lenExpr = `${iterTmp}.len`;
      getElemExpr = `fsh_str_char_at(${iterTmp}, (int64_t)${idxTmp})`;
    } else if (
      typeof iterType !== "string" &&
      this.typing().rec(iterType).kind === "array"
    ) {
      const elemT = this.typing().rec(iterType as ArrayType).element;
      const arrC = this.cType(iterType, sSpan);
      const coerced = this.coerce(iterVal, rightT, iterType, sSpan);
      this.push(`${arrC} ${iterTmp} = ${coerced};`);
      elemType = elemT;
      lenExpr = `${iterTmp}.len`;
      getElemExpr = `${iterTmp}.data[${idxTmp}]`;
    } else if (
      typeof iterType !== "string" &&
      this.typing().rec(iterType).kind === "fixed"
    ) {
      const elemT = this.typing().rec(iterType as FixedType).element;
      const size = this.typing().rec(iterType as FixedType).size;
      const fixC = this.cType(iterType, sSpan);
      const coerced = this.coerce(iterVal, rightT, iterType, sSpan);
      this.push(`${fixC} ${iterTmp} = ${coerced};`);
      elemType = elemT;
      lenExpr = `${size}`;
      getElemExpr = `${iterTmp}.data[${idxTmp}]`;
    } else {
      throw this.unsupported("'for...of' over this iterable type", sSpan);
    }

    this.push(
      `for (size_t ${idxTmp} = 0; ${idxTmp} < ${lenExpr}; ${idxTmp}++) {`,
    );
    this.indent++;

    if (s.left.kind === "let") {
      const decl: Ref<Declarator> = s.left.declarations[0]!;
      const fallback =
        this.currentHir.localOf(s.left.id) ??
        this.currentHir.localOf(decl.id) ??
        this.currentHir.localOf(s.id);
      this.bindPatternDecl(decl.target, getElemExpr, elemType, fallback);
    } else if (
      s.left.kind === "ident" ||
      s.left.kind === "array" ||
      s.left.kind === "object"
    ) {
      this.assignPattern(s.left, getElemExpr, elemType);
    } else {
      throw this.unsupported("'for...of' target form", sSpan);
    }

    this.emitStmts(s.body);
    this.emitLabel(cont);
    this.indent--;
    this.push("}");
    this.emitLabel(brk);
    this.indent--;
    this.push("}");
  }

  /** @throws {CompileError} */
  private emitSwitch(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "switch" }>>,
  ): void {
    const sSpan = sp(s.start, s.end);
    const brk = this.freshLabel("sw_brk");
    this.jumpTargets.set(s.id, { breakLabel: brk, continueLabel: undefined });

    const discVal = this.emitExpr(s.discriminant);
    const rawDiscT = this.exprType(s.discriminant);
    const discType = this.derefType(rawDiscT);
    const discC = this.cValueType(discType, sSpan);
    const discTmp = this.freshTemp();
    const coercedDisc = this.coerce(discVal, rawDiscT, discType, sSpan);

    this.push("{");
    this.indent++;
    this.push(`${discC} ${discTmp} = ${coercedDisc};`);

    let caseLabels: string[] = [];
    let defaultIdx: i64 = -1;
    for (let i: usize = 0; i < s.cases.length; i++) {
      caseLabels.push(this.freshLabel(`case_${i}`));
      if (s.cases[i]!.test === undefined) defaultIdx = i as i64;
    }

    for (let i: usize = 0; i < s.cases.length; i++) {
      if (s.cases[i]!.test === undefined) continue;
      const tv = this.emitExpr(s.cases[i]!.test!);
      const testT = this.exprType(s.cases[i]!.test!);
      const eq = this.emitEquality(
        "===",
        discTmp,
        discType,
        tv,
        testT,
        sp(s.cases[i]!.start, s.cases[i]!.end),
      );
      this.emitIfGoto(eq, caseLabels[i]!);
    }
    if (defaultIdx >= 0) {
      this.emitGoto(caseLabels[defaultIdx as usize]!);
    } else {
      this.emitGoto(brk);
    }
    for (let i: usize = 0; i < s.cases.length; i++) {
      this.emitLabel(caseLabels[i]!);
      this.emitStmts(s.cases[i]!.body);
    }
    this.emitLabel(brk);
    this.indent--;
    this.push("}");
  }

  /** @throws {CompileError} */
  private emitCondition(this: Mut<this>, e: Ref<Expr>): string {
    const v = this.emitExpr(e);
    const et = this.exprType(e);
    const t = this.derefType(et);
    if (t === "boolean") return v;
    if (isNumeric(t)) return `((${v}) != 0)`;
    if (t === "string") return `((${v}).len != 0)`;
    return `((bool)(${v}))`;
  }

  // Reads a field from a struct/class/variant/object expression.
  /** @throws {CompileError} */
  private readFieldExpr(
    this: Mut<this>,
    objExpr: string,
    objType: Type,
    fieldName: string,
    isPtr: boolean,
    at: Ref<Span>,
  ): { expr: string; type: Type } {
    const u = this.derefType(objType);
    const op = isPtr ? "->" : ".";
    if (typeof u !== "string") {
      const r = this.typing().rec(u);
      if (r.kind === "object") {
        for (let i: usize = 0; i < r.fields.length; i++) {
          if (r.fields[i]!.name === fieldName) {
            return {
              expr: `(${objExpr})${op}f_${cIdent(fieldName)}`,
              type: r.fields[i]!.type,
            };
          }
        }
      }
      if (r.kind === "class") {
        const path = this.classFieldPath(u as ClassType, fieldName);
        if (path !== undefined) {
          const ft = this.classFieldType(u as ClassType, fieldName) ?? "i64";
          return { expr: `(${objExpr})${op}${path!}`, type: ft };
        }
      }
      if (r.kind === "variant") {
        for (let i: usize = 0; i < r.fields.length; i++) {
          if (r.fields[i]!.name === fieldName) {
            return {
              expr: `(${objExpr})${op}f_${cIdent(fieldName)}`,
              type: r.fields[i]!.type,
            };
          }
        }
      }
    }
    throw this.unsupported(`field access '.${fieldName}'`, at);
  }

  private classFieldType(cls: ClassType, fieldName: string): Type | undefined {
    const rec = this.typing().rec(cls);
    for (let i: usize = 0; i < rec.fields.length; i++) {
      if (rec.fields[i]!.name === fieldName) return rec.fields[i]!.type;
    }
    if (rec.base !== undefined) return this.classFieldType(rec.base!, fieldName);
    return undefined;
  }

  // Emits an expression and returns a C expression string holding its value.
  /** @throws {CompileError} */
  private emitExpr(this: Mut<this>, e: Ref<Expr>): string {
    const eSpan = sp(e.start, e.end);
    const t = this.exprType(e);
    const ut = this.unwrapType(t);

    switch (e.kind) {
      case "int": {
        const spec = intSpecOf(ut);
        if (spec !== undefined) {
          if (spec.signed) {
            if (spec.bits === 64 && e.value === -9223372036854775808n) {
              return `((${spec.cType})INT64_MIN)`;
            }
            return `((${spec.cType})${e.value}LL)`;
          }
          return `((${spec.cType})${e.value}ULL)`;
        }
        if (isFloat(ut)) {
          const fc = this.cType(ut, eSpan);
          return `((${fc})${e.value}.0)`;
        }
        return `((int64_t)${e.value}LL)`;
      }

      case "float": {
        const lit = formatFloatC(e.value);
        if (ut === "f32") return `((float)${lit})`;
        return lit;
      }

      case "bool":
        return e.value ? "true" : "false";

      case "null":
        return "((uint8_t)0)";

      case "string": {
        const s = cStringLit(e.value);
        return `fsh_str_lit(${s.lit}, ${s.byteLen})`;
      }

      case "template":
        return this.emitTemplate(e);

      case "this":
        return "self";

      case "ident":
        return this.emitIdent(e);

      case "array":
        return this.emitArrayLiteral(e);

      case "object":
        return this.emitObjectLiteral(e);

      case "arrow":
      case "function":
        return this.emitClosureExpr(e);

      case "member":
        return this.emitMember(e);

      case "index":
        return this.emitIndex(e);

      case "call":
        return this.emitCall(e);

      case "new":
        return this.emitNew(e);

      case "instantiation":
        return this.emitExpr(e.expr);

      case "nonNull":
        return this.emitNonNull(e);

      case "unary":
        return this.emitUnary(e);

      case "update":
        return this.emitUpdate(e);

      case "binary":
        return this.emitBinary(e);

      case "conditional":
        return this.emitConditional(e);

      case "assign":
        return this.emitAssign(e);

      case "match":
        return this.emitMatch(e);

      case "as":
      case "satisfies":
      case "assertion": {
        const raw = this.emitExpr(e.expr);
        const fromT = this.exprType(e.expr);
        return this.coerce(raw, fromT, t, eSpan);
      }

      case "pipe": {
        const v = this.emitExpr(e.value);
        const vt = this.exprType(e.value);
        const tmp = this.freshTemp();
        const vtC = this.cValueType(vt, eSpan);
        this.push(`${vtC} ${tmp} = ${v};`);
        this.pipeTopics.push(tmp);
        const res = this.emitExpr(e.body);
        this.pipeTopics.pop();
        return res;
      }

      case "topic": {
        if (this.pipeTopics.length === 0) {
          throw this.unsupported("pipe topic outside pipe expression", eSpan);
        }
        return this.pipeTopics[this.pipeTopics.length - 1]!;
      }

      case "sequence": {
        let last = "";
        for (let i: usize = 0; i < e.exprs.length; i++) {
          const item = this.emitExpr(e.exprs[i]!);
          if (i + 1 < e.exprs.length) {
            if (item !== "") this.push(`(void)(${item});`);
          } else {
            last = item;
          }
        }
        return last;
      }

      case "destructure": {
        const raw = this.emitExpr(e.value);
        const exprT = this.exprType(e.value);
        const tmp = this.freshTemp();
        const exprC = this.cValueType(exprT, eSpan);
        this.push(`${exprC} ${tmp} = ${raw};`);
        this.assignPattern(e.pattern, tmp, exprT);
        return tmp;
      }

      case "bigint":
        throw this.unsupported("BigInt literals", eSpan);
      case "regex":
        throw this.unsupported("regular expression literals", eSpan);
      case "tagged":
        throw this.unsupported("tagged template literals", eSpan);
      case "throw":
        throw this.unsupported("'throw' expressions", eSpan);
      case "yield":
        throw this.unsupported("'yield' expressions", eSpan);
      case "comptime":
        throw this.unsupported("'comptime' expressions", eSpan);
      case "unsafe":
        throw this.unsupported("'unsafe' expressions", eSpan);
      case "matches":
      case "matchesPattern":
        throw this.unsupported("'matches' expressions", eSpan);
      case "meta":
        throw this.unsupported(`'${e.name}' meta expressions`, eSpan);
      case "import":
        throw this.unsupported("dynamic 'import()' expressions", eSpan);
      case "class":
        throw this.unsupported("class expressions", eSpan);
      case "spread":
        throw this.unsupported("spread expressions in this position", eSpan);
      case "super":
        throw this.unsupported("bare 'super' expressions", eSpan);
      case "privateName":
        throw this.unsupported("private name 'in' checks", eSpan);
    }
  }

  /** @throws {CompileError} */
  private emitIdent(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "ident" }>>,
  ): string {
    const eSpan = sp(e.start, e.end);
    const t = this.exprType(e);

    const called = this.currentHir.callOf(e.id);
    if (called !== undefined) {
      const targetBody = bodyOf(
        this.checked.tables.arenas,
        this.inst(called!),
      );
      if (targetBody.closure !== undefined) {
        return this.makeClosureValue(called!, eSpan);
      }
      const fn = this.fnName(called!);
      return `${fn}()`;
    }

    const localId = this.currentHir.localOf(e.id);
    if (localId !== undefined) {
      const name = this.localName(localId!);
      const declT = this.checked.tables.arenas.localOf(localId!)!.type;
      const uDecl = this.unwrapType(declT);
      const uCur = this.unwrapType(t);
      if (
        typeof uDecl !== "string" &&
        this.typing().rec(uDecl).kind === "union" &&
        uCur !== uDecl
      ) {
        return this.coerce(name, declT, t, eSpan);
      }
      return name;
    }

    if (typeof t !== "string" && this.typing().rec(t).kind === "literal") {
      const lr = this.typing().rec(t as LiteralType);
      if (typeof lr.value === "string") {
        const s = cStringLit(lr.value as string);
        return `fsh_str_lit(${s.lit}, ${s.byteLen})`;
      }
      if (typeof lr.value === "boolean") {
        return (lr.value as boolean) ? "true" : "false";
      }
      return `((int64_t)${lr.value as bigint}LL)`;
    }

    if (e.name === "undefined") return "((uint8_t)0)";
    if (e.name === "NaN") return "(0.0 / 0.0)";
    if (e.name === "Infinity") return "(1.0 / 0.0)";

    throw this.unsupported(`identifier '${e.name}'`, eSpan);
  }

  /** @throws {CompileError} */
  private emitTemplate(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "template" }>>,
  ): string {
    let acc = "";
    for (let i: usize = 0; i < e.quasis.length; i++) {
      const q = e.quasis[i]!;
      if (q.length > 0 || acc === "") {
        const lit = cStringLit(q);
        const piece = `fsh_str_lit(${lit.lit}, ${lit.byteLen})`;
        acc = acc === "" ? piece : `fsh_str_concat(${acc}, ${piece})`;
      }
      if (i < e.exprs.length) {
        const ev = this.emitExpr(e.exprs[i]!);
        const et = this.exprType(e.exprs[i]!);
        const sv = this.toStrExpr(
          ev,
          et,
          sp(e.exprs[i]!.start, e.exprs[i]!.end),
        );
        acc = acc === "" ? sv : `fsh_str_concat(${acc}, ${sv})`;
      }
    }
    if (acc === "") return 'fsh_str_lit("", 0)';
    const tmp = this.freshTemp();
    this.push(`fsh_str ${tmp} = ${acc};`);
    return tmp;
  }

  // Converts a value of Fish type `t` to `fsh_str` for template literals and `console.log`.
  /** @throws {CompileError} */
  private toStrExpr(this: Mut<this>, val: string, t: Type, at: Ref<Span>): string {
    const u = this.derefType(t);
    const actual = this.isRefType(this.unwrapType(t)) ? `(*(${val}))` : val;
    if (u === "string") return actual;
    if (u === "boolean") return `fsh_bool_to_str(${actual})`;
    if (u === "null") return 'fsh_str_lit("null", 4)';
    if (u === "void") return 'fsh_str_lit("undefined", 9)';
    if (isFloat(u)) return `fsh_f64_to_str((double)(${actual}))`;
    const spec = intSpecOf(u);
    if (spec !== undefined) {
      return spec.signed
        ? `fsh_i64_to_str((int64_t)(${actual}))`
        : `fsh_u64_to_str((uint64_t)(${actual}))`;
    }
    if (typeof u !== "string" && this.typing().rec(u).kind === "union") {
      const members = this.typing().rec(u as UnionType).members.clone();
      const srcTmp = this.freshTemp();
      const outTmp = this.freshTemp();
      const uC = this.cType(u, at);
      this.push(`${uC} ${srcTmp} = ${actual};`);
      this.push(`fsh_str ${outTmp} = fsh_str_lit("", 0);`);
      this.push(`switch (${srcTmp}.tag) {`);
      this.indent++;
      for (let i: usize = 0; i < members.length; i++) {
        this.push(`case ${i}u: {`);
        this.indent++;
        const s = this.toStrExpr(`${srcTmp}.u.v${i}`, members[i]!, at);
        this.push(`${outTmp} = ${s};`);
        this.push("break;");
        this.indent--;
        this.push("}");
      }
      this.push('default: fsh_panic("invalid union tag");');
      this.indent--;
      this.push("}");
      return outTmp;
    }
    throw this.unsupported("string conversion for this type", at);
  }

  /** @throws {CompileError} */
  private emitArrayLiteral(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "array" }>>,
  ): string {
    const eSpan = sp(e.start, e.end);
    const t = this.unwrapType(this.exprType(e));

    // Tuple literal (Fish types tuples as ObjectType with fields "0", "1", ...).
    if (typeof t !== "string" && this.typing().rec(t).kind === "object") {
      const fields = this.typing().rec(t as ObjectType).fields.clone();
      const cT = this.cType(t, eSpan);
      const tmp = this.freshTemp();
      this.push(`${cT} ${tmp};`);
      this.push(`memset(&${tmp}, 0, sizeof(${tmp}));`);
      for (let i: usize = 0; i < e.elements.length; i++) {
        if (e.elements[i] === undefined) continue;
        const el: Ref<Expr> = e.elements[i]!;
        const elSpan = sp(el.start, el.end);
        if (el.kind === "spread") {
          throw this.unsupported("spread in tuple literal", elSpan);
        }
        const v = this.emitExpr(el);
        const et = this.exprType(el);
        const key = `${i}`;
        let fType: Type = et;
        for (let j: usize = 0; j < fields.length; j++) {
          if (fields[j]!.name === key) {
            fType = fields[j]!.type;
            break;
          }
        }
        const coerced = this.coerce(v, et, fType, elSpan);
        this.push(`${tmp}.f_${cIdent(key)} = ${coerced};`);
      }
      return tmp;
    }

    // Fixed-size array literal.
    if (typeof t !== "string" && this.typing().rec(t).kind === "fixed") {
      const elemT = this.typing().rec(t as FixedType).element;
      const cT = this.cType(t, eSpan);
      const tmp = this.freshTemp();
      this.push(`${cT} ${tmp};`);
      this.push(`memset(&${tmp}, 0, sizeof(${tmp}));`);
      for (let i: usize = 0; i < e.elements.length; i++) {
        if (e.elements[i] === undefined) continue;
        const el: Ref<Expr> = e.elements[i]!;
        const v = this.emitExpr(el);
        const et = this.exprType(el);
        const coerced = this.coerce(v, et, elemT, sp(el.start, el.end));
        this.push(`${tmp}.data[${i}] = ${coerced};`);
      }
      return tmp;
    }

    // Dynamic array literal `T[]`.
    if (typeof t !== "string" && this.typing().rec(t).kind === "array") {
      const elemT = this.typing().rec(t as ArrayType).element;
      const arrC = this.cType(t, eSpan);
      const tmp = this.freshTemp();
      this.push(`${arrC} ${tmp} = ${arrC}_new(${e.elements.length});`);
      for (let i: usize = 0; i < e.elements.length; i++) {
        if (e.elements[i] === undefined) continue;
        const el: Ref<Expr> = e.elements[i]!;
        if (el.kind === "spread") {
          const sv = this.emitExpr(el.value);
          const spTmp = this.freshTemp();
          const idxTmp = this.freshTemp();
          this.push(`${arrC} ${spTmp} = ${sv};`);
          this.push(
            `for (size_t ${idxTmp} = 0; ${idxTmp} < ${spTmp}.len; ${idxTmp}++) {`,
          );
          this.indent++;
          this.push(`${arrC}_push(&${tmp}, ${spTmp}.data[${idxTmp}]);`);
          this.indent--;
          this.push("}");
        } else {
          const v = this.emitExpr(el);
          const et = this.exprType(el);
          const coerced = this.coerce(v, et, elemT, sp(el.start, el.end));
          this.push(`${arrC}_push(&${tmp}, ${coerced});`);
        }
      }
      return tmp;
    }

    throw this.unsupported("array literal of this type", eSpan);
  }

  /** @throws {CompileError} */
  private emitObjectLiteral(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "object" }>>,
  ): string {
    const eSpan = sp(e.start, e.end);
    const t = this.unwrapType(this.exprType(e));
    if (typeof t === "string" || this.typing().rec(t).kind !== "object") {
      throw this.unsupported("object literal of non-object type", eSpan);
    }
    const oFields = this.typing().rec(t as ObjectType).fields.clone();
    const cT = this.cType(t, eSpan);
    const tmp = this.freshTemp();
    this.push(`${cT} ${tmp};`);
    this.push(`memset(&${tmp}, 0, sizeof(${tmp}));`);

    for (let i: usize = 0; i < e.props.length; i++) {
      const p: Ref<ObjectProp> = e.props[i]!;
      const pSpan = sp(p.start, p.end);
      if (p.kind === "spread") {
        const sv = this.emitExpr(p.value);
        const rawSt = this.exprType(p.value);
        const st = this.derefType(rawSt);
        if (typeof st === "string" || this.typing().rec(st).kind !== "object") {
          throw this.unsupported("object spread of non-object", pSpan);
        }
        const sFields = this.typing().rec(st as ObjectType).fields.clone();
        const sTmp = this.freshTemp();
        const stC = this.cType(st, pSpan);
        this.push(`${stC} ${sTmp} = ${sv};`);
        for (const sf of sFields) {
          for (let k: usize = 0; k < oFields.length; k++) {
            if (oFields[k]!.name === sf.name) {
              const coerced = this.coerce(
                `${sTmp}.f_${cIdent(sf.name)}`,
                sf.type,
                oFields[k]!.type,
                pSpan,
              );
              this.push(`${tmp}.f_${cIdent(sf.name)} = ${coerced};`);
              break;
            }
          }
        }
      } else if (p.kind === "property") {
        if (typeof p.key !== "string") {
          throw this.unsupported(
            "computed property keys in object literals",
            pSpan,
          );
        }
        const key = p.key as string;
        const v = this.emitExpr(p.value);
        const vt = this.exprType(p.value);
        let fType: Type = vt;
        for (let k: usize = 0; k < oFields.length; k++) {
          if (oFields[k]!.name === key) {
            fType = oFields[k]!.type;
            break;
          }
        }
        const coerced = this.coerce(v, vt, fType, pSpan);
        this.push(`${tmp}.f_${cIdent(key)} = ${coerced};`);
      } else if (p.kind === "shorthand") {
        const localId = this.currentHir.localOf(p.id);
        if (localId === undefined) {
          throw this.unsupported(`shorthand property '${p.name}'`, pSpan);
        }
        const v = this.localName(localId!);
        const vt = this.checked.tables.arenas.localOf(localId!)!.type;
        let fType: Type = vt;
        for (let k: usize = 0; k < oFields.length; k++) {
          if (oFields[k]!.name === p.name) {
            fType = oFields[k]!.type;
            break;
          }
        }
        const coerced = this.coerce(v, vt, fType, pSpan);
        this.push(`${tmp}.f_${cIdent(p.name)} = ${coerced};`);
      } else {
        throw this.unsupported("methods/accessors in object literals", pSpan);
      }
    }
    return tmp;
  }

  // Emits a closure fat-pointer value for `closureId`.
  /** @throws {CompileError} */
  private makeClosureValue(
    this: Mut<this>,
    closureId: InstanceId,
    at: Ref<Span>,
  ): string {
    const closureType = this.inst(closureId).closure;
    if (closureType === undefined) {
      throw this.unsupported("closure without signature type", at);
    }
    const cParams = this.typing().rec(closureType!).params.clone();
    const cRet = this.typing().rec(closureType!).returns;
    const sig = this.closureSig(cParams, cRet, at);
    const fn = this.fnName(closureId);

    const captures =
      this.inst(closureId).captures === undefined
        ? undefined
        : this.inst(closureId).captures.clone();
    let envPtr = "NULL";
    if (captures !== undefined && captures!.size > 0) {
      const envStruct = this.ensureEnvStruct(closureId, at);
      const envTmp = this.freshTemp();
      this.push(
        `${envStruct} *${envTmp} = (${envStruct} *)fsh_alloc(sizeof(${envStruct}));`,
      );
      let capIdx: usize = 0;
      for (const [innerLocal, outerTarget] of captures!) {
        const byRef =
          outerTarget === "this" ||
          this.isCaptureByRef(closureId, innerLocal, capIdx);
        capIdx++;
        if (outerTarget === "this") {
          this.push(`${envTmp}->c_${innerLocal} = self;`);
        } else {
          const outerLocal = outerTarget as LocalId;
          const outerName = this.localName(outerLocal);
          const outerT = this.checked.tables.arenas.localOf(outerLocal)!.type;
          if (byRef) {
            if (this.boxedPtrNames.has(outerLocal)) {
              const bp = this.boxedPtrNames.get(outerLocal)!;
              this.push(`${envTmp}->c_${innerLocal} = ${bp};`);
            } else if (this.isRefType(outerT)) {
              this.push(`${envTmp}->c_${innerLocal} = ${outerName};`);
            } else {
              this.push(`${envTmp}->c_${innerLocal} = &(${outerName});`);
            }
          } else {
            const innerT = this.checked.tables.arenas.localOf(innerLocal)!.type;
            const coerced = this.coerce(outerName, outerT, innerT, at);
            this.push(`${envTmp}->c_${innerLocal} = ${coerced};`);
          }
        }
      }
      envPtr = `(void *)${envTmp}`;
    }

    const tmp = this.freshTemp();
    this.push(`${sig.name} ${tmp} = { ${fn}, ${envPtr} };`);
    return tmp;
  }

  /** @throws {CompileError} */
  private emitClosureExpr(this: Mut<this>, e: Ref<Expr>): string {
    const id = this.currentHir.callOf(e.id);
    if (id === undefined) {
      throw this.unsupported(
        "uncompiled function/arrow expression",
        sp(e.start, e.end),
      );
    }
    return this.makeClosureValue(id!, sp(e.start, e.end));
  }

  /** @throws {CompileError} */
  private emitMember(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "member" }>>,
  ): string {
    const eSpan = sp(e.start, e.end);
    const t = this.exprType(e);

    // Enum literal member (e.g. `Color.Red`).
    if (typeof t !== "string" && this.typing().rec(t).kind === "literal") {
      const lr = this.typing().rec(t as LiteralType);
      if (typeof lr.value === "string") {
        const s = cStringLit(lr.value as string);
        return `fsh_str_lit(${s.lit}, ${s.byteLen})`;
      }
      if (typeof lr.value === "boolean") {
        return (lr.value as boolean) ? "true" : "false";
      }
      return `((int64_t)${lr.value as bigint}LL)`;
    }

    // Unit enum variant (e.g. `Shape.Point` with no payload).
    const ut = this.unwrapType(t);
    if (typeof ut !== "string" && this.typing().rec(ut).kind === "variant") {
      const cT = this.cType(ut, eSpan);
      const tmp = this.freshTemp();
      this.push(`${cT} ${tmp};`);
      this.push(`memset(&${tmp}, 0, sizeof(${tmp}));`);
      return tmp;
    }

    // Math constants.
    if (e.object.kind === "ident" && e.object.name === "Math") {
      if (e.name === "PI") return "3.14159265358979323846";
      if (e.name === "E") return "2.71828182845904523536";
      if (e.name === "LN2") return "0.69314718055994530942";
      if (e.name === "LN10") return "2.30258509299404568402";
      if (e.name === "SQRT2") return "1.41421356237309504880";
    }

    // Getter call.
    const getterId = this.currentHir.callOf(e.id);
    if (getterId !== undefined) {
      const hasGetterSelf =
        bodyOf(this.checked.tables.arenas, this.inst(getterId!)).self !==
        undefined;
      const fn = this.fnName(getterId!);
      if (hasGetterSelf) {
        const gType = bodyOf(
          this.checked.tables.arenas,
          this.inst(getterId!),
        ).self!.type;
        const recv = this.emitReceiverPtr(e.object, gType, eSpan);
        return `${fn}(${recv})`;
      }
      return `${fn}()`;
    }

    // Optional chaining `obj?.prop` on Option (`T | null`).
    if (e.optional) {
      return this.emitOptionalMember(e);
    }

    const objVal = this.emitExpr(e.object);
    const objT = this.exprType(e.object);
    const isPtr =
      e.object.kind === "this" || this.isRefType(this.unwrapType(objT));
    const uObj = this.derefType(objT);

    // `.length` on string, array, fixed array.
    if (e.name === "length") {
      const op = isPtr ? "->" : ".";
      const tC = this.cType(t, eSpan);
      if (uObj === "string") {
        return `((${tC})((${objVal})${op}len))`;
      }
      if (typeof uObj !== "string" && this.typing().rec(uObj).kind === "array") {
        return `((${tC})((${objVal})${op}len))`;
      }
      if (typeof uObj !== "string" && this.typing().rec(uObj).kind === "fixed") {
        const size = this.typing().rec(uObj as FixedType).size;
        return `((${tC})${size})`;
      }
    }

    // Narrowed field access on a union (e.g. `shape.kind`).
    if (typeof uObj !== "string" && this.typing().rec(uObj).kind === "union") {
      const members = this.typing().rec(uObj as UnionType).members.clone();
      const srcTmp = this.freshTemp();
      const outTmp = this.freshTemp();
      const objC = this.cType(uObj, eSpan);
      const outC = this.cValueType(t, eSpan);
      this.push(
        `${objC} ${srcTmp} = ${isPtr ? `(*(${objVal}))` : objVal};`,
      );
      this.push(`${outC} ${outTmp};`);
      this.push(`memset(&${outTmp}, 0, sizeof(${outTmp}));`);
      this.push(`switch (${srcTmp}.tag) {`);
      this.indent++;
      for (let i: usize = 0; i < members.length; i++) {
        const m = this.unwrapType(members[i]!);
        if (typeof m === "string") continue;
        const mk = this.typing().rec(m).kind;
        if (mk === "object" || mk === "class") {
          const fa = this.readFieldExpr(
            `${srcTmp}.u.v${i}`,
            m,
            e.name,
            false,
            eSpan,
          );
          this.push(`case ${i}u: {`);
          this.indent++;
          const coerced = this.coerce(fa.expr, fa.type, t, eSpan);
          this.push(`${outTmp} = ${coerced};`);
          this.push("break;");
          this.indent--;
          this.push("}");
        }
      }
      this.push('default: fsh_panic("invalid union tag");');
      this.indent--;
      this.push("}");
      return outTmp;
    }

    const field = this.readFieldExpr(objVal, objT, e.name, isPtr, eSpan);
    return this.coerce(field.expr, field.type, t, eSpan);
  }

  /** @throws {CompileError} */
  private emitOptionalMember(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "member" }>>,
  ): string {
    const eSpan = sp(e.start, e.end);
    const objVal = this.emitExpr(e.object);
    const rawObjT = this.exprType(e.object);
    const isPtr =
      e.object.kind === "this" || this.isRefType(this.unwrapType(rawObjT));
    const objT = this.derefType(rawObjT);
    const resT = this.exprType(e);
    if (typeof objT === "string" || this.typing().rec(objT).kind !== "union") {
      throw this.unsupported("optional chaining on non-union type", eSpan);
    }
    const members = this.typing().rec(objT as UnionType).members.clone();
    const nullIdx = this.unionMemberIndex(objT as UnionType, "null");
    const srcTmp = this.freshTemp();
    const outTmp = this.freshTemp();
    const objC = this.cType(objT, eSpan);
    const resC = this.cValueType(resT, eSpan);
    this.push(`${objC} ${srcTmp} = ${isPtr ? `(*(${objVal}))` : objVal};`);
    this.push(`${resC} ${outTmp};`);
    this.push(`memset(&${outTmp}, 0, sizeof(${outTmp}));`);
    this.push(`switch (${srcTmp}.tag) {`);
    this.indent++;
    if (nullIdx >= 0) {
      this.push(`case ${nullIdx}u: {`);
      this.indent++;
      const nullVal = this.coerce("((uint8_t)0)", "null", resT, eSpan);
      this.push(`${outTmp} = ${nullVal};`);
      this.push("break;");
      this.indent--;
      this.push("}");
    }
    for (let i: usize = 0; i < members.length; i++) {
      if ((i as i64) === nullIdx) continue;
      const m = members[i]!;
      this.push(`case ${i}u: {`);
      this.indent++;
      const fa = this.readFieldExpr(
        `${srcTmp}.u.v${i}`,
        m,
        e.name,
        false,
        eSpan,
      );
      const coerced = this.coerce(fa.expr, fa.type, resT, eSpan);
      this.push(`${outTmp} = ${coerced};`);
      this.push("break;");
      this.indent--;
      this.push("}");
    }
    this.push('default: fsh_panic("invalid union tag");');
    this.indent--;
    this.push("}");
    return outTmp;
  }

  /** @throws {CompileError} */
  private emitIndex(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "index" }>>,
  ): string {
    const eSpan = sp(e.start, e.end);
    if (e.optional) throw this.unsupported("optional indexing '?.'", eSpan);
    const objVal = this.emitExpr(e.object);
    const objT = this.exprType(e.object);
    const isPtr =
      e.object.kind === "this" || this.isRefType(this.unwrapType(objT));
    const uObj = this.derefType(objT);
    const resT = this.exprType(e);

    // Tuple indexing with constant integer literal (e.g. `pair[0]`).
    if (typeof uObj !== "string" && this.typing().rec(uObj).kind === "object") {
      if (e.index.kind !== "int") {
        throw this.unsupported("dynamic tuple indexing", eSpan);
      }
      const key = `${e.index.value}`;
      const fa = this.readFieldExpr(objVal, objT, key, isPtr, eSpan);
      return this.coerce(fa.expr, fa.type, resT, eSpan);
    }

    const idxVal = this.emitExpr(e.index);
    const idx64 = `((int64_t)(${idxVal}))`;

    if (typeof uObj !== "string" && this.typing().rec(uObj).kind === "array") {
      const elemT = this.typing().rec(uObj as ArrayType).element;
      const arrC = this.cType(uObj, eSpan);
      let arrPtr: string;
      if (isPtr) {
        arrPtr = objVal;
      } else {
        const tmp = this.freshTemp();
        this.push(`${arrC} ${tmp} = ${objVal};`);
        arrPtr = `&${tmp}`;
      }
      const raw = `${arrC}_get(${arrPtr}, ${idx64})`;
      return this.coerce(raw, elemT, resT, eSpan);
    }

    if (typeof uObj !== "string" && this.typing().rec(uObj).kind === "fixed") {
      const elemT = this.typing().rec(uObj as FixedType).element;
      const size = this.typing().rec(uObj as FixedType).size;
      const op = isPtr ? "->" : ".";
      const raw = `(${objVal})${op}data[fsh_bounds(${idx64}, ${size})]`;
      return this.coerce(raw, elemT, resT, eSpan);
    }

    if (uObj === "string") {
      const sVal = isPtr ? `(*(${objVal}))` : objVal;
      return `fsh_str_char_at(${sVal}, ${idx64})`;
    }

    throw this.unsupported("indexing on this type", eSpan);
  }

  // Emits a pointer expression for a method receiver of expected class type `targetClass`.
  /** @throws {CompileError} */
  private emitReceiverPtr(
    this: Mut<this>,
    obj: Ref<Expr>,
    targetClass: ClassType,
    at: Ref<Span>,
  ): string {
    const objT = this.exprType(obj);
    const uObj = this.derefType(objT);
    const depth =
      typeof uObj !== "string" && this.typing().rec(uObj).kind === "class"
        ? this.baseDepth(uObj as ClassType, targetClass)
        : 0;

    let ptr: string;
    if (obj.kind === "this") {
      ptr = "self";
    } else if (obj.kind === "ident") {
      const localId = this.currentHir.localOf(obj.id);
      if (localId !== undefined) {
        const name = this.localName(localId!);
        ptr = this.isRefType(this.unwrapType(objT)) ? name : `(&${name})`;
      } else {
        const v = this.emitExpr(obj);
        const tmp = this.freshTemp();
        const uObjC = this.cValueType(uObj, at);
        this.push(`${uObjC} ${tmp} = ${v};`);
        ptr = `(&${tmp})`;
      }
    } else if (this.isPlaceExpr(obj)) {
      const lval = this.emitLValue(obj);
      ptr = this.isRefType(this.unwrapType(objT)) ? lval : `(&(${lval}))`;
    } else {
      const v = this.emitExpr(obj);
      const tmp = this.freshTemp();
      const uObjC = this.cValueType(uObj, at);
      this.push(`${uObjC} ${tmp} = ${v};`);
      ptr = `(&${tmp})`;
    }

    for (let i: i64 = 0; i < depth; i++) {
      ptr = `(&(${ptr})->_base)`;
    }
    return ptr;
  }

  private isPlaceExpr(e: Ref<Expr>): boolean {
    return (
      e.kind === "ident" ||
      e.kind === "this" ||
      e.kind === "member" ||
      e.kind === "index"
    );
  }

  /** @throws {CompileError} */
  private emitLValue(this: Mut<this>, e: Ref<Expr>): string {
    const eSpan = sp(e.start, e.end);
    if (e.kind === "ident") {
      const localId = this.currentHir.localOf(e.id);
      if (localId !== undefined) return this.localName(localId!);
      throw this.unsupported(`assignment target '${e.name}'`, eSpan);
    }
    if (e.kind === "this") return "(*self)";
    if (e.kind === "member") {
      const objT = this.exprType(e.object);
      const isPtr =
        e.object.kind === "this" || this.isRefType(this.unwrapType(objT));
      const base =
        e.object.kind === "this"
          ? "self"
          : this.isPlaceExpr(e.object)
            ? this.emitLValue(e.object)
            : this.emitExpr(e.object);
      const fa = this.readFieldExpr(base, objT, e.name, isPtr, eSpan);
      return fa.expr;
    }
    if (e.kind === "index") {
      const objT = this.exprType(e.object);
      const isPtr =
        e.object.kind === "this" || this.isRefType(this.unwrapType(objT));
      const uObj = this.derefType(objT);
      const base =
        e.object.kind === "this"
          ? "self"
          : this.isPlaceExpr(e.object)
            ? this.emitLValue(e.object)
            : this.emitExpr(e.object);
      if (typeof uObj !== "string" && this.typing().rec(uObj).kind === "array") {
        const idxVal = this.emitExpr(e.index);
        const idxTmp = this.freshTemp();
        this.push(`int64_t ${idxTmp} = (int64_t)(${idxVal});`);
        const op = isPtr ? "->" : ".";
        return `(${base})${op}data[fsh_bounds(${idxTmp}, (${base})${op}len)]`;
      }
      if (typeof uObj !== "string" && this.typing().rec(uObj).kind === "fixed") {
        const size = this.typing().rec(uObj as FixedType).size;
        const idxVal = this.emitExpr(e.index);
        const idxTmp = this.freshTemp();
        this.push(`int64_t ${idxTmp} = (int64_t)(${idxVal});`);
        const op = isPtr ? "->" : ".";
        return `(${base})${op}data[fsh_bounds(${idxTmp}, ${size})]`;
      }
      if (typeof uObj !== "string" && this.typing().rec(uObj).kind === "object") {
        if (e.index.kind === "int") {
          const fa = this.readFieldExpr(
            base,
            objT,
            `${e.index.value}`,
            isPtr,
            eSpan,
          );
          return fa.expr;
        }
      }
      throw this.unsupported("indexed assignment on this type", eSpan);
    }
    if (e.kind === "nonNull") return this.emitLValue(e.expr);
    throw this.unsupported(`assignment target '${e.kind}'`, eSpan);
  }

  /** @throws {CompileError} */
  private emitCall(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
  ): string {
    const eSpan = sp(e.start, e.end);
    const resT = this.exprType(e);

    // 1. Built-in `console.log` / `console.error` / `console.warn` / `console.info`.
    if (
      e.callee.kind === "member" &&
      e.callee.object.kind === "ident" &&
      e.callee.object.name === "console"
    ) {
      const method = e.callee.name;
      if (
        method === "log" ||
        method === "error" ||
        method === "warn" ||
        method === "info"
      ) {
        const fp = method === "error" || method === "warn" ? "stderr" : "stdout";
        for (let i: usize = 0; i < e.args.length; i++) {
          if (i > 0) this.push(`fputc(' ', ${fp});`);
          const arg: Ref<Expr> = e.args[i]!;
          const av = this.emitExpr(arg);
          const at = this.exprType(arg);
          const sv = this.toStrExpr(av, at, sp(arg.start, arg.end));
          this.push(`fsh_print_str(${fp}, ${sv});`);
        }
        this.push(`fputc('\\n', ${fp});`);
        return "";
      }
    }

    // 2. Built-in `assert(cond, msg?)`.
    if (e.callee.kind === "ident" && e.callee.name === "assert") {
      if (e.args.length >= 1) {
        const cond = this.emitCondition(e.args[0]!);
        let msg = '"assertion failed"';
        if (e.args.length >= 2) {
          const arg1: Ref<Expr> = e.args[1]!;
          if (arg1.kind === "string") {
            msg = cStringLit(arg1.value).lit;
          }
        }
        this.push(`if (!(${cond})) fsh_panic(${msg});`);
      }
      return "";
    }

    // 3. Built-in `process.exit(code)`.
    if (
      e.callee.kind === "member" &&
      e.callee.object.kind === "ident" &&
      e.callee.object.name === "process" &&
      e.callee.name === "exit"
    ) {
      const code = e.args.length > 0 ? this.emitExpr(e.args[0]!) : "0";
      this.push(`exit((int)(${code}));`);
      return "";
    }

    // 4. Data-carrying enum variant constructor (e.g. `Shape.Circle(5.0)`).
    const uRes = this.unwrapType(resT);
    const directCallId = this.currentHir.callOf(e.id);
    if (
      directCallId === undefined &&
      typeof uRes !== "string" &&
      this.typing().rec(uRes).kind === "variant"
    ) {
      const vFields = this.typing().rec(uRes as VariantType).fields.clone();
      const cT = this.cType(uRes, eSpan);
      const tmp = this.freshTemp();
      this.push(`${cT} ${tmp};`);
      this.push(`memset(&${tmp}, 0, sizeof(${tmp}));`);
      for (let i: usize = 0; i < e.args.length && i < vFields.length; i++) {
        const arg: Ref<Expr> = e.args[i]!;
        const av = this.emitExpr(arg);
        const at = this.exprType(arg);
        const f: Ref<Field> = vFields[i]!;
        const coerced = this.coerce(av, at, f.type, sp(arg.start, arg.end));
        this.push(`${tmp}.f_${cIdent(f.name)} = ${coerced};`);
      }
      return tmp;
    }

    // 5. Direct call to a checked Fish function / method / `super(...)` (closures go to step 7 with `_env`).
    if (
      directCallId !== undefined &&
      bodyOf(this.checked.tables.arenas, this.inst(directCallId!)).closure ===
        undefined
    ) {
      const targetId = directCallId!;
      const targetReturns = this.inst(targetId).returns;
      const hasTargetSelf =
        bodyOf(this.checked.tables.arenas, this.inst(targetId)).self !==
        undefined;
      const targetIsCtor =
        hasTargetSelf &&
        bodyOf(this.checked.tables.arenas, this.inst(targetId)).self!
          .constructor;
      const targetHir = lowerInstance(this.checked.tables.arenas, targetId);
      const fn = this.fnName(targetId);

      let cArgs: string[] = [];

      if (e.callee.kind === "super") {
        cArgs.push("(&self->_base)");
      } else if (hasTargetSelf && e.callee.kind === "member") {
        const selfT = bodyOf(
          this.checked.tables.arenas,
          this.inst(targetId),
        ).self!.type;
        const recv = this.emitReceiverPtr(e.callee.object, selfT, eSpan);
        cArgs.push(recv);
      }

      let paramTypes: Type[] = [];
      const pCount = bodyOf(
        this.checked.tables.arenas,
        this.inst(targetId),
      ).params.length;
      for (let i: usize = 0; i < pCount; i++) {
        const p = bodyOf(
          this.checked.tables.arenas,
          this.inst(targetId),
        ).params[i]!.clone();
        if (p.pattern.kind === "ident" && p.pattern.name === "this") continue;
        const pLocal =
          targetHir.localOf(p.pattern.id) ?? targetHir.localOf(p.id);
        if (pLocal !== undefined) {
          paramTypes.push(this.checked.tables.arenas.localOf(pLocal!)!.type);
        } else {
          paramTypes.push(targetHir.typeOf(p.pattern.id) ?? "i64");
        }
      }

      if (e.args.length < paramTypes.length) {
        throw this.unsupported("omitted default arguments", eSpan);
      }

      for (let i: usize = 0; i < e.args.length; i++) {
        const argExpr: Ref<Expr> = e.args[i]!;
        const av = this.emitExpr(argExpr);
        const at = this.exprType(argExpr);
        const expected =
          i < paramTypes.length
            ? paramTypes[i]!
            : (this.currentHir.coercionOf(argExpr.id) ?? at);
        cArgs.push(
          this.coerce(av, at, expected, sp(argExpr.start, argExpr.end)),
        );
      }

      const callExpr = `${fn}(${cArgs.join(", ")})`;
      const targetRetC = this.cType(targetReturns, eSpan);
      if (targetRetC === "void" || targetIsCtor) {
        this.push(`${callExpr};`);
        return "";
      }
      const tmp = this.freshTemp();
      this.push(`${targetRetC} ${tmp} = ${callExpr};`);
      return this.coerce(tmp, targetReturns, resT, eSpan);
    }

    // 6. Built-in methods on `string`, `Array`, `Math`.
    if (e.callee.kind === "member") {
      const builtin = this.tryEmitBuiltinMethod(e, e.callee);
      if (builtin !== undefined) return builtin!;
    }

    // 7. Indirect call through a closure / function / callable dyn value.
    const rawCalleeT = this.exprType(e.callee);
    const calleeT = this.derefType(rawCalleeT);
    if (
      typeof calleeT !== "string" &&
      (this.typing().rec(calleeT).kind === "closure" ||
        this.typing().rec(calleeT).kind === "function" ||
        this.typing().rec(calleeT).kind === "dyn")
    ) {
      const calleeVal = this.emitExpr(e.callee);
      const calleeC = this.cType(calleeT, eSpan);
      const fnTmp = this.freshTemp();
      this.push(`${calleeC} ${fnTmp} = ${calleeVal};`);

      let paramTypes: Type[] = [];
      let retType: Type = resT;
      const cr = this.typing().rec(calleeT);
      if (cr.kind === "closure") {
        paramTypes = cr.params.clone();
        retType = cr.returns;
      } else if (cr.kind === "function") {
        paramTypes = cr.params.clone();
        retType = cr.returns;
      } else if (cr.kind === "dyn") {
        const iface = this.typing().rec(cr.of);
        if (iface.methods.length === 1) {
          paramTypes = iface.methods[0]!.params.clone();
          retType = iface.methods[0]!.returns;
        }
      }

      let cArgs: string[] = [`${fnTmp}._env`];
      if (e.args.length < paramTypes.length) {
        throw this.unsupported("omitted default arguments", eSpan);
      }

      for (let i: usize = 0; i < e.args.length; i++) {
        const argExpr: Ref<Expr> = e.args[i]!;
        const av = this.emitExpr(argExpr);
        const at = this.exprType(argExpr);
        const expected = i < paramTypes.length ? paramTypes[i]! : at;
        cArgs.push(
          this.coerce(av, at, expected, sp(argExpr.start, argExpr.end)),
        );
      }

      const callExpr = `${fnTmp}.fn(${cArgs.join(", ")})`;
      const retC = this.cType(retType, eSpan);
      if (retC === "void") {
        this.push(`${callExpr};`);
        return "";
      }
      const tmp = this.freshTemp();
      this.push(`${retC} ${tmp} = ${callExpr};`);
      return this.coerce(tmp, retType, resT, eSpan);
    }

    throw this.unsupported("this call form", eSpan);
  }

  // Handles built-in methods on string, Array, and Math. Returns undefined if not a built-in.
  /** @throws {CompileError} */
  private tryEmitBuiltinMethod(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): string | undefined {
    const eSpan = sp(e.start, e.end);
    const m = callee.name;
    const resT = this.exprType(e);

    // Math.*
    if (callee.object.kind === "ident" && callee.object.name === "Math") {
      if (m === "abs" && e.args.length === 1) {
        const av = this.emitExpr(e.args[0]!);
        const at = this.unwrapType(this.exprType(e.args[0]!));
        const uRes = this.unwrapType(resT);
        const tmp = this.freshTemp();
        const cT = this.cType(resT, eSpan);
        const coerced = this.coerce(av, at, resT, eSpan);
        this.push(`${cT} ${tmp} = ${coerced};`);
        const spec = intSpecOf(uRes);
        if (spec !== undefined) {
          if (!spec.signed) return tmp;
          return `(${tmp} < 0 ? fsh_neg_${spec.fish}(${tmp}) : ${tmp})`;
        }
        return `(${tmp} < 0.0 ? -${tmp} : (${tmp} == 0.0 ? 0.0 : ${tmp}))`;
      }
      if ((m === "min" || m === "max") && e.args.length === 2) {
        const a = this.emitExpr(e.args[0]!);
        const b = this.emitExpr(e.args[1]!);
        const cT = this.cType(resT, eSpan);
        const ta = this.freshTemp();
        const tb = this.freshTemp();
        const ca = this.coerce(a, this.exprType(e.args[0]!), resT, eSpan);
        const cb = this.coerce(b, this.exprType(e.args[1]!), resT, eSpan);
        this.push(`${cT} ${ta} = ${ca};`);
        this.push(`${cT} ${tb} = ${cb};`);
        return m === "min"
          ? `(${ta} < ${tb} ? ${ta} : ${tb})`
          : `(${ta} > ${tb} ? ${ta} : ${tb})`;
      }
      if (m === "floor" && e.args.length === 1) {
        const av = this.emitExpr(e.args[0]!);
        return `fsh_floor((double)(${av}))`;
      }
      if (m === "ceil" && e.args.length === 1) {
        const av = this.emitExpr(e.args[0]!);
        return `fsh_ceil((double)(${av}))`;
      }
      if (m === "trunc" && e.args.length === 1) {
        const av = this.emitExpr(e.args[0]!);
        return `fsh_trunc((double)(${av}))`;
      }
      return undefined;
    }

    const objT = this.exprType(callee.object);
    const uObj = this.derefType(objT);
    const isPtr =
      callee.object.kind === "this" || this.isRefType(this.unwrapType(objT));

    // String methods.
    if (uObj === "string") {
      const sv = this.emitExpr(callee.object);
      const sExpr = isPtr ? `(*(${sv}))` : sv;
      if (m === "slice" || m === "substring") {
        const sTmp = this.freshTemp();
        this.push(`fsh_str ${sTmp} = ${sExpr};`);
        const a0 =
          e.args.length > 0 ? `(int64_t)(${this.emitExpr(e.args[0]!)})` : "0";
        const a1 =
          e.args.length > 1
            ? `(int64_t)(${this.emitExpr(e.args[1]!)})`
            : `(int64_t)${sTmp}.len`;
        const helper = m === "substring" ? "fsh_str_substring" : "fsh_str_slice";
        return `${helper}(${sTmp}, ${a0}, ${a1})`;
      }
      if (m === "charAt" && e.args.length >= 1) {
        const a0 = `(int64_t)(${this.emitExpr(e.args[0]!)})`;
        return `fsh_str_char_at(${sExpr}, ${a0})`;
      }
      if (m === "indexOf" && e.args.length >= 1) {
        const a0 = this.emitExpr(e.args[0]!);
        const resC = this.cType(resT, eSpan);
        return `((${resC})fsh_str_index_of(${sExpr}, ${a0}))`;
      }
      if (m === "includes" && e.args.length >= 1) {
        const a0 = this.emitExpr(e.args[0]!);
        return `fsh_str_includes(${sExpr}, ${a0})`;
      }
      if (m === "startsWith" && e.args.length >= 1) {
        const a0 = this.emitExpr(e.args[0]!);
        return `fsh_str_starts_with(${sExpr}, ${a0})`;
      }
      if (m === "endsWith" && e.args.length >= 1) {
        const a0 = this.emitExpr(e.args[0]!);
        return `fsh_str_ends_with(${sExpr}, ${a0})`;
      }
      if (m === "trim") return `fsh_str_trim(${sExpr})`;
      if (m === "toUpperCase") return `fsh_str_to_upper(${sExpr})`;
      if (m === "toLowerCase") return `fsh_str_to_lower(${sExpr})`;
      if (m === "repeat" && e.args.length >= 1) {
        const a0 = `(int64_t)(${this.emitExpr(e.args[0]!)})`;
        return `fsh_str_repeat(${sExpr}, ${a0})`;
      }
      if (m === "toString" || m === "clone") return sExpr;
      return undefined;
    }

    // Array methods.
    if (typeof uObj !== "string" && this.typing().rec(uObj).kind === "array") {
      const elemT = this.typing().rec(uObj as ArrayType).element;
      const arrC = this.cType(uObj, eSpan);
      let arrPtr: string;
      if (this.isPlaceExpr(callee.object)) {
        const lv = this.emitLValue(callee.object);
        arrPtr = isPtr ? lv : `(&(${lv}))`;
      } else {
        const tmp = this.freshTemp();
        const v = this.emitExpr(callee.object);
        this.push(`${arrC} ${tmp} = ${v};`);
        arrPtr = `(&${tmp})`;
      }

      if (m === "push") {
        for (let i: usize = 0; i < e.args.length; i++) {
          const arg: Ref<Expr> = e.args[i]!;
          const av = this.emitExpr(arg);
          const at = this.exprType(arg);
          const coerced = this.coerce(av, at, elemT, sp(arg.start, arg.end));
          this.push(`${arrC}_push(${arrPtr}, ${coerced});`);
        }
        const resC = this.cValueType(resT, eSpan);
        return `((${resC})(${arrPtr}->len))`;
      }

      if (m === "pop") {
        const outTmp = this.freshTemp();
        const resC = this.cValueType(resT, eSpan);
        this.push(`${resC} ${outTmp};`);
        this.push(`memset(&${outTmp}, 0, sizeof(${outTmp}));`);
        this.push(`if (${arrPtr}->len > 0) {`);
        this.indent++;
        this.push(`${arrPtr}->len--;`);
        const popped = `${arrPtr}->data[${arrPtr}->len]`;
        const coerced = this.coerce(popped, elemT, resT, eSpan);
        this.push(`${outTmp} = ${coerced};`);
        this.indent--;
        this.push("} else {");
        this.indent++;
        const nullVal = this.coerce("((uint8_t)0)", "null", resT, eSpan);
        this.push(`${outTmp} = ${nullVal};`);
        this.indent--;
        this.push("}");
        return outTmp;
      }

      if (m === "slice") {
        const a0 =
          e.args.length > 0 ? `(int64_t)(${this.emitExpr(e.args[0]!)})` : "0";
        const a1 =
          e.args.length > 1
            ? `(int64_t)(${this.emitExpr(e.args[1]!)})`
            : `(int64_t)(${arrPtr}->len)`;
        return `${arrC}_slice(${arrPtr}, ${a0}, ${a1})`;
      }

      if (m === "join") {
        const sep =
          e.args.length > 0
            ? this.emitExpr(e.args[0]!)
            : 'fsh_str_lit(",", 1)';
        const outTmp = this.freshTemp();
        const sepTmp = this.freshTemp();
        const idxTmp = this.freshTemp();
        this.push(`fsh_str ${sepTmp} = ${sep};`);
        this.push(`fsh_str ${outTmp} = fsh_str_lit("", 0);`);
        this.push(
          `for (size_t ${idxTmp} = 0; ${idxTmp} < ${arrPtr}->len; ${idxTmp}++) {`,
        );
        this.indent++;
        this.push(
          `if (${idxTmp} > 0) ${outTmp} = fsh_str_concat(${outTmp}, ${sepTmp});`,
        );
        const piece = this.toStrExpr(`${arrPtr}->data[${idxTmp}]`, elemT, eSpan);
        this.push(`${outTmp} = fsh_str_concat(${outTmp}, ${piece});`);
        this.indent--;
        this.push("}");
        return outTmp;
      }

      if (m === "map" && e.args.length >= 1) {
        const fnVal = this.emitExpr(e.args[0]!);
        const rawFnT = this.exprType(e.args[0]!);
        const fnT = this.derefType(rawFnT);
        const fnC = this.cType(fnT, eSpan);
        const fnTmp = this.freshTemp();
        const outArrT = this.unwrapType(resT) as ArrayType;
        const outArrC = this.cType(outArrT, eSpan);
        const outTmp = this.freshTemp();
        const idxTmp = this.freshTemp();
        this.push(`${fnC} ${fnTmp} = ${fnVal};`);
        this.push(`${outArrC} ${outTmp} = ${outArrC}_new(${arrPtr}->len);`);
        this.push(
          `for (size_t ${idxTmp} = 0; ${idxTmp} < ${arrPtr}->len; ${idxTmp}++) {`,
        );
        this.indent++;
        const elemVal = `${arrPtr}->data[${idxTmp}]`;
        let pCount: usize = 1;
        if (typeof fnT !== "string") {
          const fnRec = this.typing().rec(fnT);
          if (fnRec.kind === "closure") pCount = fnRec.params.length;
          else if (fnRec.kind === "function") pCount = fnRec.params.length;
        }
        const mapped =
          pCount >= 2
            ? `${fnTmp}.fn(${fnTmp}._env, ${elemVal}, ${idxTmp})`
            : `${fnTmp}.fn(${fnTmp}._env, ${elemVal})`;
        this.push(`${outArrC}_push(&${outTmp}, ${mapped});`);
        this.indent--;
        this.push("}");
        return outTmp;
      }

      if (m === "filter" && e.args.length >= 1) {
        const fnVal = this.emitExpr(e.args[0]!);
        const rawFnT = this.exprType(e.args[0]!);
        const fnT = this.derefType(rawFnT);
        const fnC = this.cType(fnT, eSpan);
        const fnTmp = this.freshTemp();
        const outTmp = this.freshTemp();
        const idxTmp = this.freshTemp();
        this.push(`${fnC} ${fnTmp} = ${fnVal};`);
        this.push(`${arrC} ${outTmp} = ${arrC}_new(0);`);
        this.push(
          `for (size_t ${idxTmp} = 0; ${idxTmp} < ${arrPtr}->len; ${idxTmp}++) {`,
        );
        this.indent++;
        const elemVal = `${arrPtr}->data[${idxTmp}]`;
        this.push(
          `if (${fnTmp}.fn(${fnTmp}._env, ${elemVal})) ${arrC}_push(&${outTmp}, ${elemVal});`,
        );
        this.indent--;
        this.push("}");
        return outTmp;
      }

      if (m === "reduce" && e.args.length >= 2) {
        const fnVal = this.emitExpr(e.args[0]!);
        const initVal = this.emitExpr(e.args[1]!);
        const rawFnT = this.exprType(e.args[0]!);
        const fnT = this.derefType(rawFnT);
        const fnC = this.cType(fnT, eSpan);
        const fnTmp = this.freshTemp();
        const accC = this.cValueType(resT, eSpan);
        const accTmp = this.freshTemp();
        const idxTmp = this.freshTemp();
        const initCoerced = this.coerce(
          initVal,
          this.exprType(e.args[1]!),
          resT,
          eSpan,
        );
        this.push(`${fnC} ${fnTmp} = ${fnVal};`);
        this.push(`${accC} ${accTmp} = ${initCoerced};`);
        this.push(
          `for (size_t ${idxTmp} = 0; ${idxTmp} < ${arrPtr}->len; ${idxTmp}++) {`,
        );
        this.indent++;
        this.push(
          `${accTmp} = ${fnTmp}.fn(${fnTmp}._env, ${accTmp}, ${arrPtr}->data[${idxTmp}]);`,
        );
        this.indent--;
        this.push("}");
        return accTmp;
      }

      if (m === "clone") {
        return `${arrC}_slice(${arrPtr}, 0, (int64_t)(${arrPtr}->len))`;
      }
    }

    // `.clone()` on Copy/struct/primitive values.
    if (m === "clone" && e.args.length === 0) {
      const v = this.emitExpr(callee.object);
      return isPtr ? `(*(${v}))` : v;
    }

    return undefined;
  }

  /** @throws {CompileError} */
  private emitNew(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "new" }>>,
  ): string {
    const eSpan = sp(e.start, e.end);
    const ctorId = this.currentHir.callOf(e.id);
    if (ctorId === undefined) {
      throw this.unsupported(
        "'new' expression without a class constructor",
        eSpan,
      );
    }
    if (
      bodyOf(this.checked.tables.arenas, this.inst(ctorId!)).self === undefined
    ) {
      throw this.unsupported("non-class constructor in 'new'", eSpan);
    }
    const clsType = bodyOf(
      this.checked.tables.arenas,
      this.inst(ctorId!),
    ).self!.type;
    const clsC = this.cType(clsType, eSpan);
    const tmp = this.freshTemp();
    this.push(`${clsC} ${tmp};`);
    this.push(`memset(&${tmp}, 0, sizeof(${tmp}));`);

    const ctorHir = lowerInstance(this.checked.tables.arenas, ctorId!);
    let paramTypes: Type[] = [];
    const pCount = bodyOf(
      this.checked.tables.arenas,
      this.inst(ctorId!),
    ).params.length;
    for (let i: usize = 0; i < pCount; i++) {
      const p = bodyOf(
        this.checked.tables.arenas,
        this.inst(ctorId!),
      ).params[i]!.clone();
      if (p.pattern.kind === "ident" && p.pattern.name === "this") continue;
      const pLocal = ctorHir.localOf(p.pattern.id) ?? ctorHir.localOf(p.id);
      if (pLocal !== undefined) {
        paramTypes.push(this.checked.tables.arenas.localOf(pLocal!)!.type);
      } else {
        paramTypes.push(ctorHir.typeOf(p.pattern.id) ?? "i64");
      }
    }

    let cArgs: string[] = [`&${tmp}`];
    if (e.args !== undefined) {
      for (let i: usize = 0; i < e.args!.length; i++) {
        const argExpr: Ref<Expr> = e.args![i]!;
        const av = this.emitExpr(argExpr);
        const at = this.exprType(argExpr);
        const expected = i < paramTypes.length ? paramTypes[i]! : at;
        cArgs.push(
          this.coerce(av, at, expected, sp(argExpr.start, argExpr.end)),
        );
      }
    }
    const fn = this.fnName(ctorId!);
    this.push(`${fn}(${cArgs.join(", ")});`);
    return tmp;
  }

  /** @throws {CompileError} */
  private emitNonNull(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "nonNull" }>>,
  ): string {
    const eSpan = sp(e.start, e.end);
    const val = this.emitExpr(e.expr);
    const rawFromT = this.exprType(e.expr);
    const isPtr = this.isRefType(this.unwrapType(rawFromT));
    const fromT = this.derefType(rawFromT);
    const toT = this.exprType(e);
    if (typeof fromT !== "string" && this.typing().rec(fromT).kind === "union") {
      const uFrom = fromT as UnionType;
      const nullIdx = this.unionMemberIndex(uFrom, "null");
      const targetIdx = this.unionMemberIndex(uFrom, toT);
      if (nullIdx >= 0 && targetIdx >= 0) {
        const tmp = this.freshTemp();
        const fromC = this.cType(uFrom, eSpan);
        this.push(`${fromC} ${tmp} = ${isPtr ? `(*(${val}))` : val};`);
        this.push(
          `if (${tmp}.tag == ${nullIdx}u) fsh_panic("unwrapped null value");`,
        );
        return `${tmp}.u.v${targetIdx}`;
      }
    }
    return this.coerce(isPtr ? `(*(${val}))` : val, fromT, toT, eSpan);
  }

  /** @throws {CompileError} */
  private emitUnary(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "unary" }>>,
  ): string {
    const eSpan = sp(e.start, e.end);
    if (e.op === "typeof") {
      const rawOt = this.exprType(e.operand);
      const ot = this.derefType(rawOt);
      const v = this.emitExpr(e.operand);
      if (v !== "") this.push(`(void)(${v});`);
      if (ot === "string") return 'fsh_str_lit("string", 6)';
      if (ot === "boolean") return 'fsh_str_lit("boolean", 7)';
      if (isNumeric(ot)) return 'fsh_str_lit("number", 6)';
      return 'fsh_str_lit("object", 6)';
    }
    if (e.op === "delete" || e.op === "await") {
      throw this.unsupported(`unary '${e.op}' operator`, eSpan);
    }
    if (e.op === "void") {
      const v = this.emitExpr(e.operand);
      if (v !== "") this.push(`(void)(${v});`);
      return "((uint8_t)0)";
    }
    if (e.op === "!") return `(!(${this.emitCondition(e.operand)}))`;
    const v = this.emitExpr(e.operand);
    const t = this.unwrapType(this.exprType(e));
    if (e.op === "+") return v;
    if (e.op === "-") {
      const spec = intSpecOf(t);
      if (spec !== undefined && spec.signed) {
        return `fsh_neg_${spec.fish}((${spec.cType})(${v}))`;
      }
      return `(-(${v}))`;
    }
    if (e.op === "~") {
      const spec = intSpecOf(t);
      if (spec !== undefined) {
        return `((${spec.cType})(~((${spec.uType})(${v}))))`;
      }
      return `(~(${v}))`;
    }
    throw this.unsupported(`unary '${e.op}' operator`, eSpan);
  }

  /** @throws {CompileError} */
  private emitUpdate(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "update" }>>,
  ): string {
    const eSpan = sp(e.start, e.end);
    const lval = this.emitLValue(e.operand);
    const rawT = this.exprType(e.operand);
    const t = this.unwrapType(rawT);
    const cT = this.cType(t, eSpan);
    const ptrTmp = this.freshTemp();
    const oldTmp = this.freshTemp();
    this.push(`${cT} *${ptrTmp} = &(${lval});`);
    this.push(`${cT} ${oldTmp} = *${ptrTmp};`);
    const spec = intSpecOf(t);
    let nextVal: string;
    if (spec !== undefined) {
      const fn =
        e.op === "++" ? `fsh_add_${spec.fish}` : `fsh_sub_${spec.fish}`;
      nextVal = `${fn}(${oldTmp}, (${spec.cType})1)`;
    } else {
      nextVal = e.op === "++" ? `(${oldTmp} + 1.0)` : `(${oldTmp} - 1.0)`;
    }
    this.push(`*${ptrTmp} = ${nextVal};`);
    return e.prefix ? `(*${ptrTmp})` : oldTmp;
  }

  /** @throws {CompileError} */
  private emitEquality(
    this: Mut<this>,
    op: string,
    lv: string,
    lt: Type,
    rv: string,
    rt: Type,
    at: Ref<Span>,
  ): string {
    const negate = op === "!==" || op === "!=";
    const ul = this.derefType(lt);
    const ur = this.derefType(rt);
    const lActual = this.isRefType(this.unwrapType(lt)) ? `(*(${lv}))` : lv;
    const rActual = this.isRefType(this.unwrapType(rt)) ? `(*(${rv}))` : rv;

    // Union vs null check.
    if (
      typeof ul !== "string" &&
      this.typing().rec(ul).kind === "union" &&
      ur === "null"
    ) {
      const nullIdx = this.unionMemberIndex(ul as UnionType, "null");
      if (nullIdx >= 0) {
        return negate
          ? `((${lActual}).tag != ${nullIdx}u)`
          : `((${lActual}).tag == ${nullIdx}u)`;
      }
    }
    if (
      typeof ur !== "string" &&
      this.typing().rec(ur).kind === "union" &&
      ul === "null"
    ) {
      const nullIdx = this.unionMemberIndex(ur as UnionType, "null");
      if (nullIdx >= 0) {
        return negate
          ? `((${rActual}).tag != ${nullIdx}u)`
          : `((${rActual}).tag == ${nullIdx}u)`;
      }
    }

    // String equality.
    if (ul === "string" && ur === "string") {
      return negate
        ? `(!fsh_str_eq(${lActual}, ${rActual}))`
        : `fsh_str_eq(${lActual}, ${rActual})`;
    }

    // Primitive / numeric / boolean / null equality.
    if (
      (isNumeric(ul) && isNumeric(ur)) ||
      (ul === "boolean" && ur === "boolean") ||
      (ul === "null" && ur === "null")
    ) {
      const cOp = negate ? "!=" : "==";
      if (isNumeric(ul) && isNumeric(ur) && ul !== ur) {
        if (isFloat(ul) || isFloat(ur)) {
          return `(((double)(${lActual})) ${cOp} ((double)(${rActual})))`;
        }
        const sl = intSpecOf(ul);
        const sr = intSpecOf(ur);
        if (sl !== undefined && sr !== undefined && sl.signed !== sr.signed) {
          const cmp = sl.signed
            ? `fsh_cmp_i64_u64((int64_t)(${lActual}), (uint64_t)(${rActual}))`
            : `fsh_cmp_i64_u64((int64_t)(${rActual}), (uint64_t)(${lActual}))`;
          return `(${cmp} ${cOp} 0)`;
        }
      }
      return `((${lActual}) ${cOp} (${rActual}))`;
    }

    // Union vs non-union member equality.
    if (typeof ul !== "string" && this.typing().rec(ul).kind === "union") {
      const idx = this.unionMemberIndex(ul as UnionType, rt);
      if (idx >= 0) {
        const memberT = this.typing().rec(ul as UnionType).members[idx as usize]!;
        const tmp = this.freshTemp();
        const ulC = this.cType(ul, at);
        this.push(`${ulC} ${tmp} = ${lActual};`);
        const innerEq = this.emitEquality(
          "===",
          `${tmp}.u.v${idx}`,
          memberT,
          rActual,
          rt,
          at,
        );
        const whole = `(${tmp}.tag == ${idx}u && ${innerEq})`;
        return negate ? `(!(${whole}))` : whole;
      }
    }

    throw this.unsupported(`equality '${op}' between these types`, at);
  }

  /** @throws {CompileError} */
  private emitBinary(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "binary" }>>,
  ): string {
    const eSpan = sp(e.start, e.end);
    const op = e.op;
    const resT = this.unwrapType(this.exprType(e));

    // Short-circuit `&&` and `||`.
    if (op === "&&" || op === "||") {
      const resC = this.cValueType(resT, eSpan);
      const outTmp = this.freshTemp();
      const lv = this.emitExpr(e.left);
      const lt = this.exprType(e.left);
      const ul = this.derefType(lt);
      const lc = this.coerce(lv, lt, resT, eSpan);
      this.push(`${resC} ${outTmp} = ${lc};`);
      const cond =
        ul === "boolean"
          ? outTmp
          : ul === "string"
            ? `((${outTmp}).len != 0)`
            : isNumeric(ul)
              ? `((${outTmp}) != 0)`
              : `((bool)(${outTmp}))`;
      this.push(op === "&&" ? `if (${cond}) {` : `if (!(${cond})) {`);
      this.indent++;
      const rv = this.emitExpr(e.right);
      const rt = this.exprType(e.right);
      const rc = this.coerce(rv, rt, resT, eSpan);
      this.push(`${outTmp} = ${rc};`);
      this.indent--;
      this.push("}");
      return outTmp;
    }

    // Nullish coalescing `??`.
    if (op === "??") {
      const lv = this.emitExpr(e.left);
      const rawLt = this.exprType(e.left);
      const isLeftPtr = this.isRefType(this.unwrapType(rawLt));
      const lt = this.derefType(rawLt);
      const resC = this.cValueType(resT, eSpan);
      const outTmp = this.freshTemp();
      if (typeof lt !== "string" && this.typing().rec(lt).kind === "union") {
        const uLeft = lt as UnionType;
        const nullIdx = this.unionMemberIndex(uLeft, "null");
        const srcTmp = this.freshTemp();
        const uLeftC = this.cType(uLeft, eSpan);
        this.push(`${uLeftC} ${srcTmp} = ${isLeftPtr ? `(*(${lv}))` : lv};`);
        this.push(`${resC} ${outTmp};`);
        this.push(`memset(&${outTmp}, 0, sizeof(${outTmp}));`);
        const members = this.typing().rec(uLeft).members.clone();
        this.push(`switch (${srcTmp}.tag) {`);
        this.indent++;
        if (nullIdx >= 0) {
          this.push(`case ${nullIdx}u: {`);
          this.indent++;
          const rv = this.emitExpr(e.right);
          const rc = this.coerce(rv, this.exprType(e.right), resT, eSpan);
          this.push(`${outTmp} = ${rc};`);
          this.push("break;");
          this.indent--;
          this.push("}");
        }
        for (let i: usize = 0; i < members.length; i++) {
          if ((i as i64) === nullIdx) continue;
          this.push(`case ${i}u: {`);
          this.indent++;
          const mc = this.coerce(
            `${srcTmp}.u.v${i}`,
            members[i]!,
            resT,
            eSpan,
          );
          this.push(`${outTmp} = ${mc};`);
          this.push("break;");
          this.indent--;
          this.push("}");
        }
        this.push('default: fsh_panic("invalid union tag");');
        this.indent--;
        this.push("}");
        return outTmp;
      }
      return this.coerce(isLeftPtr ? `(*(${lv}))` : lv, lt, resT, eSpan);
    }

    const lv = this.emitExpr(e.left);
    const rv = this.emitExpr(e.right);
    const lt = this.exprType(e.left);
    const rt = this.exprType(e.right);
    const ul = this.derefType(lt);
    const ur = this.derefType(rt);

    // Equality.
    if (op === "===" || op === "!==" || op === "==" || op === "!=") {
      return this.emitEquality(op, lv, lt, rv, rt, eSpan);
    }

    // String concatenation.
    if (op === "+" && (resT === "string" || ul === "string" || ur === "string")) {
      const ls = this.toStrExpr(lv, lt, sp(e.left.start, e.left.end));
      const rs = this.toStrExpr(rv, rt, sp(e.right.start, e.right.end));
      return `fsh_str_concat(${ls}, ${rs})`;
    }

    // String ordering.
    if (
      (op === "<" || op === "<=" || op === ">" || op === ">=") &&
      ul === "string" &&
      ur === "string"
    ) {
      return `(fsh_str_cmp(${lv}, ${rv}) ${op} 0)`;
    }

    // Numeric ordering.
    if (op === "<" || op === "<=" || op === ">" || op === ">=") {
      if (isFloat(ul) || isFloat(ur)) {
        return `(((double)(${lv})) ${op} ((double)(${rv})))`;
      }
      const sl = intSpecOf(ul);
      const sr = intSpecOf(ur);
      if (sl !== undefined && sr !== undefined && sl.signed !== sr.signed) {
        if (sl.signed) {
          return `(fsh_cmp_i64_u64((int64_t)(${lv}), (uint64_t)(${rv})) ${op} 0)`;
        }
        const flipped =
          op === "<"
            ? ">"
            : op === "<="
              ? ">="
              : op === ">"
                ? "<"
                : "<=";
        return `(fsh_cmp_i64_u64((int64_t)(${rv}), (uint64_t)(${lv})) ${flipped} 0)`;
      }
      return `((${lv}) ${op} (${rv}))`;
    }

    // Sized integer arithmetic, bitwise, and shifts (UB-free helpers).
    const spec = intSpecOf(resT);
    if (spec !== undefined) {
      const a = `((${spec.cType})(${lv}))`;
      const b = `((${spec.cType})(${rv}))`;
      if (op === "+") return `fsh_add_${spec.fish}(${a}, ${b})`;
      if (op === "-") return `fsh_sub_${spec.fish}(${a}, ${b})`;
      if (op === "*") return `fsh_mul_${spec.fish}(${a}, ${b})`;
      if (op === "/") return `fsh_div_${spec.fish}(${a}, ${b})`;
      if (op === "%") return `fsh_mod_${spec.fish}(${a}, ${b})`;
      if (op === "<<") return `fsh_shl_${spec.fish}(${a}, ${b})`;
      if (op === ">>") return `fsh_shr_${spec.fish}(${a}, ${b})`;
      if (op === ">>>") return `fsh_ushr_${spec.fish}(${a}, ${b})`;
      if (op === "&")
        return `((${spec.cType})(((${spec.uType})${a}) & ((${spec.uType})${b})))`;
      if (op === "|")
        return `((${spec.cType})(((${spec.uType})${a}) | ((${spec.uType})${b})))`;
      if (op === "^")
        return `((${spec.cType})(((${spec.uType})${a}) ^ ((${spec.uType})${b})))`;
      if (op === "**") {
        const baseTmp = this.freshTemp();
        const expTmp = this.freshTemp();
        const accTmp = this.freshTemp();
        this.push(`${spec.cType} ${baseTmp} = ${a};`);
        this.push(`${spec.cType} ${expTmp} = ${b};`);
        this.push(`${spec.cType} ${accTmp} = 1;`);
        if (spec.signed) {
          this.push(`if (${expTmp} < 0) fsh_panic("negative integer exponent");`);
        }
        this.push(`while (${expTmp} > 0) {`);
        this.indent++;
        this.push(
          `if ((${expTmp} & 1) != 0) ${accTmp} = fsh_mul_${spec.fish}(${accTmp}, ${baseTmp});`,
        );
        this.push(`${expTmp} >>= 1;`);
        this.push(
          `if (${expTmp} > 0) ${baseTmp} = fsh_mul_${spec.fish}(${baseTmp}, ${baseTmp});`,
        );
        this.indent--;
        this.push("}");
        return accTmp;
      }
    }

    // Floating-point arithmetic.
    if (isFloat(resT)) {
      const cT = this.cType(resT, eSpan);
      const a = `((${cT})(${lv}))`;
      const b = `((${cT})(${rv}))`;
      if (op === "+" || op === "-" || op === "*" || op === "/") {
        return `(${a} ${op} ${b})`;
      }
      if (op === "%") {
        return `((${cT})fsh_fmod((double)${a}, (double)${b}))`;
      }
    }

    throw this.unsupported(`binary operator '${op}'`, eSpan);
  }

  /** @throws {CompileError} */
  private emitConditional(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "conditional" }>>,
  ): string {
    const eSpan = sp(e.start, e.end);
    const resT = this.exprType(e);
    const resC = this.cType(resT, eSpan);
    const cond = this.emitCondition(e.cond);
    if (resC === "void") {
      this.push(`if (${cond}) {`);
      this.indent++;
      const tv = this.emitExpr(e.then);
      if (tv !== "") this.push(`(void)(${tv});`);
      this.indent--;
      this.push("} else {");
      this.indent++;
      const ev = this.emitExpr(e.else);
      if (ev !== "") this.push(`(void)(${ev});`);
      this.indent--;
      this.push("}");
      return "";
    }
    const outTmp = this.freshTemp();
    this.push(`${resC} ${outTmp};`);
    this.push(`if (${cond}) {`);
    this.indent++;
    const tv = this.emitExpr(e.then);
    const tc = this.coerce(
      tv,
      this.exprType(e.then),
      resT,
      sp(e.then.start, e.then.end),
    );
    this.push(`${outTmp} = ${tc};`);
    this.indent--;
    this.push("} else {");
    this.indent++;
    const ev = this.emitExpr(e.else);
    const ec = this.coerce(
      ev,
      this.exprType(e.else),
      resT,
      sp(e.else.start, e.else.end),
    );
    this.push(`${outTmp} = ${ec};`);
    this.indent--;
    this.push("}");
    return outTmp;
  }

  /** @throws {CompileError} */
  private emitAssign(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "assign" }>>,
  ): string {
    const eSpan = sp(e.start, e.end);

    // Setter call (e.g. `obj.prop = val`).
    const setterId = this.currentHir.setterOf(e.id);
    if (setterId !== undefined && e.target.kind === "member") {
      const hasSetterSelf =
        bodyOf(this.checked.tables.arenas, this.inst(setterId!)).self !==
        undefined;
      const val = this.emitExpr(e.value);
      const fn = this.fnName(setterId!);
      if (hasSetterSelf) {
        const sType = bodyOf(
          this.checked.tables.arenas,
          this.inst(setterId!),
        ).self!.type;
        const recv = this.emitReceiverPtr(e.target.object, sType, eSpan);
        this.push(`${fn}(${recv}, ${val});`);
      } else {
        this.push(`${fn}(${val});`);
      }
      return val;
    }

    const targetT = this.exprType(e.target);
    const lval = this.emitLValue(e.target);
    const rhsVal = this.emitExpr(e.value);
    const rhsT = this.exprType(e.value);

    if (e.op === "=") {
      const coerced = this.coerce(rhsVal, rhsT, targetT, eSpan);
      this.push(`${lval} = ${coerced};`);
      return lval;
    }

    // Compound assignment: bind lvalue address into a temp pointer so side-effecting
    // target expressions (e.g. `arr[f()] += 1`) are evaluated strictly once.
    const ut = this.unwrapType(targetT);
    const targetC = this.cType(ut, eSpan);
    const ptrTmp = this.freshTemp();
    this.push(`${targetC} *${ptrTmp} = &(${lval});`);

    if (e.op === "+=" && ut === "string") {
      const rs = this.toStrExpr(rhsVal, rhsT, sp(e.value.start, e.value.end));
      this.push(`*${ptrTmp} = fsh_str_concat(*${ptrTmp}, ${rs});`);
      return `(*${ptrTmp})`;
    }

    const spec = intSpecOf(ut);
    if (spec !== undefined) {
      const b = `((${spec.cType})(${rhsVal}))`;
      let next: string;
      if (e.op === "+=") next = `fsh_add_${spec.fish}(*${ptrTmp}, ${b})`;
      else if (e.op === "-=") next = `fsh_sub_${spec.fish}(*${ptrTmp}, ${b})`;
      else if (e.op === "*=") next = `fsh_mul_${spec.fish}(*${ptrTmp}, ${b})`;
      else if (e.op === "/=") next = `fsh_div_${spec.fish}(*${ptrTmp}, ${b})`;
      else if (e.op === "%=") next = `fsh_mod_${spec.fish}(*${ptrTmp}, ${b})`;
      else if (e.op === "<<=") next = `fsh_shl_${spec.fish}(*${ptrTmp}, ${b})`;
      else if (e.op === ">>=") next = `fsh_shr_${spec.fish}(*${ptrTmp}, ${b})`;
      else if (e.op === ">>>=")
        next = `fsh_ushr_${spec.fish}(*${ptrTmp}, ${b})`;
      else if (e.op === "&=")
        next = `((${spec.cType})(((${spec.uType})(*${ptrTmp})) & ((${spec.uType})${b})))`;
      else if (e.op === "|=")
        next = `((${spec.cType})(((${spec.uType})(*${ptrTmp})) | ((${spec.uType})${b})))`;
      else if (e.op === "^=")
        next = `((${spec.cType})(((${spec.uType})(*${ptrTmp})) ^ ((${spec.uType})${b})))`;
      else throw this.unsupported(`compound assignment '${e.op}'`, eSpan);
      this.push(`*${ptrTmp} = ${next};`);
      return `(*${ptrTmp})`;
    }

    if (isFloat(ut)) {
      const b = `((${targetC})(${rhsVal}))`;
      if (e.op === "+=") this.push(`*${ptrTmp} = (*${ptrTmp} + ${b});`);
      else if (e.op === "-=") this.push(`*${ptrTmp} = (*${ptrTmp} - ${b});`);
      else if (e.op === "*=") this.push(`*${ptrTmp} = (*${ptrTmp} * ${b});`);
      else if (e.op === "/=") this.push(`*${ptrTmp} = (*${ptrTmp} / ${b});`);
      else if (e.op === "%=")
        this.push(
          `*${ptrTmp} = ((${targetC})fsh_fmod((double)(*${ptrTmp}), (double)${b}));`,
        );
      else throw this.unsupported(`float compound assignment '${e.op}'`, eSpan);
      return `(*${ptrTmp})`;
    }

    throw this.unsupported(`assignment operator '${e.op}'`, eSpan);
  }

  /** @throws {CompileError} */
  private assignPattern(
    this: Mut<this>,
    pat: Ref<Pattern>,
    srcExpr: string,
    srcType: Type,
  ): void {
    const pSpan = sp(pat.start, pat.end);
    const uSrc = this.derefType(srcType);
    if (pat.kind === "ident") {
      const localId = this.currentHir.localOf(pat.id);
      if (localId === undefined) return;
      const locType = this.checked.tables.arenas.localOf(localId!)!.type;
      const name = this.localName(localId!);
      const coerced = this.coerce(srcExpr, srcType, locType, pSpan);
      this.push(`${name} = ${coerced};`);
      return;
    }
    if (pat.kind === "expr") {
      const lv = this.emitLValue(pat.expr);
      const lt = this.exprType(pat.expr);
      const coerced = this.coerce(srcExpr, srcType, lt, pSpan);
      this.push(`${lv} = ${coerced};`);
      return;
    }
    if (pat.kind === "array") {
      if (typeof uSrc !== "string" && this.typing().rec(uSrc).kind === "object") {
        const fields = this.typing().rec(uSrc as ObjectType).fields.clone();
        for (let i: usize = 0; i < pat.elements.length; i++) {
          if (pat.elements[i] === undefined) continue;
          const el: Ref<Pattern> = pat.elements[i]!;
          const key = `${i}`;
          let fType: Type = "i64";
          for (let j: usize = 0; j < fields.length; j++) {
            if (fields[j]!.name === key) {
              fType = fields[j]!.type;
              break;
            }
          }
          this.assignPattern(el, `${srcExpr}.f_${cIdent(key)}`, fType);
        }
        return;
      }
      if (typeof uSrc !== "string" && this.typing().rec(uSrc).kind === "array") {
        const elemT = this.typing().rec(uSrc as ArrayType).element;
        const arrC = this.cType(uSrc, pSpan);
        for (let i: usize = 0; i < pat.elements.length; i++) {
          if (pat.elements[i] === undefined) continue;
          const el: Ref<Pattern> = pat.elements[i]!;
          this.assignPattern(el, `${arrC}_get(&${srcExpr}, ${i})`, elemT);
        }
        return;
      }
    }
    throw this.unsupported(
      `destructuring assignment pattern '${pat.kind}'`,
      pSpan,
    );
  }

  // Emits a `match` expression.
  /** @throws {CompileError} */
  private emitMatch(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "match" }>>,
  ): string {
    const eSpan = sp(e.start, e.end);
    const resT = this.exprType(e);
    const resC = this.cType(resT, eSpan);
    const subjVal = this.emitExpr(e.subject);
    const rawSubjT = this.exprType(e.subject);
    const subjT = this.derefType(rawSubjT);
    const subjC = this.cValueType(subjT, eSpan);
    const subjTmp = this.freshTemp();
    const endLabel = this.freshLabel("match_end");

    const coercedSubj = this.coerce(subjVal, rawSubjT, subjT, eSpan);
    this.push(`${subjC} ${subjTmp} = ${coercedSubj};`);
    let outTmp = "";
    if (resC !== "void") {
      outTmp = this.freshTemp();
      this.push(`${resC} ${outTmp};`);
      this.push(`memset(&${outTmp}, 0, sizeof(${outTmp}));`);
    }

    for (let i: usize = 0; i < e.arms.length; i++) {
      const arm: Ref<MatchArm> = e.arms[i]!;
      const nextLabel = this.freshLabel(`arm_${i}_next`);
      this.push("{");
      this.indent++;
      this.emitPatternCheck(arm.pattern, subjTmp, subjT, nextLabel);
      if (arm.guard !== undefined) {
        const g = this.emitCondition(arm.guard!);
        this.emitIfGoto(`!(${g})`, nextLabel);
      }
      if (arm.body.kind === "block") {
        this.emitStmts(arm.body.body);
      } else {
        const bv = this.emitExpr(arm.body);
        if (resC !== "void") {
          const bt = this.exprType(arm.body);
          const coerced = this.coerce(bv, bt, resT, sp(arm.start, arm.end));
          this.push(`${outTmp} = ${coerced};`);
        } else if (bv !== "") {
          this.push(`(void)(${bv});`);
        }
      }
      this.emitGoto(endLabel);
      this.indent--;
      this.push("}");
      this.emitLabel(nextLabel);
    }

    this.push('fsh_panic("non-exhaustive match");');
    this.emitLabel(endLabel);
    return outTmp;
  }

  // Emits pattern matching test & bindings; jumps to `failLabel` if the pattern does not match.
  /** @throws {CompileError} */
  private emitPatternCheck(
    this: Mut<this>,
    pat: Ref<Pattern>,
    subjExpr: string,
    subjType: Type,
    failLabel: string,
  ): void {
    const pSpan = sp(pat.start, pat.end);
    const infoOpt = this.currentHir.patternOf(pat.id);

    if (pat.kind === "wildcard") return;

    if (infoOpt !== undefined) {
      const info = infoOpt!.clone();
      this.emitPatternInfo(pat, info, subjExpr, subjType, failLabel);
      return;
    }

    if (pat.kind === "ident") {
      const localId = this.currentHir.localOf(pat.id);
      if (localId !== undefined) {
        const locType = this.checked.tables.arenas.localOf(localId!)!.type;
        const name = this.localName(localId!);
        const locC = this.cValueType(locType, pSpan);
        const coerced = this.coerce(subjExpr, subjType, locType, pSpan);
        this.push(`${locC} ${name} = ${coerced};`);
        this.push(`(void)${name};`);
      }
      return;
    }

    throw this.unsupported(`match pattern '${pat.kind}'`, pSpan);
  }

  /** @throws {CompileError} */
  private emitPatternInfo(
    this: Mut<this>,
    pat: Ref<Pattern>,
    info: Ref<PatternInfo>,
    subjExpr: string,
    subjType: Type,
    failLabel: string,
  ): void {
    const pSpan = sp(pat.start, pat.end);
    const uSubj = this.derefType(subjType);

    switch (info.kind) {
      case "any": {
        if (pat.kind === "ident") {
          const localId = this.currentHir.localOf(pat.id);
          if (localId !== undefined) {
            const locType = this.checked.tables.arenas.localOf(localId!)!.type;
            const name = this.localName(localId!);
            const locC = this.cValueType(locType, pSpan);
            const coerced = this.coerce(subjExpr, subjType, locType, pSpan);
            this.push(`${locC} ${name} = ${coerced};`);
            this.push(`(void)${name};`);
          }
        }
        return;
      }

      case "literal": {
        const litEq = this.emitLiteralMatch(info.value, subjExpr, uSubj, pSpan);
        this.emitIfGoto(`!(${litEq})`, failLabel);
        return;
      }

      case "range": {
        if (uSubj === "string") {
          this.emitIfGoto(
            `(${subjExpr}).len != 1 || (uint8_t)(${subjExpr}).data[0] < ${info.low} || (uint8_t)(${subjExpr}).data[0] > ${info.high}`,
            failLabel,
          );
        } else {
          const spec = intSpecOf(uSubj);
          if (spec !== undefined && !spec.signed) {
            this.emitIfGoto(
              `(uint64_t)(${subjExpr}) < ${info.low}ULL || (uint64_t)(${subjExpr}) > ${info.high}ULL`,
              failLabel,
            );
          } else {
            this.emitIfGoto(
              `(int64_t)(${subjExpr}) < ${info.low}LL || (int64_t)(${subjExpr}) > ${info.high}LL`,
              failLabel,
            );
          }
        }
        return;
      }

      case "none": {
        if (typeof uSubj !== "string" && this.typing().rec(uSubj).kind === "union") {
          const nullIdx = this.unionMemberIndex(uSubj as UnionType, "null");
          if (nullIdx >= 0) {
            this.emitIfGoto(`(${subjExpr}).tag != ${nullIdx}u`, failLabel);
            return;
          }
        }
        return;
      }

      case "some": {
        if (typeof uSubj !== "string" && this.typing().rec(uSubj).kind === "union") {
          const nullIdx = this.unionMemberIndex(uSubj as UnionType, "null");
          const innerIdx = this.unionMemberIndex(uSubj as UnionType, info.inner);
          if (nullIdx >= 0 && innerIdx >= 0) {
            this.emitIfGoto(`(${subjExpr}).tag == ${nullIdx}u`, failLabel);
            this.emitPatternCheck(
              info.arg,
              `(${subjExpr}).u.v${innerIdx}`,
              info.inner,
              failLabel,
            );
            return;
          }
        }
        this.emitPatternCheck(info.arg, subjExpr, info.inner, failLabel);
        return;
      }

      case "variant": {
        let payloadExpr = subjExpr;
        if (typeof uSubj !== "string" && this.typing().rec(uSubj).kind === "union") {
          const idx = this.unionMemberIndex(uSubj as UnionType, info.variant);
          if (idx < 0)
            throw this.unsupported("variant match on mismatched union", pSpan);
          this.emitIfGoto(`(${subjExpr}).tag != ${idx}u`, failLabel);
          payloadExpr = `(${subjExpr}).u.v${idx}`;
        }
        const vFields = this.typing().rec(info.variant).fields.clone();
        for (let i: usize = 0; i < info.args.length && i < vFields.length; i++) {
          const f: Ref<Field> = vFields[i]!;
          this.emitPatternCheck(
            info.args[i]!,
            `${payloadExpr}.f_${cIdent(f.name)}`,
            f.type,
            failLabel,
          );
        }
        return;
      }

      case "or": {
        const okLabel = this.freshLabel("or_ok");
        for (let i: usize = 0; i < info.alternatives.length; i++) {
          const tryNext = this.freshLabel(`or_try_${i}`);
          this.push("{");
          this.indent++;
          this.emitPatternCheck(
            info.alternatives[i]!,
            subjExpr,
            subjType,
            tryNext,
          );
          this.emitGoto(okLabel);
          this.indent--;
          this.push("}");
          this.emitLabel(tryNext);
        }
        this.emitGoto(failLabel);
        this.emitLabel(okLabel);
        return;
      }

      case "at": {
        this.emitPatternCheck(info.pattern, subjExpr, subjType, failLabel);
        this.emitPatternCheck(info.target, subjExpr, subjType, failLabel);
        return;
      }

      case "typed": {
        if (typeof uSubj !== "string" && this.typing().rec(uSubj).kind === "union") {
          const members = this.typing().rec(uSubj as UnionType).members.clone();
          let matchConds: string[] = [];
          let firstIdx: i64 = -1;
          for (let i: usize = 0; i < info.held.length; i++) {
            const idx = this.unionMemberIndex(uSubj as UnionType, info.held[i]!);
            if (idx >= 0) {
              if (firstIdx < 0) firstIdx = idx;
              matchConds.push(`(${subjExpr}).tag == ${idx}u`);
            }
          }
          if (matchConds.length === 0) {
            this.emitGoto(failLabel);
            return;
          }
          this.emitIfGoto(`!(${matchConds.join(" || ")})`, failLabel);
          if (info.held.length === 1 && firstIdx >= 0) {
            this.emitPatternCheck(
              info.arg,
              `(${subjExpr}).u.v${firstIdx}`,
              members[firstIdx as usize]!,
              failLabel,
            );
          } else {
            this.emitPatternCheck(info.arg, subjExpr, info.inner, failLabel);
          }
          return;
        }
        this.emitPatternCheck(info.arg, subjExpr, info.inner, failLabel);
        return;
      }

      case "object": {
        if (info.rest !== undefined) {
          throw this.unsupported(
            "rest properties in match object patterns",
            pSpan,
          );
        }
        if (typeof uSubj !== "string" && this.typing().rec(uSubj).kind === "union") {
          const members = this.typing().rec(uSubj as UnionType).members.clone();
          const okLabel = this.freshLabel("obj_ok");
          for (let i: usize = 0; i < info.shapes.length; i++) {
            const idx = this.unionMemberIndex(
              uSubj as UnionType,
              info.shapes[i]!,
            );
            if (idx < 0) continue;
            const nextShape = this.freshLabel(`obj_shape_${i}`);
            this.push(`if ((${subjExpr}).tag == ${idx}u) {`);
            this.indent++;
            const memberT = members[idx as usize]!;
            for (let j: usize = 0; j < info.fields.length; j++) {
              const fname = info.fields[j]![0];
              const fpat: Ref<Pattern> = info.fields[j]![1];
              const fa = this.readFieldExpr(
                `(${subjExpr}).u.v${idx}`,
                memberT,
                fname,
                false,
                pSpan,
              );
              this.emitPatternCheck(fpat, fa.expr, fa.type, nextShape);
            }
            this.emitGoto(okLabel);
            this.indent--;
            this.push("}");
            this.emitLabel(nextShape);
          }
          this.emitGoto(failLabel);
          this.emitLabel(okLabel);
          return;
        }
        for (let j: usize = 0; j < info.fields.length; j++) {
          const fname = info.fields[j]![0];
          const fpat: Ref<Pattern> = info.fields[j]![1];
          const fa = this.readFieldExpr(subjExpr, uSubj, fname, false, pSpan);
          this.emitPatternCheck(fpat, fa.expr, fa.type, failLabel);
        }
        return;
      }

      case "array": {
        if (typeof uSubj !== "string" && this.typing().rec(uSubj).kind === "array") {
          this.emitIfGoto(
            `(${subjExpr}).len != ${info.items.length}`,
            failLabel,
          );
          for (let i: usize = 0; i < info.items.length; i++) {
            this.emitPatternCheck(
              info.items[i]!,
              `(${subjExpr}).data[${i}]`,
              info.element,
              failLabel,
            );
          }
          return;
        }
        if (typeof uSubj !== "string" && this.typing().rec(uSubj).kind === "fixed") {
          const size = this.typing().rec(uSubj as FixedType).size;
          if (size !== info.items.length) {
            this.emitGoto(failLabel);
            return;
          }
          for (let i: usize = 0; i < info.items.length; i++) {
            this.emitPatternCheck(
              info.items[i]!,
              `(${subjExpr}).data[${i}]`,
              info.element,
              failLabel,
            );
          }
          return;
        }
        throw this.unsupported("array match pattern on this type", pSpan);
      }

      case "template":
        throw this.unsupported("template literal match patterns", pSpan);
      case "regex":
        throw this.unsupported("regex match patterns", pSpan);
    }
  }

  /** @throws {CompileError} */
  private emitLiteralMatch(
    this: Mut<this>,
    val: LiteralValue,
    subjExpr: string,
    subjType: Type,
    at: Ref<Span>,
  ): string {
    if (val === null) {
      if (
        typeof subjType !== "string" &&
        this.typing().rec(subjType).kind === "union"
      ) {
        const nullIdx = this.unionMemberIndex(subjType as UnionType, "null");
        if (nullIdx >= 0) return `((${subjExpr}).tag == ${nullIdx}u)`;
      }
      return "true";
    }
    if (typeof val === "string") {
      const s = cStringLit(val as string);
      const lit = `fsh_str_lit(${s.lit}, ${s.byteLen})`;
      return this.emitEquality("===", subjExpr, subjType, lit, "string", at);
    }
    if (typeof val === "boolean") {
      const lit = (val as boolean) ? "true" : "false";
      return this.emitEquality("===", subjExpr, subjType, lit, "boolean", at);
    }
    if (typeof val === "bigint") {
      const lit = `((int64_t)${val as bigint}LL)`;
      return this.emitEquality("===", subjExpr, subjType, lit, "i64", at);
    }
    const lit = formatFloatC(val as f64);
    return this.emitEquality("===", subjExpr, subjType, lit, "f64", at);
  }
}
