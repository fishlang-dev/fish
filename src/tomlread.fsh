// `parseToml<T>(text)`, std:toml's typed reader, rewritten by the fields of T. Text the program
// only has as it runs is read by std's TomlDoc, the call becoming one of std's `__parseToml` with a
// builder reading each field; text known while compiling, a string literal or std:comptime's
// readText of a file, is read now, with the parser std's runs, into a constant of T, a bad document
// or a value of the wrong type being a compile error.
import { readFileSync } from "std:fs";
import type { Declarations } from "./compilation.fsh";
import { nextId, renumberExpr, respanExpr, type Ids } from "./nodes.fsh";
import { catalogued, CompileError } from "./diag.fsh";
import {
  parseExpression,
  type Expr,
  type Stmt,
  type TypeNode,
} from "./parser.fsh";
import { cloneTypeNode } from "./rebuild.fsh";
import { INTEGER_LIMITS, writtenFields } from "./parseargs.fsh";
import { readable, type Reads } from "./reads.fsh";
import { helperCall } from "./csv.fsh";
import {
  located,
  mismatch,
  shownPath,
  tomlDocument,
  TomlDatetime,
  TomlError,
  TomlFloat,
  type Entries,
  type SpannedValue,
  type TomlStep,
  type TomlValue,
} from "./toml.fsh";

type Call = Extract<Expr, { kind: "call" }>;

const WHO = "'parseToml<T>(text)'";

// What a type reads from TOML. `type` is the type as written, any Option taken off.
export type Shape = { type: TypeNode } & (
  | { kind: "scalar"; base: string }
  | { kind: "object"; fields: Field[] }
  | { kind: "array"; element: Shape }
  | { kind: "map"; value: Shape }
);
type Field = { name: string; optional: boolean; shape: Shape };

function refused(key: string, at: Ref<TypeNode>): CompileError {
  return catalogued("E0504", key, [], at.start, at.end);
}

// What `t` reads, and whether it may be missing.
/** @throws {CompileError} */
function shapeOf(
  t: Ref<TypeNode>,
  decls: Ref<Declarations>,
  depth: usize,
): { shape: Shape; optional: boolean } {
  if (depth > 32) throw refused("tomlread.holdsItself", t);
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
    if (empty && rest.length === 1)
      return {
        shape: shapeOf(rest[0]!, decls, depth + 1).shape,
        optional: true,
      };
  }
  if (t.kind === "ref" && t.name === "Option" && t.args.length === 1)
    return {
      shape: shapeOf(t.args[0]!, decls, depth + 1).shape,
      optional: true,
    };
  const type = cloneTypeNode(t);
  if (
    t.kind === "ref" &&
    t.args.length === 0 &&
    (t.name === "boolean" ||
      t.name === "string" ||
      t.name === "f32" ||
      t.name === "f64" ||
      INTEGER_LIMITS.some((l) => l[0] === t.name))
  )
    return { shape: { type, kind: "scalar", base: t.name }, optional: false };
  if (t.kind === "array")
    return {
      shape: { type, kind: "array", element: present(t.element, decls, depth) },
      optional: false,
    };
  if (t.kind === "ref" && t.name === "Array" && t.args.length === 1)
    return {
      shape: {
        type,
        kind: "array",
        element: present(t.args[0]!, decls, depth),
      },
      optional: false,
    };
  if (t.kind === "ref" && t.name === "Map" && t.args.length === 2) {
    const key: Ref<TypeNode> = t.args[0]!;
    if (key.kind !== "ref" || key.name !== "string")
      throw refused("tomlread.mapKeys", key);
    return {
      shape: { type, kind: "map", value: present(t.args[1]!, decls, depth) },
      optional: false,
    };
  }
  if (t.kind === "ref" && t.args.length === 0) {
    const alias = decls.aliases.get(t.name);
    if (alias !== undefined && alias.type.kind !== "object")
      return shapeOf(alias.type, decls, depth + 1);
    if (alias === undefined && !decls.interfaces.has(t.name))
      throw refused("tomlread.fieldTypes", t);
  } else if (t.kind !== "object") throw refused("tomlread.fieldTypes", t);
  let fields: Field[] = [];
  for (const m of writtenFields(t, decls, WHO)) {
    if (
      m.kind !== "property" ||
      typeof m.name !== "string" ||
      m.type === undefined
    )
      throw catalogued("E0504", "parseargs.fieldForm", [WHO], m.start, m.end);
    const read = shapeOf(m.type!, decls, depth + 1);
    fields.push({
      name: m.name,
      optional: m.optional || read.optional,
      shape: read.shape,
    });
  }
  return { shape: { type, kind: "object", fields }, optional: false };
}

// An array's element or a Map's value, which TOML always has.
/** @throws {CompileError} */
function present(
  t: Ref<TypeNode>,
  decls: Ref<Declarations>,
  depth: usize,
): Shape {
  const read = shapeOf(t, decls, depth + 1);
  if (read.optional) throw refused("tomlread.neverMissing", t);
  return read.shape;
}

// What T, the type argument, reads: an object type.
/** @throws {CompileError} */
export function tomlShape(t: Ref<TypeNode>, decls: Ref<Declarations>): Shape {
  const read = shapeOf(t, decls, 0);
  if (read.shape.kind !== "object" || read.optional)
    throw catalogued("E0504", "parseargs.objectType", [WHO], t.start, t.end);
  return read.shape;
}

// The types a rewrite's closures and constants are written with, each named in its source as
// `__TomlT<n>` until it is parsed.
class Written {
  types: TypeNode[] = [];

  named(this: Mut<this>, t: Ref<TypeNode>): string {
    this.types.push(cloneTypeNode(t));
    return `__TomlT${this.types.length - 1}`;
  }
}

function propKey(name: string): string {
  return /^[A-Za-z_$][\w$]*$/.test(name) ? name : JSON.stringify(name);
}

// The path of a value below the builder's `at`.
function pathOf(prefix: Ref<string[]>): string {
  return prefix.length === 0
    ? "at"
    : `[...at, ${prefix.map((k) => JSON.stringify(k)).join(", ")}]`;
}

// A scalar read from the document `v`, converted to `base`.
function scalarRead(base: string, optional: boolean, at: string): string {
  const limits = INTEGER_LIMITS.find((l) => l[0] === base);
  const float = base === "f32" || base === "f64";
  const call =
    limits !== undefined
      ? `v.integer(${at}, ${optional}, ${limits[1]} as i64, ${limits[2]} as i64)`
      : float
        ? `v.float(${at}, ${optional})`
        : base === "boolean"
          ? `v.flag(${at}, ${optional})`
          : `v.text(${at}, ${optional})`;
  const wide =
    base === "i64" || base === "f64" || base === "string" || base === "boolean";
  if (!optional) return wide ? `${call}!` : `(${call}! as ${base})`;
  if (wide) return call;
  return `((n: ${float ? "f64" : "i64"} | null): ${base} | null => (n === null ? null : n! as ${base}))(${call})`;
}

// A value of the shape read from the document `v` at `prefix` below `at`.
function reading(
  w: Mut<Written>,
  s: Ref<Shape>,
  optional: boolean,
  prefix: Ref<string[]>,
): string {
  const at = pathOf(prefix);
  const bang = optional ? "" : "!";
  switch (s.kind) {
    case "scalar":
      return scalarRead(s.base, optional, at);
    case "object":
      return optional
        ? `v.table(${at}, true, (v, at): ${w.named(s.type)} => ${objectRead(w, s.fields, [])})`
        : objectRead(w, s.fields, prefix);
    case "array":
      return `v.each(${at}, ${optional}, (v, at): ${w.named(s.element.type)} => ${reading(w, s.element, false, [])})${bang}`;
    case "map":
      return `v.entries(${at}, ${optional}, (v, at): ${w.named(s.value.type)} => ${reading(w, s.value, false, [])})${bang}`;
  }
  return "";
}

function objectRead(
  w: Mut<Written>,
  fields: Ref<Field[]>,
  prefix: Ref<string[]>,
): string {
  let parts: string[] = [];
  for (const f of fields)
    parts.push(
      `${propKey(f.name)}: ${reading(w, f.shape, f.optional, [...prefix, f.name])}`,
    );
  return `({ ${parts.join(", ")} })`;
}

// The value at the key `name` of `table`, if it has one.
function entry(table: Ref<Entries>, name: string): SpannedValue | null {
  const e = table.get(name);
  return e === undefined ? null : e.value.clone();
}

// A value of the shape as a constant, read from `v`, the value at `at`.
/** @throws {TomlError} */
function constant(
  w: Mut<Written>,
  s: Ref<Shape>,
  v: SpannedValue | null,
  optional: boolean,
  at: Ref<TomlStep[]>,
): string {
  if (v === null && optional) return "null";
  // A table that isn't there reads as an empty one, as std's reader finds each of its keys missing.
  const none: Entries = new Map();
  if (v === null && s.kind === "object")
    return objectConstant(w, s.fields, none, at);
  if (v === null) throw new TomlError(`${shownPath(at)}: missing`, 0);
  const held: Ref<TomlValue> = v!.value;
  switch (s.kind) {
    case "scalar":
      return scalarConstant(s.base, held, at);
    case "object":
      if (!(held instanceof Map)) throw mismatch(at, "a table", held);
      return objectConstant(w, s.fields, held, at);
    case "array": {
      if (!Array.isArray(held)) throw mismatch(at, "an array", held);
      let parts: string[] = [];
      for (let i: usize = 0; i < held.length; i++)
        parts.push(
          constant(w, s.element, held[i]!.clone(), false, [...at, i as i64]),
        );
      return `((): ${w.named(s.type)} => [${parts.join(", ")}])()`;
    }
    case "map": {
      if (!(held instanceof Map)) throw mismatch(at, "a table", held);
      let parts: string[] = [];
      for (const [k, e] of held.entries())
        parts.push(
          `[${JSON.stringify(k)}, ${constant(w, s.value, e.value.clone(), false, [...at, k])}]`,
        );
      return `((): ${w.named(s.type)} => new Map(${parts.length === 0 ? "" : `[${parts.join(", ")}]`}))()`;
    }
  }
  return "";
}

/** @throws {TomlError} */
function objectConstant(
  w: Mut<Written>,
  fields: Ref<Field[]>,
  table: Ref<Entries>,
  at: Ref<TomlStep[]>,
): string {
  let parts: string[] = [];
  for (const f of fields)
    parts.push(
      `${propKey(f.name)}: ${constant(w, f.shape, entry(table, f.name), f.optional, [...at, f.name])}`,
    );
  return `({ ${parts.join(", ")} })`;
}

/** @throws {TomlError} */
function scalarConstant(
  base: string,
  held: Ref<TomlValue>,
  at: Ref<TomlStep[]>,
): string {
  const limits = INTEGER_LIMITS.find((l) => l[0] === base);
  if (limits !== undefined) {
    if (
      typeof held === "number" &&
      held >= parseInt(limits[1])! &&
      held <= parseInt(limits[2])!
    )
      return `(${held} as ${base})`;
    throw mismatch(at, `an integer from ${limits[1]} to ${limits[2]}`, held);
  }
  if (base === "f32" || base === "f64") {
    const f =
      held instanceof TomlFloat
        ? held.value
        : typeof held === "number"
          ? (held as f64)
          : undefined;
    if (f === undefined) throw mismatch(at, "a number", held);
    const n = f!;
    if (Number.isNaN(n)) return `((0.0 / 0.0) as ${base})`;
    if (n === 1.0 / 0.0 || n === -1.0 / 0.0)
      return `((${n > 0.0 ? "" : "-"}1.0 / 0.0) as ${base})`;
    const text = String(n);
    return `(${/[.eE]/.test(text) ? text : `${text}.0`} as ${base})`;
  }
  if (base === "boolean") {
    if (typeof held === "boolean") return held ? "true" : "false";
    throw mismatch(at, "true or false", held);
  }
  if (typeof held === "string") return JSON.stringify(held);
  if (held instanceof TomlDatetime) return JSON.stringify(held.text);
  throw mismatch(at, "a string", held);
}

// The rewrite's source parsed, each `__TomlT<n>` its closure's return type, given ids of its own.
/** @throws {CompileError} */
function withTypes(e: Expr, types: Ref<TypeNode[]>, ids: Mut<Ids>): Expr {
  let m = e;
  if (m.kind === "call") {
    m.callee = withTypes(m.callee, types, ids);
    let args = m.args.splice(0);
    args.reverse();
    while (args.length > 0) m.args.push(withTypes(args.pop()!, types, ids));
  } else if (m.kind === "new" && m.args !== undefined) {
    let args = m.args!.splice(0);
    args.reverse();
    let typed: Expr[] = [];
    while (args.length > 0) typed.push(withTypes(args.pop()!, types, ids));
    m.args = typed;
  } else if (m.kind === "nonNull") m.expr = withTypes(m.expr, types, ids);
  else if (m.kind === "as") m.expr = withTypes(m.expr, types, ids);
  else if (m.kind === "array") {
    let elements = m.elements.splice(0);
    elements.reverse();
    while (elements.length > 0) {
      const last = elements.pop();
      if (last === undefined) m.elements.push(undefined);
      else m.elements.push(withTypes(last!, types, ids));
    }
  } else if (m.kind === "object") {
    let props = m.props.splice(0);
    props.reverse();
    while (props.length > 0) {
      let p = props.pop()!;
      if (p.kind === "property") p.value = withTypes(p.value, types, ids);
      m.props.push(p);
    }
  } else if (m.kind === "arrow") {
    const named =
      m.returnType !== undefined ? placeholder(m.returnType!) : undefined;
    if (named !== undefined) m.returnType = fresh(types[named!]!, ids);
    m.body = bodyWithTypes(m.body, types, ids);
  }
  return m;
}

// The index `__TomlT<n>` names, when `t` is one.
function placeholder(t: Ref<TypeNode>): usize | undefined {
  if (t.kind !== "ref" || !t.name.startsWith("__TomlT")) return undefined;
  return parseInt(t.name.slice(7))! as usize;
}

/** @throws {CompileError} */
function bodyWithTypes(
  n: Expr | Stmt[],
  types: Ref<TypeNode[]>,
  ids: Mut<Ids>,
): Expr | Stmt[] {
  if (Array.isArray(n)) return n;
  return withTypes(n, types, ids) as Expr | Stmt[];
}

// A copy of `t` with ids no other node has, as one type may be written in several places.
/** @throws {CompileError} */
function fresh(t: Ref<TypeNode>, ids: Mut<Ids>): TypeNode {
  let held = parseExpression("0 as __TomlT", ids);
  if (held.kind === "as") held.type = cloneTypeNode(t);
  held = renumberExpr(held, () => nextId(ids));
  return held.kind === "as" ? held.type : cloneTypeNode(t);
}

// `parseToml<T>(text)` of text known as the program runs: std's `__parseToml` with a builder
// reading each field of T from the document. `stub` is the name std's parseToml goes by.
/** @throws {CompileError} */
export function parseTomlCall(
  ids: Mut<Ids>,
  e: Ref<Call>,
  shape: Ref<Shape>,
  stub: string,
): Expr {
  let w = new Written();
  const top = w.named(shape.type);
  const body = shape.kind === "object" ? objectRead(w, shape.fields, []) : "";
  return withTypes(
    helperCall(
      ids,
      e,
      `__parseToml(0, (v, at): ${top} => ${body})`,
      stub,
      "__parseToml",
      0,
    ),
    w.types,
    ids,
  );
}

// `parseToml<T>(text)` of text known while compiling: T as a constant, read now. `where` names the
// text in an error, which is at the call's argument.
/** @throws {CompileError} */
export function tomlConstant(
  ids: Mut<Ids>,
  e: Ref<Call>,
  shape: Ref<Shape>,
  text: string,
  where: string,
): Expr {
  const at: Ref<Expr> = e.args[0]!;
  let w = new Written();
  const top = w.named(shape.type);
  let doc: Entries = new Map();
  try {
    doc = tomlDocument(text);
  } catch (err) {
    throw new CompileError(
      "E1101",
      `${where}: ${located(text, err)}`,
      at.start,
      at.end,
    );
  }
  let body = "";
  try {
    body =
      shape.kind === "object" ? objectConstant(w, shape.fields, doc, []) : "";
  } catch (err) {
    throw new CompileError(
      "E1101",
      `${where}: ${err.message}`,
      at.start,
      at.end,
    );
  }
  return withTypes(
    respanExpr(parseExpression(`((): ${top} => ${body})()`, ids), e),
    w.types,
    ids,
  );
}

// The text of a `readText("path")` call's file, read as std:comptime's readText reads it: a file of
// the package that fish.toml lists under [comptime] reads.
/** @throws {CompileError} */
export function readTextNow(
  reads: Ref<Reads | undefined>,
  written: string,
  at: Ref<Expr>,
): string {
  if (reads === undefined)
    throw catalogued("E1101", "tomlread.noReads", [written], at.start, at.end);
  const found = readable(reads!, written);
  if ("why" in found)
    throw catalogued("E1101", found.key, found.args, at.start, at.end);
  try {
    return readFileSync(found.path, "utf8");
  } catch (_e) {
    throw catalogued("E1101", "tomlread.cantRead", [written], at.start, at.end);
  }
}
