import { respanExpr, type Ids } from "./nodes.fsh";
import { catalogued, CompileError } from "./diag.fsh";
import {
  parseExpression,
  type Expr,
  type TypeMember,
  type TypeNode,
} from "./parser.fsh";
import { cloneTypeNode } from "./rebuild.fsh";
import { INTEGER_LIMITS } from "./parseargs.fsh";

type Call = Extract<Expr, { kind: "call" }>;

const WHO = "'loadEnv<T>()'";

// A field's type as a variable or a CSV cell is read into it: its base type, and whether it may be
// unset. `who` names the reader in the error.
/** @throws {CompileError} */
function envKind(
  t: Ref<TypeNode>,
  optional: boolean,
  who: string = WHO,
): { base: string; optional: boolean } {
  if (t.kind === "union") {
    let rest: TypeNode[] = [];
    let empty = false;
    for (const m of t.types) {
      if (
        (m.kind === "ref" &&
          (m.name === "null" || m.name === "undefined") &&
          m.args.length === 0) ||
        (m.kind === "literal" && m.value.kind === "null")
      )
        empty = true;
      else rest.push(cloneTypeNode(m));
    }
    if (empty && rest.length === 1) return envKind(rest[0]!, true, who);
  }
  if (t.kind === "ref" && t.name === "Option" && t.args.length === 1)
    return envKind(t.args[0]!, true, who);
  if (
    t.kind === "ref" &&
    t.args.length === 0 &&
    (t.name === "boolean" ||
      t.name === "string" ||
      t.name === "f32" ||
      t.name === "f64" ||
      INTEGER_LIMITS.some((l) => l[0] === t.name))
  )
    return { base: t.name, optional };
  throw catalogued("E0504", "loadenv.fieldTypes", [who], t.start, t.end);
}

// One field of a type read by std's typed readers: its spec, the name the field is written under,
// and the read of it from the builder's `v`, which takes `at` to find it, or the field's name when
// `at` is empty. `who` names the reader.
/** @throws {CompileError} */
export function typedField(
  m: Ref<TypeMember>,
  who: string,
  at: string,
): { spec: string; key: string; value: string } {
  if (
    m.kind !== "property" ||
    typeof m.name !== "string" ||
    m.type === undefined
  )
    throw catalogued("E0504", "loadenv.fieldForm", [who], m.start, m.end);
  const kind = envKind(m.type!, m.optional, who);
  const name = JSON.stringify(m.name);
  const limits = INTEGER_LIMITS.find((l) => l[0] === kind.base);
  const read =
    limits !== undefined
      ? "integer"
      : kind.base === "f32" || kind.base === "f64"
        ? "float"
        : kind.base === "boolean"
          ? "flag"
          : "text";
  const spec =
    limits !== undefined ? "integer" : read === "float" ? "float" : kind.base;
  const wide =
    kind.base === "i64" ||
    kind.base === "f64" ||
    read === "text" ||
    read === "flag";
  const from = read === "integer" ? "i64" : "f64";
  let value = `v.${read}(${at === "" ? name : at})`;
  if (!kind.optional)
    value = wide ? `${value}!` : `(${value}! as ${kind.base})`;
  else if (!wide)
    value = `((n: ${from} | null): ${kind.base} | null => (n === null ? null : n! as ${kind.base}))(${value})`;
  return {
    spec: `{ name: ${name}, kind: "${spec}", optional: ${kind.optional}, min: ${limits !== undefined ? limits[1] : "0"} as i64, max: ${limits !== undefined ? limits[2] : "0"} as i64 }`,
    key: /^[A-Za-z_$][\w$]*$/.test(m.name) ? m.name : name,
    value,
  };
}

// `loadEnv<T>()` or `liveEnv<T>()`, as `which` says: a call of std's `__loadEnv` or `__liveEnv`
// with a spec per field of T, the variable of the field's name, and a builder reading each as T
// types it. `loadEnv` is the name std's stub goes by in the program, which names the helper too.
/** @throws {CompileError} */
export function loadEnvCall(
  ids: Mut<Ids>,
  e: Ref<Call>,
  members: Ref<TypeMember[]>,
  loadEnv: string,
  which: string,
): Expr {
  const who = `'${which}<T>()'`;
  if (e.args.length > 0)
    throw catalogued(
      "E0504",
      "loadenv.noArgs",
      [who],
      e.args[0]!.start,
      e.args[e.args.length - 1]!.end,
    );
  let specs: string[] = [];
  let reads: string[] = [];
  for (const m of members) {
    const f = typedField(m, who, "");
    specs.push(f.spec);
    reads.push(`${f.key}: ${f.value}`);
  }
  let call: Expr = respanExpr(
    parseExpression(
      `__${which}([${specs.join(", ")}], (v): Placeholder => ({ ${reads.join(", ")} }))`,
      ids,
    ),
    e,
  );
  if (call.kind === "call" && call.callee.kind === "ident") {
    call.callee.name = loadEnv.replace(which, `__${which}`);
    // The builder's type is T as written, put in place of the placeholder once parsed.
    let builder = call.args.pop()!;
    if (builder.kind === "arrow")
      builder.returnType = cloneTypeNode(e.typeArgs[0]!);
    call.args.push(builder);
  }
  return call;
}
