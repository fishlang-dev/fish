// `fishc build --pg-extension`: a PostgreSQL C extension built from a Fish file's `@pg` or
// exported functions. Generates a Fish wrapper entry, a C glue file with `PG_MODULE_MAGIC` and
// `PG_FUNCTION_INFO_V1` Version-1 calling-convention wrappers, a `<name>.control` file, and a
// `<name>--<version>.sql` installation script. Fish panics unwind through the export landing pad
// into `fishpg_panicked()`, which raises `ereport(ERROR, ...)` instead of aborting the backend.
import { CompileError } from "./diag.fsh";
import type { Ids } from "./nodes.fsh";
import {
  parse,
  type Expr,
  type Func,
  type Stmt,
  type TypeNode,
} from "./parser.fsh";

export type PgScalar =
  | "i16"
  | "i32"
  | "i64"
  | "f32"
  | "f64"
  | "boolean"
  | "string"
  | "void";

export type PgType = {
  scalar: PgScalar;
  nullable: boolean;
};

export type PgParam = {
  name: string;
  type: PgType;
};

export type PgExport = {
  name: string;
  sqlName: string;
  cSymbol: string;
  params: PgParam[];
  returns: PgType;
  strict: boolean;
  volatility: "immutable" | "stable" | "volatile";
  parallel: "safe" | "restricted" | "unsafe" | undefined;
  throws: boolean;
};

export type PgExtension = {
  fish: string;
  glue: string;
  sql: string;
  control: string;
  exports: PgExport[];
};

export const PG_PANIC_HOOK = "fishpg_panicked";

function parseScalar(name: string): PgScalar | undefined {
  if (name === "i16") return "i16";
  if (name === "i32") return "i32";
  if (name === "i64") return "i64";
  if (name === "f32") return "f32";
  if (name === "f64") return "f64";
  if (name === "boolean") return "boolean";
  if (name === "string") return "string";
  if (name === "void") return "void";
  return undefined;
}

type NamedAliases = Map<string, TypeNode>;

function collectAliases(program: Ref<Stmt[]>): NamedAliases {
  let aliases: NamedAliases = new Map();
  for (const s of program) {
    const d: Ref<Stmt> = s.kind === "export" ? s.body : s;
    if (d.kind === "typeAlias" && d.typeParams.length === 0) {
      aliases.set(d.name, d.type.clone());
    }
  }
  return aliases;
}

function refuse(message: string, start: usize, end: usize): CompileError {
  return new CompileError("E1003", message, start, end);
}

/** @throws {CompileError} */
function resolvePgType(
  t: Ref<TypeNode>,
  aliases: Ref<NamedAliases>,
  within: Ref<string[]>,
  allowVoid: boolean,
): PgType {
  if (t.kind === "ref" && t.args.length === 0) {
    const scalar = parseScalar(t.name);
    if (scalar !== undefined) {
      if (scalar! === "void" && !allowVoid) {
        throw refuse(
          "a Postgres extension parameter cannot have type 'void'",
          t.start,
          t.end,
        );
      }
      return { scalar: scalar!, nullable: false };
    }
    const alias = aliases.get(t.name);
    if (alias === undefined) {
      throw refuse(
        `a Postgres extension cannot map type '${t.name}'; supported types are i16, i32, i64, f32, f64, boolean, string, and T | null`,
        t.start,
        t.end,
      );
    }
    if (within.includes(t.name)) {
      throw refuse(
        `a Postgres extension cannot map recursive type alias '${t.name}'`,
        t.start,
        t.end,
      );
    }
    return resolvePgType(alias, aliases, [...within, t.name], allowVoid);
  }
  if (t.kind === "ref" && t.name === "Option" && t.args.length === 1) {
    const inner = resolvePgType(t.args[0]!, aliases, within, false);
    if (inner.nullable) {
      throw refuse(
        "a Postgres extension cannot nest nullable types",
        t.start,
        t.end,
      );
    }
    return { scalar: inner.scalar, nullable: true };
  }
  if (t.kind === "union") {
    let rest: TypeNode[] = [];
    let hasNull = false;
    for (const m of t.types) {
      if (m.kind === "ref" && m.name === "null" && m.args.length === 0) {
        hasNull = true;
      } else if (m.kind === "literal" && m.value.kind === "null") {
        hasNull = true;
      } else {
        rest.push(m.clone());
      }
    }
    if (hasNull && rest.length === 1) {
      const inner = resolvePgType(rest[0]!, aliases, within, false);
      if (inner.nullable) {
        throw refuse(
          "a Postgres extension cannot nest nullable types",
          t.start,
          t.end,
        );
      }
      return { scalar: inner.scalar, nullable: true };
    }
    throw refuse(
      "a Postgres extension only supports 'T | null' unions",
      t.start,
      t.end,
    );
  }
  throw refuse(
    "a Postgres extension only supports scalar types (i16, i32, i64, f32, f64, boolean, string) and T | null",
    t.start,
    t.end,
  );
}

type PgDecoratorOpts = {
  found: boolean;
  name: string | undefined;
  strict: boolean | undefined;
  volatility: "immutable" | "stable" | "volatile" | undefined;
  parallel: "safe" | "restricted" | "unsafe" | undefined;
};

/** @throws {CompileError} */
function readPgDecorator(f: Ref<Func>): PgDecoratorOpts {
  let out: PgDecoratorOpts = {
    found: false,
    name: undefined,
    strict: undefined,
    volatility: undefined,
    parallel: undefined,
  };
  if (f.decorators === undefined) return out;
  for (const dec of f.decorators!) {
    if (dec.kind === "ident" && dec.name === "pg") {
      out.found = true;
      continue;
    }
    if (
      dec.kind === "call" &&
      dec.callee.kind === "ident" &&
      dec.callee.name === "pg"
    ) {
      out.found = true;
      if (dec.args.length === 0) continue;
      if (dec.args.length > 1) {
        throw refuse(
          "'@pg' takes at most one argument: a SQL name string or an options object",
          dec.start,
          dec.end,
        );
      }
      const arg: Ref<Expr> = dec.args[0]!;
      if (arg.kind === "string") {
        out.name = arg.value;
        continue;
      }
      if (arg.kind === "object") {
        for (const prop of arg.props) {
          if (prop.kind !== "property" || typeof prop.key !== "string") {
            throw refuse(
              "'@pg' options must be plain key: value properties",
              prop.start,
              prop.end,
            );
          }
          const key: string = prop.key;
          if (key === "name") {
            if (prop.value.kind !== "string") {
              throw refuse(
                "'@pg' option 'name' must be a string literal",
                prop.value.start,
                prop.value.end,
              );
            }
            out.name = prop.value.value;
          } else if (key === "strict") {
            if (prop.value.kind !== "bool") {
              throw refuse(
                "'@pg' option 'strict' must be a boolean literal",
                prop.value.start,
                prop.value.end,
              );
            }
            out.strict = prop.value.value;
          } else if (key === "volatility") {
            if (prop.value.kind !== "string") {
              throw refuse(
                "'@pg' option 'volatility' must be 'immutable', 'stable', or 'volatile'",
                prop.value.start,
                prop.value.end,
              );
            }
            if (prop.value.value === "immutable") out.volatility = "immutable";
            else if (prop.value.value === "stable") out.volatility = "stable";
            else if (prop.value.value === "volatile")
              out.volatility = "volatile";
            else
              throw refuse(
                "'@pg' option 'volatility' must be 'immutable', 'stable', or 'volatile'",
                prop.value.start,
                prop.value.end,
              );
          } else if (key === "parallel") {
            if (prop.value.kind !== "string") {
              throw refuse(
                "'@pg' option 'parallel' must be 'safe', 'restricted', or 'unsafe'",
                prop.value.start,
                prop.value.end,
              );
            }
            if (prop.value.value === "safe") out.parallel = "safe";
            else if (prop.value.value === "restricted")
              out.parallel = "restricted";
            else if (prop.value.value === "unsafe") out.parallel = "unsafe";
            else
              throw refuse(
                "'@pg' option 'parallel' must be 'safe', 'restricted', or 'unsafe'",
                prop.value.start,
                prop.value.end,
              );
          } else {
            throw refuse(
              `unknown '@pg' option '${key}'; supported options are name, strict, volatility, and parallel`,
              prop.start,
              prop.end,
            );
          }
        }
        continue;
      }
      throw refuse(
        "'@pg' argument must be a SQL name string or an options object",
        arg.start,
        arg.end,
      );
    }
  }
  return out;
}

/** @throws {CompileError} */
function collectPgExports(program: Ref<Stmt[]>): PgExport[] {
  const aliases = collectAliases(program);

  // If any function carries `@pg`, export only `@pg`-decorated functions; otherwise export
  // every top-level `export function` with a body.
  let anyTagged = false;
  for (const s of program) {
    const f: Ref<Stmt> = s.kind === "export" ? s.body : s;
    if (f.kind !== "function" || f.body === undefined) continue;
    if (f.decorators === undefined) continue;
    for (const dec of f.decorators!) {
      if (
        (dec.kind === "ident" && dec.name === "pg") ||
        (dec.kind === "call" &&
          dec.callee.kind === "ident" &&
          dec.callee.name === "pg")
      ) {
        anyTagged = true;
      }
    }
  }

  let found: PgExport[] = [];
  let seenSql = new Set<string>();
  for (const s of program) {
    const isExported = s.kind === "export";
    const body: Ref<Stmt> = s.kind === "export" ? s.body : s;
    if (body.kind !== "function") continue;
    const f: Ref<Func> = body;
    if (f.body === undefined) continue;
    const opts = readPgDecorator(f);
    if (anyTagged && !opts.found) continue;
    if (!anyTagged && !isExported) continue;

    if (f.typeParams.length > 0) {
      throw refuse(
        `Postgres extension function '${f.name}' cannot be generic`,
        f.start,
        f.end,
      );
    }
    if (f.generator) {
      throw refuse(
        `Postgres extension function '${f.name}' cannot be a generator`,
        f.start,
        f.end,
      );
    }
    if (f.async) {
      throw refuse(
        `Postgres extension function '${f.name}' cannot be async; Postgres backends are single-threaded`,
        f.start,
        f.end,
      );
    }
    if (f.returnType === undefined) {
      throw refuse(
        `Postgres extension function '${f.name}' must declare an explicit return type`,
        f.start,
        f.end,
      );
    }

    if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(f.name)) {
      throw refuse(
        `invalid Postgres extension function name '${f.name}'`,
        f.start,
        f.end,
      );
    }

    let params: PgParam[] = [];
    let anyNullableParam = false;
    for (const p of f.params) {
      if (
        p.pattern.kind !== "ident" ||
        p.type === undefined ||
        p.rest ||
        p.optional ||
        p.default !== undefined
      ) {
        throw refuse(
          `Postgres extension function '${f.name}' parameters must be plain typed identifiers`,
          p.start,
          p.end,
        );
      }
      if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(p.pattern.name)) {
        throw refuse(
          `invalid Postgres SQL parameter name '${p.pattern.name}'`,
          p.start,
          p.end,
        );
      }
      const pt = resolvePgType(p.type!, aliases, [], false);
      if (pt.nullable) anyNullableParam = true;
      params.push({ name: p.pattern.name, type: pt });
    }
    const ret = resolvePgType(f.returnType!, aliases, [], true);
    const sqlName: string = opts.name !== undefined ? opts.name! : f.name;
    if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(sqlName)) {
      throw refuse(
        `invalid Postgres SQL function name '${sqlName}'`,
        f.start,
        f.end,
      );
    }
    const lowerSql = sqlName.toLowerCase();
    if (seenSql.has(lowerSql)) {
      throw refuse(
        `duplicate Postgres SQL function name '${sqlName}'`,
        f.start,
        f.end,
      );
    }
    seenSql.add(lowerSql);

    const strict = opts.strict !== undefined ? opts.strict! : !anyNullableParam;
    found.push({
      name: f.name,
      sqlName,
      cSymbol: `fishpg_${f.name}`,
      params,
      returns: ret,
      strict,
      volatility: opts.volatility ?? "volatile",
      parallel: opts.parallel,
      throws: f.throws !== undefined,
    });
  }

  if (found.length === 0) {
    throw refuse(
      "a Postgres extension must export at least one function (with `export function` or `@pg`)",
      0,
      0,
    );
  }
  return found;
}

function pgSqlType(scalar: PgScalar): string {
  switch (scalar) {
    case "i16":
      return "smallint";
    case "i32":
      return "integer";
    case "i64":
      return "bigint";
    case "f32":
      return "real";
    case "f64":
      return "double precision";
    case "boolean":
      return "boolean";
    case "string":
      return "text";
    case "void":
      return "void";
  }
}

function fishAbiType(scalar: PgScalar): string {
  switch (scalar) {
    case "i16":
      return "i16";
    case "i32":
      return "i32";
    case "i64":
      return "i64";
    case "f32":
      return "f32";
    case "f64":
      return "f64";
    case "boolean":
      return "i32";
    case "string":
      return "Ptr<u8>";
    case "void":
      return "void";
  }
}

function fishZeroExpr(scalar: PgScalar): string {
  switch (scalar) {
    case "i16":
      return "0 as i16";
    case "i32":
      return "0 as i32";
    case "i64":
      return "0 as i64";
    case "f32":
      return "0.0 as f32";
    case "f64":
      return "0.0";
    case "boolean":
      return "0 as i32";
    case "string":
      return "unsafe { nullPtr<u8>() as Ptr<u8> }";
    case "void":
      return "";
  }
}

function cAbiType(scalar: PgScalar): string {
  switch (scalar) {
    case "i16":
      return "int16_t";
    case "i32":
      return "int32_t";
    case "i64":
      return "int64_t";
    case "f32":
      return "float";
    case "f64":
      return "double";
    case "boolean":
      return "int32_t";
    case "string":
      return "void *";
    case "void":
      return "void";
  }
}

function generateFishEntry(
  exports: Ref<PgExport[]>,
  specifier: string,
): string {
  const names = exports.map((e) => e.name).join(", ");
  let lines: string[] = [
    `import { ${names} } from ${JSON.stringify(specifier)};`,
    "",
    "declare function fishpg_make_text(data: Ptr<u8>, len: i64): Ptr<u8>;",
    "declare function fishpg_set_error(data: Ptr<u8>, len: i64): void;",
    "",
    "function _fishpg_read_text(ptr: Ptr<u8>, len: i64): string {",
    '  if (len <= 0) return "";',
    "  let bytes: u8[] = new Array(len as usize).fill(0 as u8);",
    "  for (let i: i64 = 0; i < len; i++) {",
    "    bytes[i as usize] = unsafe { ptr.offset(i).read() };",
    "  }",
    "  return new TextDecoder().decode(bytes);",
    "}",
    "",
    "function _fishpg_write_text(s: Ref<string>): Ptr<u8> {",
    "  const bytes = new TextEncoder().encode(s);",
    "  return unsafe {",
    "    fishpg_make_text(",
    "      bytes.length === 0 ? nullPtr<u8>() : ptrOf(bytes[0]),",
    "      bytes.length as i64,",
    "    )",
    "  };",
    "}",
    "",
    "function _fishpg_record_error(message: Ref<string>): void {",
    "  const bytes = new TextEncoder().encode(message);",
    "  unsafe {",
    "    fishpg_set_error(",
    "      bytes.length === 0 ? nullPtr<u8>() : ptrOf(bytes[0]),",
    "      bytes.length as i64,",
    "    );",
    "  }",
    "}",
    "",
  ];

  for (const e of exports) {
    let wrapParams: string[] = [];
    let bodyLines: string[] = [];
    let callArgs: string[] = [];

    for (let i: usize = 0; i < e.params.length; i++) {
      const p: Ref<PgParam> = e.params[i]!;
      const idx = `${i}`;
      if (p.type.nullable) {
        wrapParams.push(`p${idx}_null: i32`);
      }
      if (p.type.scalar === "string") {
        wrapParams.push(`p${idx}_ptr: Ptr<u8>`);
        wrapParams.push(`p${idx}_len: i64`);
        if (p.type.nullable) {
          bodyLines.push(
            `  const a${idx}: string | null = p${idx}_null !== 0 ? null : _fishpg_read_text(p${idx}_ptr, p${idx}_len);`,
          );
        } else {
          bodyLines.push(
            `  const a${idx} = _fishpg_read_text(p${idx}_ptr, p${idx}_len);`,
          );
        }
      } else if (p.type.scalar === "boolean") {
        wrapParams.push(`p${idx}: i32`);
        if (p.type.nullable) {
          bodyLines.push(
            `  const a${idx}: boolean | null = p${idx}_null !== 0 ? null : p${idx} !== 0;`,
          );
        } else {
          bodyLines.push(`  const a${idx} = p${idx} !== 0;`);
        }
      } else {
        const ty = fishAbiType(p.type.scalar);
        wrapParams.push(`p${idx}: ${ty}`);
        if (p.type.nullable) {
          bodyLines.push(
            `  const a${idx}: ${ty} | null = p${idx}_null !== 0 ? null : p${idx};`,
          );
        } else {
          bodyLines.push(`  const a${idx} = p${idx};`);
        }
      }
      callArgs.push(`a${idx}`);
    }

    if (e.returns.nullable) {
      wrapParams.push("out_null: MutPtr<i32>");
    }

    const retType = fishAbiType(e.returns.scalar);
    const callExpr = `${e.name}(${callArgs.join(", ")})`;
    if (e.returns.scalar === "void") {
      bodyLines.push(`  ${callExpr};`);
    } else if (e.returns.nullable) {
      bodyLines.push(`  const r = ${callExpr};`);
      bodyLines.push("  if (r === null) {");
      bodyLines.push("    unsafe { out_null.write(1 as i32) };");
      bodyLines.push(`    return ${fishZeroExpr(e.returns.scalar)};`);
      bodyLines.push("  }");
      bodyLines.push("  unsafe { out_null.write(0 as i32) };");
      if (e.returns.scalar === "string") {
        bodyLines.push("  return _fishpg_write_text(r!);");
      } else if (e.returns.scalar === "boolean") {
        bodyLines.push("  return r! ? (1 as i32) : (0 as i32);");
      } else {
        bodyLines.push("  return r!;");
      }
    } else if (e.returns.scalar === "string") {
      bodyLines.push(`  const r = ${callExpr};`);
      bodyLines.push("  return _fishpg_write_text(r);");
    } else if (e.returns.scalar === "boolean") {
      bodyLines.push(`  return ${callExpr} ? (1 as i32) : (0 as i32);`);
    } else {
      bodyLines.push(`  return ${callExpr};`);
    }

    lines.push(
      `export function fishpg_wrap_${e.name}(${wrapParams.join(", ")}): ${retType} {`,
    );
    if (e.throws) {
      lines.push("  try {");
      for (const b of bodyLines) lines.push(`  ${b}`);
      lines.push("  } catch (err) {");
      lines.push("    _fishpg_record_error(err.message);");
      if (e.returns.nullable) {
        lines.push("    unsafe { out_null.write(1 as i32) };");
      }
      if (e.returns.scalar === "void") {
        lines.push("    return;");
      } else {
        lines.push(`    return ${fishZeroExpr(e.returns.scalar)};`);
      }
      lines.push("  }");
    } else {
      for (const b of bodyLines) lines.push(b);
    }
    lines.push("}");
    lines.push("");
  }

  return lines.join("\n");
}

function generateCGlue(exports: Ref<PgExport[]>): string {
  let lines: string[] = [
    '#include "postgres.h"',
    '#include "fmgr.h"',
    '#include "utils/builtins.h"',
    "#if defined(PG_VERSION_NUM) && PG_VERSION_NUM >= 160000",
    '#include "varatt.h"',
    "#endif",
    "#include <stdint.h>",
    "#include <string.h>",
    "",
    "PG_MODULE_MAGIC;",
    "",
    "extern const char *fsh_rt_unwinding(void);",
    "extern void fsh_rt_unwind_clear(void);",
    "",
    "static _Thread_local char fishpg_errbuf[1024];",
    "static _Thread_local int32_t fishpg_errset = 0;",
    "",
    "void fishpg_set_error(const uint8_t *data, int64_t len) {",
    "  if (len < 0) len = 0;",
    "  size_t n = (size_t)len;",
    "  if (n >= sizeof(fishpg_errbuf)) n = sizeof(fishpg_errbuf) - 1;",
    "  if (n > 0 && data != NULL) memcpy(fishpg_errbuf, data, n);",
    "  fishpg_errbuf[n] = '\\0';",
    "  fishpg_errset = 1;",
    "}",
    "",
    "void fishpg_panicked(void) {",
    "  const char *reason = fsh_rt_unwinding();",
    "  char msg[1024];",
    "  if (reason != NULL && reason[0] != '\\0') {",
    "    size_t n = strlen(reason);",
    "    if (n >= sizeof(msg)) n = sizeof(msg) - 1;",
    "    memcpy(msg, reason, n);",
    "    msg[n] = '\\0';",
    "  } else {",
    '    memcpy(msg, "fish panicked", 14);',
    "  }",
    "  fsh_rt_unwind_clear();",
    "  ereport(ERROR,",
    "          (errcode(ERRCODE_INTERNAL_ERROR),",
    '           errmsg("%s", msg)));',
    "}",
    "",
    "void *fishpg_make_text(const uint8_t *data, int64_t len) {",
    "  if (len < 0 || len > 2147483643) return NULL;",
    "  MemoryContext oldcontext = CurrentMemoryContext;",
    "  text *volatile res = NULL;",
    "  PG_TRY();",
    "  {",
    '    res = cstring_to_text_with_len(data != NULL ? (const char *)data : "", (int)len);',
    "  }",
    "  PG_CATCH();",
    "  {",
    "    MemoryContextSwitchTo(oldcontext);",
    "    FlushErrorState();",
    "    res = NULL;",
    "  }",
    "  PG_END_TRY();",
    "  return (void *)res;",
    "}",
    "",
  ];

  for (const e of exports) {
    let externParams: string[] = [];
    for (let i: usize = 0; i < e.params.length; i++) {
      const p: Ref<PgParam> = e.params[i]!;
      if (p.type.nullable) externParams.push(`int32_t p${i}_null`);
      if (p.type.scalar === "string") {
        externParams.push(`const uint8_t *p${i}_ptr`);
        externParams.push(`int64_t p${i}_len`);
      } else {
        externParams.push(`${cAbiType(p.type.scalar)} p${i}`);
      }
    }
    if (e.returns.nullable) externParams.push("int32_t *out_null");
    const protoArgs =
      externParams.length === 0 ? "void" : externParams.join(", ");

    lines.push(
      `extern ${cAbiType(e.returns.scalar)} fishpg_wrap_${e.name}(${protoArgs});`,
    );
    lines.push(`PG_FUNCTION_INFO_V1(${e.cSymbol});`);
    lines.push(`Datum ${e.cSymbol}(PG_FUNCTION_ARGS) {`);
    lines.push("  fishpg_errset = 0;");
    lines.push("  fishpg_errbuf[0] = '\\0';");

    let callArgs: string[] = [];
    let freeTextLines: string[] = [];
    for (let i: usize = 0; i < e.params.length; i++) {
      const p: Ref<PgParam> = e.params[i]!;
      const idx = `${i}`;
      if (!e.strict && !p.type.nullable) {
        lines.push(`  if (PG_ARGISNULL(${idx})) {`);
        lines.push("    ereport(ERROR,");
        lines.push("            (errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),");
        lines.push(
          `             errmsg("argument ${i + 1} must not be null")));`,
        );
        lines.push("  }");
      }
      if (p.type.nullable) {
        lines.push(
          `  int32_t p${idx}_null = PG_ARGISNULL(${idx}) ? 1 : 0;`,
        );
        callArgs.push(`p${idx}_null`);
      }
      if (p.type.scalar === "string") {
        if (p.type.nullable) {
          lines.push(`  text *t${idx} = NULL;`);
          lines.push(`  const uint8_t *p${idx}_ptr = NULL;`);
          lines.push(`  int64_t p${idx}_len = 0;`);
          lines.push(`  if (!p${idx}_null) {`);
          lines.push(`    t${idx} = PG_GETARG_TEXT_PP(${idx});`);
          lines.push(
            `    p${idx}_ptr = (const uint8_t *)VARDATA_ANY(t${idx});`,
          );
          lines.push(
            `    p${idx}_len = (int64_t)VARSIZE_ANY_EXHDR(t${idx});`,
          );
          lines.push("  }");
          freeTextLines.push(
            `  if (t${idx} != NULL) PG_FREE_IF_COPY(t${idx}, ${idx});`,
          );
        } else {
          lines.push(`  text *t${idx} = PG_GETARG_TEXT_PP(${idx});`);
          lines.push(
            `  const uint8_t *p${idx}_ptr = (const uint8_t *)VARDATA_ANY(t${idx});`,
          );
          lines.push(
            `  int64_t p${idx}_len = (int64_t)VARSIZE_ANY_EXHDR(t${idx});`,
          );
          freeTextLines.push(`  PG_FREE_IF_COPY(t${idx}, ${idx});`);
        }
        callArgs.push(`p${idx}_ptr`);
        callArgs.push(`p${idx}_len`);
      } else {
        const getter =
          p.type.scalar === "i16"
            ? `PG_GETARG_INT16(${idx})`
            : p.type.scalar === "i32"
              ? `PG_GETARG_INT32(${idx})`
              : p.type.scalar === "i64"
                ? `PG_GETARG_INT64(${idx})`
                : p.type.scalar === "f32"
                  ? `PG_GETARG_FLOAT4(${idx})`
                  : p.type.scalar === "f64"
                    ? `PG_GETARG_FLOAT8(${idx})`
                    : `(PG_GETARG_BOOL(${idx}) ? 1 : 0)`;
        if (p.type.nullable) {
          lines.push(
            `  ${cAbiType(p.type.scalar)} p${idx} = p${idx}_null ? 0 : ${getter};`,
          );
        } else {
          lines.push(`  ${cAbiType(p.type.scalar)} p${idx} = ${getter};`);
        }
        callArgs.push(`p${idx}`);
      }
    }

    if (e.returns.nullable) {
      lines.push("  int32_t out_null = 0;");
      callArgs.push("&out_null");
    }

    const callLine = `fishpg_wrap_${e.name}(${callArgs.join(", ")})`;
    if (e.returns.scalar === "void") {
      lines.push(`  ${callLine};`);
    } else {
      lines.push(`  ${cAbiType(e.returns.scalar)} res = ${callLine};`);
    }

    for (const fl of freeTextLines) lines.push(fl);

    lines.push("  if (fishpg_errset) {");
    lines.push("    fishpg_errset = 0;");
    lines.push("    ereport(ERROR,");
    lines.push("            (errcode(ERRCODE_EXTERNAL_ROUTINE_EXCEPTION),");
    lines.push('             errmsg("%s", fishpg_errbuf)));');
    lines.push("  }");

    if (e.returns.nullable) {
      lines.push("  if (out_null != 0) PG_RETURN_NULL();");
    }

    switch (e.returns.scalar) {
      case "i16":
        lines.push("  PG_RETURN_INT16(res);");
        break;
      case "i32":
        lines.push("  PG_RETURN_INT32(res);");
        break;
      case "i64":
        lines.push("  PG_RETURN_INT64(res);");
        break;
      case "f32":
        lines.push("  PG_RETURN_FLOAT4(res);");
        break;
      case "f64":
        lines.push("  PG_RETURN_FLOAT8(res);");
        break;
      case "boolean":
        lines.push("  PG_RETURN_BOOL(res != 0);");
        break;
      case "string":
        lines.push("  if (res == NULL) {");
        lines.push("    ereport(ERROR,");
        lines.push("            (errcode(ERRCODE_OUT_OF_MEMORY),");
        lines.push('             errmsg("failed to allocate text result")));');
        lines.push("  }");
        lines.push("  PG_RETURN_TEXT_P((text *)res);");
        break;
      case "void":
        lines.push("  PG_RETURN_VOID();");
        break;
    }

    lines.push("}");
    lines.push("");
  }

  return lines.join("\n");
}

function generateSql(exports: Ref<PgExport[]>, extName: string): string {
  let lines: string[] = [
    "-- complain if script is sourced in psql, rather than via CREATE EXTENSION",
    `\\echo Use "CREATE EXTENSION ${extName}" to load this file. \\quit`,
    "",
  ];
  for (const e of exports) {
    let params: string[] = [];
    for (const p of e.params) {
      params.push(`"${p.name}" ${pgSqlType(p.type.scalar)}`);
    }
    let attrs: string[] = ["LANGUAGE C"];
    if (e.strict) attrs.push("STRICT");
    if (e.volatility === "immutable") attrs.push("IMMUTABLE");
    else if (e.volatility === "stable") attrs.push("STABLE");
    if (e.parallel !== undefined) {
      attrs.push(`PARALLEL ${e.parallel!.toUpperCase()}`);
    }
    lines.push(`CREATE FUNCTION ${e.sqlName}(${params.join(", ")})`);
    lines.push(`RETURNS ${pgSqlType(e.returns.scalar)}`);
    lines.push(`AS 'MODULE_PATHNAME', '${e.cSymbol}'`);
    lines.push(`${attrs.join(" ")};`);
    lines.push("");
  }
  return lines.join("\n");
}

function generateControl(
  extName: string,
  version: string,
  comment: string,
): string {
  const escapedComment = comment.replaceAll("'", "''");
  const escapedVersion = version.replaceAll("'", "''");
  return [
    `# ${extName} extension`,
    `comment = '${escapedComment}'`,
    `default_version = '${escapedVersion}'`,
    `module_pathname = '$libdir/${extName}'`,
    "relocatable = true",
    "",
  ].join("\n");
}

// Generates the Fish wrapper entry, C glue, SQL install script, and `.control` file for a
// PostgreSQL extension from `src`, whose generated entry imports the user file as `specifier`.
/** @throws {CompileError} */
export function pgExtensionOf(
  src: string,
  specifier: string,
  extName: string,
  version: string = "0.1.0",
  comment?: string,
): PgExtension {
  let ids: Ids = { last: 0 };
  const program = parse(src, ids);
  const exports = collectPgExports(program);
  const desc = comment ?? `${extName} PostgreSQL extension built with Fish`;
  return {
    fish: generateFishEntry(exports, specifier),
    glue: generateCGlue(exports),
    sql: generateSql(exports, extName),
    control: generateControl(extName, version, desc),
    exports,
  };
}
