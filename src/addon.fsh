// `fishc build --addon`: a Node and Bun addon built on N-API from a Fish file's exports. The addon
// is a shared library built from a generated entry, which imports the file's exported functions
// and wraps each in a C function N-API calls, converting every argument from its JavaScript value
// and the result back. The conversions follow the signatures as written in the file, so a type
// crossing to JavaScript is named there: a primitive, or a `type` alias or field-only interface
// the file declares.
import { catalogued, CompileError } from "./diag.fsh";
import type { Ids } from "./nodes.fsh";
import {
  parse,
  type Func,
  type Stmt,
  type TypeMember,
  type TypeNode,
} from "./parser.fsh";

// A value as it crosses to JavaScript or Python. An `option` is empty as `null` or as `undefined`, as written.
// An object type keeps the name of the alias or interface it was written as, if any.
type NumberShape = { kind: "number"; name: string };
type PlainShape = { kind: "bigint" | "boolean" | "string" | "bytes" | "void" };
type ArrayShape = { kind: "array"; of: Shape };
export type FieldShape = { name: string; optional: boolean; shape: Shape };
type ObjectShape = { kind: "object"; fields: FieldShape[]; name?: string };
type OptionShape = { kind: "option"; of: Shape; empty: "null" | "undefined" };
export type Shape =
  NumberShape | PlainShape | ArrayShape | ObjectShape | OptionShape;

export type Export = {
  name: string;
  params: { name: string; shape: Shape }[];
  returns: Shape;
  async: boolean;
  throws: boolean;
};

// What a file's exports cross into, as the suffix of its refusals' keys, and whether it awaits an
// async export.
export type Host = { key: "Js" | "Python"; async: boolean };
const JAVASCRIPT: Host = { key: "Js", async: true };

// What the build writes: the generated entry, the C glue N-API loads, and the declarations.
export type Addon = { fish: string; glue: string; dts: string };

const NUMBERS = [
  "i8",
  "i16",
  "i32",
  "i64",
  "isize",
  "u8",
  "u16",
  "u32",
  "u64",
  "usize",
  "f32",
  "f64",
];
const INTEGER_RANGES: [string, string, string][] = [
  ["i8", "-128", "127"],
  ["i16", "-32768", "32767"],
  ["i32", "-2147483648", "2147483647"],
  ["u8", "0", "255"],
  ["u16", "0", "65535"],
  ["u32", "0", "4294967295"],
  ["i64", "-9007199254740991", "9007199254740991"],
  ["isize", "-9007199254740991", "9007199254740991"],
  ["u64", "0", "9007199254740991"],
  ["usize", "0", "9007199254740991"],
];

// The declarations the file's signatures may name: its `type` aliases and interfaces.
type Named = Map<string, TypeNode | Stmt>;

function declared(program: Ref<Stmt[]>): Named {
  let named: Named = new Map();
  for (const s of program) {
    const d: Ref<Stmt> = s.kind === "export" ? s.body : s;
    if (d.kind === "typeAlias" && d.typeParams.length === 0)
      named.set(d.name, d.type.clone());
    if (d.kind === "interface" && d.typeParams.length === 0)
      named.set(d.name, d.clone());
  }
  return named;
}

// The host's own message under `addon.<name><host key>`.
function refused(
  name: string,
  args: string[],
  start: usize,
  end: usize,
  host: Ref<Host>,
): CompileError {
  return catalogued("E1003", `addon.${name}${host.key}`, args, start, end);
}

// The shape of a written type, following the file's own aliases and interfaces. `within` names
// those being followed, since a type that holds itself has no end as a value. `alias` names an
// object type written as an alias's whole type.
/** @throws {CompileError} */
function shapeOf(
  t: Ref<TypeNode>,
  named: Ref<Named>,
  within: Ref<string[]>,
  host: Ref<Host>,
  alias?: string,
): Shape {
  if (t.kind === "ref" && t.args.length === 0) {
    if (NUMBERS.includes(t.name)) return { kind: "number", name: t.name };
    if (t.name === "bigint") return { kind: "bigint" };
    if (t.name === "boolean") return { kind: "boolean" };
    if (t.name === "string") return { kind: "string" };
    if (t.name === "void") return { kind: "void" };
    if (t.name === "i128" || t.name === "u128")
      throw refused("wideInteger", [t.name], t.start, t.end, host);
    const d = named.get(t.name);
    if (d === undefined)
      throw refused("undeclared", [t.name], t.start, t.end, host);
    if (within.includes(t.name))
      throw refused("holdsItself", [t.name], t.start, t.end, host);
    const inner = [...within, t.name];
    if ("kind" in d && d.kind === "interface")
      return interfaceShape(d, named, inner, t, host);
    return shapeOf(d as TypeNode, named, inner, host, t.name);
  }
  if (t.kind === "ref" && t.name === "Option" && t.args.length === 1)
    return {
      kind: "option",
      of: shapeOf(t.args[0]!, named, within, host),
      empty: "null",
    };
  if (t.kind === "array") {
    const element: Ref<TypeNode> = t.element;
    if (
      element.kind === "ref" &&
      element.name === "u8" &&
      element.args.length === 0
    )
      return { kind: "bytes" };
    return { kind: "array", of: shapeOf(element, named, within, host) };
  }
  if (t.kind === "object")
    return membersShape(t.members, named, within, host, alias);
  if (t.kind === "union") {
    let rest: TypeNode[] = [];
    let empty: "null" | "undefined" | undefined = undefined;
    for (const m of t.types) {
      if (
        m.kind === "ref" &&
        (m.name === "null" || m.name === "undefined") &&
        m.args.length === 0
      )
        empty = m.name === "null" ? "null" : "undefined";
      else if (m.kind === "literal" && m.value.kind === "null") empty = "null";
      else rest.push(m.clone());
    }
    if (empty !== undefined && rest.length === 1)
      return {
        kind: "option",
        of: shapeOf(rest[0]!, named, within, host),
        empty: empty!,
      };
    throw refused("union", [], t.start, t.end, host);
  }
  if (t.kind === "tuple") throw refused("tuple", [], t.start, t.end, host);
  if (t.kind === "literal") throw refused("literal", [], t.start, t.end, host);
  if (t.kind === "function")
    throw refused("function", [], t.start, t.end, host);
  if (t.kind === "ref")
    throw refused("cantPass", [t.name], t.start, t.end, host);
  throw refused("cantPassType", [], t.start, t.end, host);
}

/** @throws {CompileError} */
function interfaceShape(
  d: Ref<Stmt>,
  named: Ref<Named>,
  within: Ref<string[]>,
  at: Ref<TypeNode>,
  host: Ref<Host>,
): Shape {
  if (d.kind !== "interface")
    throw refused("cantPassType", [], at.start, at.end, host);
  if (d.extends.length > 0)
    throw refused("extends", [d.name], at.start, at.end, host);
  return membersShape(d.members, named, within, host, d.name);
}

/** @throws {CompileError} */
function membersShape(
  members: Ref<TypeMember[]>,
  named: Ref<Named>,
  within: Ref<string[]>,
  host: Ref<Host>,
  name?: string,
): Shape {
  let fields: FieldShape[] = [];
  for (const m of members) {
    if (
      m.kind !== "property" ||
      m.type === undefined ||
      typeof m.name !== "string" ||
      !/^[A-Za-z_$][A-Za-z0-9_$]*$/.test(m.name)
    )
      throw refused("fieldForm", [], m.start, m.end, host);
    fields.push({
      name: m.name,
      optional: m.optional,
      shape: shapeOf(m.type!, named, within, host),
    });
  }
  fields.sort((a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0));
  const made: ObjectShape = { kind: "object", fields, name };
  return made;
}

// The Fish spelling of a shape.
export function fishType(s: Ref<Shape>): string {
  switch (s.kind) {
    case "number":
      return s.name;
    case "bytes":
      return "u8[]";
    case "array":
      return `(${fishType(s.of)})[]`;
    case "object":
      return `{ ${s.fields.map((f) => `${f.name}${f.optional ? "?" : ""}: ${fishType(f.shape)}`).join("; ")} }`;
    case "option":
      return `${fishType(s.of)} | ${s.empty}`;
    default:
      return s.kind;
  }
}

// The TypeScript spelling of a shape, for the `.d.ts`.
function tsType(s: Ref<Shape>): string {
  switch (s.kind) {
    case "number":
      return "number";
    case "bytes":
      return "Uint8Array";
    case "array":
      return `(${tsType(s.of)})[]`;
    case "object":
      return `{ ${s.fields.map((f) => `${f.name}${f.optional ? "?" : ""}: ${tsType(f.shape)}`).join("; ")} }`;
    case "option":
      return `${tsType(s.of)} | ${s.empty}`;
    default:
      return s.kind;
  }
}

// Whether a shape crosses back as JSON, as an async result does.
function jsonable(s: Ref<Shape>): boolean {
  switch (s.kind) {
    case "bigint":
    case "bytes":
      return false;
    case "array":
      return jsonable(s.of);
    case "option":
      return jsonable(s.of);
    case "object":
      return s.fields.every((f) => jsonable(f.shape));
    default:
      return true;
  }
}

// The file's exported functions as they cross.
/** @throws {CompileError} */
export function exportsOf(program: Ref<Stmt[]>, host: Ref<Host>): Export[] {
  const named = declared(program);
  let found: Export[] = [];
  for (const s of program) {
    if (s.kind !== "export" || s.body.kind !== "function") continue;
    const f: Ref<Func> = s.body;
    if (f.body === undefined) continue;
    const at = { start: f.start, end: f.end };
    if (f.typeParams.length > 0)
      throw refused("generic", [], at.start, at.end, host);
    if (f.generator) throw refused("generator", [], at.start, at.end, host);
    if (f.async && !host.async)
      throw refused("async", [], at.start, at.end, host);
    if (f.returnType === undefined)
      throw refused("returnType", [f.name], at.start, at.end, host);
    let params: { name: string; shape: Shape }[] = [];
    for (const p of f.params) {
      if (
        p.pattern.kind !== "ident" ||
        p.type === undefined ||
        p.rest ||
        p.optional ||
        p.default !== undefined
      )
        throw refused("paramForm", [], p.start, p.end, host);
      const shape = shapeOf(p.type!, named, [], host);
      if (shape.kind === "void")
        throw refused("voidParam", [], p.type!.start, p.type!.end, host);
      params.push({ name: p.pattern.name, shape });
    }
    const written: Ref<TypeNode> = f.returnType!;
    let returns: Shape = { kind: "void" };
    if (f.async) {
      if (
        written.kind !== "ref" ||
        written.name !== "Promise" ||
        written.args.length !== 1
      )
        throw catalogued(
          "E1003",
          "addon.asyncReturn",
          [f.name],
          written.start,
          written.end,
        );
      returns = shapeOf(written.args[0]!, named, [], host);
      if (!jsonable(returns))
        throw catalogued(
          "E1003",
          "addon.asyncJson",
          [],
          written.start,
          written.end,
        );
    } else returns = shapeOf(written, named, [], host);
    found.push({
      name: f.name,
      params,
      returns,
      async: f.async,
      throws: f.throws !== undefined,
    });
  }
  if (found.length === 0)
    throw catalogued("E1003", `addon.nothing${host.key}`, [], 0, 0);
  return found;
}

// The conversions, made once per type and named by their order.
export function more(lines: Mut<string[]>, added: string[]): void {
  for (const l of added) lines.push(l);
}

class Converters {
  keys: string[] = [];
  code: string[] = [];

  // The function reading a JavaScript value as `s`, throwing a TypeError naming `at` if it isn't one.
  input(this: Mut<this>, s: Ref<Shape>): string {
    const key = `in ${fishType(s)}`;
    const known = this.keys.indexOf(key);
    if (known >= 0) return `fishaddon_in${known}`;
    const name = `fishaddon_in${this.keys.length}`;
    this.keys.push(key);
    this.code.push("");
    const slot = this.code.length - 1;
    const t = fishType(s);
    let body: string[] = [];
    switch (s.kind) {
      case "number": {
        more(body, [
          `  if (unsafe { fishaddon_kind(env, v) } !== 3) throw new TypeError(\`\${at} must be a number\`);`,
          "  const n = unsafe { fishaddon_number(env, v) };",
        ]);
        const range = INTEGER_RANGES.find((r) => r[0] === s.name);
        if (range !== undefined)
          body.push(
            `  if (!(Math.floor(n) === n && n >= ${range[1]} && n <= ${range[2]})) throw new TypeError(\`\${at} must be an integer from ${range[1]} to ${range[2]}\`);`,
          );
        body.push(`  return n as ${s.name};`);
        break;
      }
      case "boolean":
        more(body, [
          `  if (unsafe { fishaddon_kind(env, v) } !== 2) throw new TypeError(\`\${at} must be a boolean\`);`,
          "  return unsafe { fishaddon_bool(env, v) } !== 0;",
        ]);
        break;
      case "string":
        more(body, [
          `  if (unsafe { fishaddon_kind(env, v) } !== 4) throw new TypeError(\`\${at} must be a string\`);`,
          "  return _fishaddon_text(env, v);",
        ]);
        break;
      case "bigint":
        more(body, [
          `  if (unsafe { fishaddon_kind(env, v) } !== 9) throw new TypeError(\`\${at} must be a bigint\`);`,
          "  return _fishaddon_bigint(_fishaddon_text(env, unsafe { fishaddon_bigint_text(env, v) }));",
        ]);
        break;
      case "bytes":
        more(body, [
          `  if (unsafe { fishaddon_kind(env, v) } !== 101) throw new TypeError(\`\${at} must be a Uint8Array\`);`,
          "  const size = unsafe { fishaddon_bytes_size(env, v) };",
          "  let out: u8[] = new Array(size).fill(0 as u8);",
          "  if (size > 0) unsafe { fishaddon_bytes_copy(env, v, mutPtrOf(out[0]), size) };",
          "  return out;",
        ]);
        break;
      case "array": {
        const of = this.input(s.of);
        more(body, [
          `  if (unsafe { fishaddon_kind(env, v) } !== 100) throw new TypeError(\`\${at} must be an array\`);`,
          `  let out: ${t} = [];`,
          "  const n = unsafe { fishaddon_length(env, v) };",
          `  for (let i: i64 = 0; i < n; i++) out.push(${of}(env, unsafe { fishaddon_element(env, v, i) }, \`\${at}[\${i}]\`));`,
          "  return out;",
        ]);
        break;
      }
      case "object": {
        body.push(
          `  if (unsafe { fishaddon_kind(env, v) } !== 6) throw new TypeError(\`\${at} must be an object\`);`,
        );
        let parts: string[] = [];
        if (s.kind === "object")
          for (const f of s.fields) {
            const read = `unsafe { fishaddon_property(env, v, cString("${f.name}")) }`;
            if (f.optional) {
              const of = this.input(f.shape);
              more(body, [
                `  const f_${f.name} = ${read};`,
                `  const k_${f.name} = unsafe { fishaddon_kind(env, f_${f.name}) };`,
              ]);
              parts.push(
                `${f.name}: k_${f.name} === 0 ? undefined : ${of}(env, f_${f.name}, \`\${at}.${f.name}\`)`,
              );
            } else
              parts.push(
                `${f.name}: ${this.input(f.shape)}(env, ${read}, \`\${at}.${f.name}\`)`,
              );
          }
        more(body, [`  return { ${parts.join(", ")} };`]);
        break;
      }
      case "option": {
        if (s.kind !== "option") break;
        const of = this.input(s.of);
        more(body, [
          "  const k = unsafe { fishaddon_kind(env, v) };",
          `  if (k === 0 || k === 1) return ${s.empty};`,
          `  return ${of}(env, v, at);`,
        ]);
        break;
      }
      case "void":
        body.push("  return;");
        break;
    }
    this.code[slot] =
      `function ${name}(env: Ptr<u8>, v: Ptr<u8>, at: string): ${t} throws TypeError {\n${body.join("\n")}\n}\n`;
    return name;
  }

  // The function making the JavaScript value for a Fish one of shape `s`.
  output(this: Mut<this>, s: Ref<Shape>): string {
    const key = `out ${fishType(s)}`;
    const known = this.keys.indexOf(key);
    if (known >= 0) return `fishaddon_out${known}`;
    const name = `fishaddon_out${this.keys.length}`;
    this.keys.push(key);
    this.code.push("");
    const slot = this.code.length - 1;
    let body: string[] = [];
    switch (s.kind) {
      case "number":
        body.push("  return unsafe { fishaddon_make_number(env, x as f64) };");
        break;
      case "boolean":
        body.push("  return unsafe { fishaddon_make_bool(env, x ? 1 : 0) };");
        break;
      case "string":
        body.push("  return _fishaddon_string(env, x);");
        break;
      case "bigint":
        more(body, [
          "  const text = new TextEncoder().encode(x.toString());",
          "  return unsafe { fishaddon_make_bigint(env, ptrOf(text[0]), text.length as i64) };",
        ]);
        break;
      case "bytes":
        body.push(
          "  return unsafe { fishaddon_make_bytes(env, x.length === 0 ? nullPtr<u8>() : ptrOf(x[0]), x.length as i64) };",
        );
        break;
      case "array": {
        const of = this.output(s.of);
        more(body, [
          "  const out = unsafe { fishaddon_make_array(env) };",
          "  let i: i64 = 0;",
          "  for (const e of x) {",
          `    unsafe { fishaddon_set_element(env, out, i, ${of}(env, e)) };`,
          "    i++;",
          "  }",
          "  return out;",
        ]);
        break;
      }
      case "object": {
        body.push("  const out = unsafe { fishaddon_make_object(env) };");
        if (s.kind === "object")
          for (const f of s.fields) {
            const set = `unsafe { fishaddon_set_property(env, out, cString("${f.name}"), ${this.output(f.shape)}(env, `;
            if (f.optional) {
              more(body, [
                `  const f_${f.name} = x.${f.name};`,
                `  if (f_${f.name} !== undefined) ${set}f_${f.name}!)) };`,
              ]);
            } else body.push(`  ${set}x.${f.name})) };`);
          }
        body.push("  return out;");
        break;
      }
      case "option": {
        if (s.kind !== "option") break;
        const of = this.output(s.of);
        more(body, [
          `  if (x === ${s.empty}) return unsafe { fishaddon_make_${s.empty}(env) };`,
          `  return ${of}(env, x!);`,
        ]);
        break;
      }
      case "void":
        body.push("  return unsafe { fishaddon_make_undefined(env) };");
        break;
    }
    const param =
      s.kind === "void"
        ? ""
        : `, x: ${s.kind === "number" || s.kind === "boolean" ? fishType(s) : `Ref<${fishType(s)}>`}`;
    this.code[slot] =
      `function ${name}(env: Ptr<u8>${param}): Ptr<u8> {\n${body.join("\n")}\n}\n`;
    return name;
  }
}

// The C functions the generated entry calls, all in the glue.
const DECLARED = `declare function fishaddon_arg(env: Ptr<u8>, info: Ptr<u8>, i: i64): Ptr<u8>;
declare function fishaddon_kind(env: Ptr<u8>, v: Ptr<u8>): i32;
declare function fishaddon_number(env: Ptr<u8>, v: Ptr<u8>): f64;
declare function fishaddon_bool(env: Ptr<u8>, v: Ptr<u8>): i32;
declare function fishaddon_string_size(env: Ptr<u8>, v: Ptr<u8>): i64;
declare function fishaddon_string_copy(env: Ptr<u8>, v: Ptr<u8>, out: MutPtr<u8>, size: i64): void;
declare function fishaddon_bigint_text(env: Ptr<u8>, v: Ptr<u8>): Ptr<u8>;
declare function fishaddon_bytes_size(env: Ptr<u8>, v: Ptr<u8>): i64;
declare function fishaddon_bytes_copy(env: Ptr<u8>, v: Ptr<u8>, out: MutPtr<u8>, size: i64): void;
declare function fishaddon_length(env: Ptr<u8>, v: Ptr<u8>): i64;
declare function fishaddon_element(env: Ptr<u8>, v: Ptr<u8>, i: i64): Ptr<u8>;
declare function fishaddon_property(env: Ptr<u8>, v: Ptr<u8>, name: Ptr<u8>): Ptr<u8>;
declare function fishaddon_make_number(env: Ptr<u8>, n: f64): Ptr<u8>;
declare function fishaddon_make_bool(env: Ptr<u8>, b: i32): Ptr<u8>;
declare function fishaddon_make_string(env: Ptr<u8>, text: Ptr<u8>, size: i64): Ptr<u8>;
declare function fishaddon_make_bigint(env: Ptr<u8>, text: Ptr<u8>, size: i64): Ptr<u8>;
declare function fishaddon_make_bytes(env: Ptr<u8>, data: Ptr<u8>, size: i64): Ptr<u8>;
declare function fishaddon_make_null(env: Ptr<u8>): Ptr<u8>;
declare function fishaddon_make_undefined(env: Ptr<u8>): Ptr<u8>;
declare function fishaddon_make_object(env: Ptr<u8>): Ptr<u8>;
declare function fishaddon_set_property(env: Ptr<u8>, o: Ptr<u8>, name: Ptr<u8>, v: Ptr<u8>): void;
declare function fishaddon_make_array(env: Ptr<u8>): Ptr<u8>;
declare function fishaddon_set_element(env: Ptr<u8>, a: Ptr<u8>, i: i64, v: Ptr<u8>): void;
declare function fishaddon_throw(env: Ptr<u8>, type: i32, text: Ptr<u8>, size: i64): Ptr<u8>;
declare function fishaddon_deferred(env: Ptr<u8>): i64;
declare function fishaddon_promise(id: i64): Ptr<u8>;
declare function fishaddon_settle(id: i64, ok: i32, text: Ptr<u8>, size: i64): void;

function _fishaddon_text(env: Ptr<u8>, v: Ptr<u8>): string {
  const size = unsafe { fishaddon_string_size(env, v) };
  let bytes: u8[] = new Array(size + 1).fill(0 as u8);
  unsafe { fishaddon_string_copy(env, v, mutPtrOf(bytes[0]), size + 1) };
  bytes.pop();
  return new TextDecoder().decode(bytes);
}

// A bigint from the decimal text JavaScript's String gives one.
function _fishaddon_bigint(text: string): bigint {
  let n: bigint = 0n;
  for (const c of text) if (c !== "-") n = n * 10n + BigInt(c.charCodeAt(0) - 48);
  return text.startsWith("-") ? -n : n;
}

function _fishaddon_string(env: Ptr<u8>, s: Ref<string>): Ptr<u8> {
  const bytes = new TextEncoder().encode(s);
  return unsafe { fishaddon_make_string(env, bytes.length === 0 ? nullPtr<u8>() : ptrOf(bytes[0]), bytes.length as i64) };
}

function _fishaddon_thrown(env: Ptr<u8>, type: i32, message: Ref<string>): Ptr<u8> {
  const bytes = new TextEncoder().encode(message);
  return unsafe { fishaddon_throw(env, type, bytes.length === 0 ? nullPtr<u8>() : ptrOf(bytes[0]), bytes.length as i64) };
}

function _fishaddon_settled(id: i64, ok: i32, text: Ref<string>): void {
  const bytes = new TextEncoder().encode(text);
  unsafe { fishaddon_settle(id, ok, bytes.length === 0 ? nullPtr<u8>() : ptrOf(bytes[0]), bytes.length as i64) };
}

function _fishaddon_settled_void(id: i64): void {
  unsafe { fishaddon_settle(id, 2, nullPtr<u8>(), 0) };
}
`;

function wrapper(e: Ref<Export>, conv: Mut<Converters>): string {
  let lines: string[] = [];
  let args: string[] = [];
  for (let i = 0; i < e.params.length; i++) {
    lines.push(
      `    const a${i} = ${conv.input(e.params[i]!.shape)}(env, unsafe { fishaddon_arg(env, info, ${i}) }, "argument ${i + 1}");`,
    );
    args.push(`a${i}`);
  }
  const call = `${e.name}(${args.join(", ")})`;
  let extra = "";
  if (e.async) {
    more(lines, [
      "    const id = unsafe { fishaddon_deferred(env) };",
      `    spawn(fishaddon_run_${e.name}(id${args.map((a) => `, ${a}`).join("")}));`,
      "    return unsafe { fishaddon_promise(id) };",
    ]);
    const params = e.params
      .map((p, i) => `, a${i}: ${fishType(p.shape)}`)
      .join("");
    const done =
      e.returns.kind === "void"
        ? [`    await ${call};`, `    _fishaddon_settled_void(id);`]
        : [
            `    const r = await ${call};`,
            "    _fishaddon_settled(id, 1, JSON.stringify(r));",
          ];
    const run = e.throws
      ? [
          "  try {",
          ...done,
          "  } catch (e) {",
          "    _fishaddon_settled(id, 0, e.message);",
          "  }",
        ]
      : done.map((l) => l.slice(2));
    extra = `\nasync function fishaddon_run_${e.name}(id: i64${params}): Promise<void> {\n${run.join("\n")}\n}\n`;
  } else if (e.returns.kind === "void") {
    more(lines, [
      `    ${call};`,
      "    return unsafe { fishaddon_make_undefined(env) };",
    ]);
  } else {
    const out = conv.output(e.returns);
    more(lines, [`    const r = ${call};`, `    return ${out}(env, r);`]);
  }
  const throwing = e.params.length > 0 || (e.throws && !e.async);
  const body = throwing
    ? [
        "  try {",
        ...lines,
        "  } catch (e) {",
        "    return _fishaddon_thrown(env, e instanceof TypeError ? 1 : 0, e.message);",
        "  }",
      ]
    : lines.map((l) => l.slice(2));
  return `export function fishaddon_${e.name}(env: Ptr<u8>, info: Ptr<u8>): Ptr<u8> {\n${body.join("\n")}\n}\n${extra}`;
}

// The Fish glue: N-API's handles as opaque pointers and the functions used, declared here, since
// an addon is built against no header and N-API's functions are found in the process that loads
// it. Exported through Fish's --lib C-ABI pipeline with no C source needed.
const GLUE = String.raw`@c
class NapiPropertyDescriptor {
  utf8name: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  name: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  method: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  getter: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  setter: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  value: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  attributes: u32 = 0;
  data: MutPtr<u8> = unsafe { nullPtr<u8>() };
}

@c
class FishAddonPending {
  deferred: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  promise: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  tsfn: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  ok: i32 = 0;
  text: MutPtr<u8> = unsafe { nullPtr<u8>() };
  size: usize = 0;
  closed: i32 = 0;
  cleanup_done: i32 = 0;
  refs: i32 = 0;
}

declare function malloc(size: usize): MutPtr<u8>;
declare function calloc(n: usize, size: usize): MutPtr<u8>;
declare function free(p: MutPtr<u8>): void;
declare function memcpy(dst: MutPtr<u8>, src: Ptr<u8>, n: usize): MutPtr<u8>;

declare function napi_get_cb_info(
  env: Ptr<u8>,
  info: Ptr<u8>,
  argc: MutPtr<usize>,
  argv: MutPtr<Ptr<u8>>,
  thisArg: MutPtr<Ptr<u8>>,
  data: MutPtr<Ptr<u8>>,
): i32;
declare function napi_typeof(env: Ptr<u8>, v: Ptr<u8>, result: MutPtr<i32>): i32;
declare function napi_is_array(env: Ptr<u8>, v: Ptr<u8>, result: MutPtr<u8>): i32;
declare function napi_is_typedarray(env: Ptr<u8>, v: Ptr<u8>, result: MutPtr<u8>): i32;
declare function napi_get_typedarray_info(
  env: Ptr<u8>,
  v: Ptr<u8>,
  kind: MutPtr<i32>,
  length: MutPtr<usize>,
  data: MutPtr<Ptr<u8>>,
  arraybuffer: MutPtr<Ptr<u8>>,
  byteOffset: MutPtr<usize>,
): i32;
declare function napi_get_value_double(env: Ptr<u8>, v: Ptr<u8>, result: MutPtr<f64>): i32;
declare function napi_get_value_bool(env: Ptr<u8>, v: Ptr<u8>, result: MutPtr<u8>): i32;
declare function napi_get_value_string_utf8(
  env: Ptr<u8>,
  v: Ptr<u8>,
  buf: MutPtr<u8>,
  bufsize: usize,
  result: MutPtr<usize>,
): i32;
declare function napi_coerce_to_string(env: Ptr<u8>, v: Ptr<u8>, result: MutPtr<Ptr<u8>>): i32;
declare function napi_get_array_length(env: Ptr<u8>, v: Ptr<u8>, result: MutPtr<u32>): i32;
declare function napi_get_element(env: Ptr<u8>, v: Ptr<u8>, index: u32, result: MutPtr<Ptr<u8>>): i32;
declare function napi_get_named_property(env: Ptr<u8>, v: Ptr<u8>, name: Ptr<u8>, result: MutPtr<Ptr<u8>>): i32;
declare function napi_create_double(env: Ptr<u8>, d: f64, result: MutPtr<Ptr<u8>>): i32;
declare function napi_get_boolean(env: Ptr<u8>, b: u8, result: MutPtr<Ptr<u8>>): i32;
declare function napi_create_string_utf8(env: Ptr<u8>, text: Ptr<u8>, size: usize, result: MutPtr<Ptr<u8>>): i32;
declare function napi_create_buffer_copy(
  env: Ptr<u8>,
  size: usize,
  data: Ptr<u8>,
  resultData: MutPtr<MutPtr<u8>>,
  result: MutPtr<Ptr<u8>>,
): i32;
declare function napi_get_null(env: Ptr<u8>, result: MutPtr<Ptr<u8>>): i32;
declare function napi_get_undefined(env: Ptr<u8>, result: MutPtr<Ptr<u8>>): i32;
declare function napi_get_global(env: Ptr<u8>, result: MutPtr<Ptr<u8>>): i32;
declare function napi_create_object(env: Ptr<u8>, result: MutPtr<Ptr<u8>>): i32;
declare function napi_set_named_property(env: Ptr<u8>, o: Ptr<u8>, name: Ptr<u8>, v: Ptr<u8>): i32;
declare function napi_create_array(env: Ptr<u8>, result: MutPtr<Ptr<u8>>): i32;
declare function napi_set_element(env: Ptr<u8>, a: Ptr<u8>, index: u32, v: Ptr<u8>): i32;
declare function napi_call_function(
  env: Ptr<u8>,
  recv: Ptr<u8>,
  fn: Ptr<u8>,
  argc: usize,
  argv: Ptr<Ptr<u8>>,
  result: MutPtr<Ptr<u8>>,
): i32;
declare function napi_throw(env: Ptr<u8>, err: Ptr<u8>): i32;
declare function napi_create_error(env: Ptr<u8>, code: Ptr<u8>, msg: Ptr<u8>, result: MutPtr<Ptr<u8>>): i32;
declare function napi_create_type_error(env: Ptr<u8>, code: Ptr<u8>, msg: Ptr<u8>, result: MutPtr<Ptr<u8>>): i32;
declare function napi_create_promise(env: Ptr<u8>, deferred: MutPtr<Ptr<u8>>, promise: MutPtr<Ptr<u8>>): i32;
declare function napi_resolve_deferred(env: Ptr<u8>, deferred: Ptr<u8>, resolution: Ptr<u8>): i32;
declare function napi_reject_deferred(env: Ptr<u8>, deferred: Ptr<u8>, rejection: Ptr<u8>): i32;
declare function napi_create_function(
  env: Ptr<u8>,
  name: Ptr<u8>,
  length: usize,
  cb: (env: Ptr<u8>, info: Ptr<u8>) => Ptr<u8>,
  data: Ptr<u8>,
  result: MutPtr<Ptr<u8>>,
): i32;
declare function napi_create_threadsafe_function(
  env: Ptr<u8>,
  func: Ptr<u8>,
  asyncResource: Ptr<u8>,
  asyncResourceName: Ptr<u8>,
  maxQueueSize: usize,
  initialThreadCount: usize,
  threadFinalizeData: Ptr<u8>,
  threadFinalizeCb: Ptr<u8>,
  context: Ptr<u8>,
  callJsCb: (env: Ptr<u8>, js: Ptr<u8>, context: Ptr<u8>, data: Ptr<u8>) => void,
  result: MutPtr<Ptr<u8>>,
): i32;
declare function napi_call_threadsafe_function(tsfn: Ptr<u8>, data: Ptr<u8>, mode: i32): i32;
declare function napi_release_threadsafe_function(tsfn: Ptr<u8>, mode: i32): i32;
declare function napi_add_env_cleanup_hook(env: Ptr<u8>, fun: (arg: Ptr<u8>) => void, arg: Ptr<u8>): i32;
declare function napi_remove_env_cleanup_hook(env: Ptr<u8>, fun: (arg: Ptr<u8>) => void, arg: Ptr<u8>): i32;

const _fishaddon_spin = new Atomic<i32>(0);

function _fishaddon_lock(): void {
  while (_fishaddon_spin.exchange(1) !== 0) {}
}

function _fishaddon_unlock(): void {
  _fishaddon_spin.store(0);
}

export function fishaddon_arg(env: Ptr<u8>, info: Ptr<u8>, i: i64): Ptr<u8> {
  const zero: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  let argv: FixedArray<Ptr<u8>, 16> = [
    zero, zero, zero, zero, zero, zero, zero, zero,
    zero, zero, zero, zero, zero, zero, zero, zero,
  ];
  let argc: usize = 16;
  unsafe {
    napi_get_cb_info(
      env,
      info,
      mutPtrOf(argc),
      mutPtrOf(argv[0]),
      nullPtr<u8>() as MutPtr<Ptr<u8>>,
      nullPtr<u8>() as MutPtr<Ptr<u8>>,
    );
  }
  if (i >= 0 && i < (argc as i64) && i < 16) return argv[i as usize]!;
  let u: Ptr<u8> = zero;
  unsafe { napi_get_undefined(env, mutPtrOf(u)) };
  return u;
}

// N-API's value types, with arrays as 100 and Uint8Arrays, Buffers among them, as 101.
export function fishaddon_kind(env: Ptr<u8>, v: Ptr<u8>): i32 {
  let isVal: u8 = 0;
  if (unsafe { napi_is_array(env, v, mutPtrOf(isVal)) } === 0 && isVal !== 0) return 100;
  isVal = 0;
  if (unsafe { napi_is_typedarray(env, v, mutPtrOf(isVal)) } === 0 && isVal !== 0) {
    let kind: i32 = -1;
    let length: usize = 0;
    unsafe {
      napi_get_typedarray_info(
        env,
        v,
        mutPtrOf(kind),
        mutPtrOf(length),
        nullPtr<u8>() as MutPtr<Ptr<u8>>,
        nullPtr<u8>() as MutPtr<Ptr<u8>>,
        nullPtr<u8>() as MutPtr<usize>,
      );
    }
    return kind === 1 ? 101 : 6;
  }
  let t: i32 = 0;
  unsafe { napi_typeof(env, v, mutPtrOf(t)) };
  return t;
}

export function fishaddon_number(env: Ptr<u8>, v: Ptr<u8>): f64 {
  let d: f64 = 0.0;
  unsafe { napi_get_value_double(env, v, mutPtrOf(d)) };
  return d;
}

export function fishaddon_bool(env: Ptr<u8>, v: Ptr<u8>): i32 {
  let b: u8 = 0;
  unsafe { napi_get_value_bool(env, v, mutPtrOf(b)) };
  return b !== 0 ? 1 : 0;
}

export function fishaddon_string_size(env: Ptr<u8>, v: Ptr<u8>): i64 {
  let n: usize = 0;
  unsafe { napi_get_value_string_utf8(env, v, nullPtr<u8>(), 0, mutPtrOf(n)) };
  return n as i64;
}

export function fishaddon_string_copy(env: Ptr<u8>, v: Ptr<u8>, out: MutPtr<u8>, size: i64): void {
  let n: usize = 0;
  unsafe { napi_get_value_string_utf8(env, v, out, size as usize, mutPtrOf(n)) };
}

export function fishaddon_bigint_text(env: Ptr<u8>, v: Ptr<u8>): Ptr<u8> {
  let s: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  unsafe { napi_coerce_to_string(env, v, mutPtrOf(s)) };
  return s;
}

export function fishaddon_bytes_size(env: Ptr<u8>, v: Ptr<u8>): i64 {
  let length: usize = 0;
  unsafe {
    napi_get_typedarray_info(
      env,
      v,
      nullPtr<u8>() as MutPtr<i32>,
      mutPtrOf(length),
      nullPtr<u8>() as MutPtr<Ptr<u8>>,
      nullPtr<u8>() as MutPtr<Ptr<u8>>,
      nullPtr<u8>() as MutPtr<usize>,
    );
  }
  return length as i64;
}

export function fishaddon_bytes_copy(env: Ptr<u8>, v: Ptr<u8>, out: MutPtr<u8>, size: i64): void {
  let length: usize = 0;
  let data: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  unsafe {
    napi_get_typedarray_info(
      env,
      v,
      nullPtr<u8>() as MutPtr<i32>,
      mutPtrOf(length),
      mutPtrOf(data),
      nullPtr<u8>() as MutPtr<Ptr<u8>>,
      nullPtr<u8>() as MutPtr<usize>,
    );
    const n: usize = length < (size as usize) ? length : (size as usize);
    if (n > 0) memcpy(out, data, n);
  }
}

export function fishaddon_length(env: Ptr<u8>, v: Ptr<u8>): i64 {
  let n: u32 = 0;
  unsafe { napi_get_array_length(env, v, mutPtrOf(n)) };
  return n as i64;
}

export function fishaddon_element(env: Ptr<u8>, v: Ptr<u8>, i: i64): Ptr<u8> {
  let e: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  if (unsafe { napi_get_element(env, v, i as u32, mutPtrOf(e)) } !== 0)
    unsafe { napi_get_undefined(env, mutPtrOf(e)) };
  return e;
}

export function fishaddon_property(env: Ptr<u8>, v: Ptr<u8>, name: Ptr<u8>): Ptr<u8> {
  let p: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  if (unsafe { napi_get_named_property(env, v, name, mutPtrOf(p)) } !== 0)
    unsafe { napi_get_undefined(env, mutPtrOf(p)) };
  return p;
}

export function fishaddon_make_number(env: Ptr<u8>, d: f64): Ptr<u8> {
  let v: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  unsafe { napi_create_double(env, d, mutPtrOf(v)) };
  return v;
}

export function fishaddon_make_bool(env: Ptr<u8>, b: i32): Ptr<u8> {
  let v: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  unsafe { napi_get_boolean(env, b !== 0 ? (1 as u8) : (0 as u8), mutPtrOf(v)) };
  return v;
}

export function fishaddon_make_string(env: Ptr<u8>, text: Ptr<u8>, size: i64): Ptr<u8> {
  let v: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  unsafe {
    napi_create_string_utf8(env, size === 0 ? cString("") : text, size as usize, mutPtrOf(v));
  }
  return v;
}

function _fishaddon_global_call(env: Ptr<u8>, holder: Ptr<u8>, name: Ptr<u8>, arg: Ptr<u8>): Ptr<u8> {
  const zero: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  let global: Ptr<u8> = zero;
  let obj: Ptr<u8> = zero;
  let fnVal: Ptr<u8> = zero;
  let result: Ptr<u8> = zero;
  let argCopy: Ptr<u8> = arg;
  unsafe {
    napi_get_global(env, mutPtrOf(global));
    obj = global;
    if ((holder as usize) !== 0) napi_get_named_property(env, global, holder, mutPtrOf(obj));
    napi_get_named_property(env, obj, name, mutPtrOf(fnVal));
    if (napi_call_function(env, obj, fnVal, 1, ptrOf(argCopy), mutPtrOf(result)) !== 0)
      napi_get_undefined(env, mutPtrOf(result));
  }
  return result;
}

export function fishaddon_make_bigint(env: Ptr<u8>, text: Ptr<u8>, size: i64): Ptr<u8> {
  return _fishaddon_global_call(
    env,
    unsafe { nullPtr<u8>() as Ptr<u8> },
    cString("BigInt"),
    fishaddon_make_string(env, text, size),
  );
}

export function fishaddon_make_bytes(env: Ptr<u8>, data: Ptr<u8>, size: i64): Ptr<u8> {
  let v: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  unsafe {
    napi_create_buffer_copy(
      env,
      size as usize,
      size === 0 ? cString("") : data,
      nullPtr<u8>() as MutPtr<MutPtr<u8>>,
      mutPtrOf(v),
    );
  }
  return v;
}

export function fishaddon_make_null(env: Ptr<u8>): Ptr<u8> {
  let v: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  unsafe { napi_get_null(env, mutPtrOf(v)) };
  return v;
}

export function fishaddon_make_undefined(env: Ptr<u8>): Ptr<u8> {
  let v: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  unsafe { napi_get_undefined(env, mutPtrOf(v)) };
  return v;
}

export function fishaddon_make_object(env: Ptr<u8>): Ptr<u8> {
  let v: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  unsafe { napi_create_object(env, mutPtrOf(v)) };
  return v;
}

export function fishaddon_set_property(env: Ptr<u8>, o: Ptr<u8>, name: Ptr<u8>, v: Ptr<u8>): void {
  unsafe { napi_set_named_property(env, o, name, v) };
}

export function fishaddon_make_array(env: Ptr<u8>): Ptr<u8> {
  let v: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  unsafe { napi_create_array(env, mutPtrOf(v)) };
  return v;
}

export function fishaddon_set_element(env: Ptr<u8>, a: Ptr<u8>, i: i64, v: Ptr<u8>): void {
  unsafe { napi_set_element(env, a, i as u32, v) };
}

// Throws an Error, or a TypeError for type 1, and gives null, which N-API takes as no result.
export function fishaddon_throw(env: Ptr<u8>, kind: i32, text: Ptr<u8>, size: i64): Ptr<u8> {
  const zero: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  let message: Ptr<u8> = zero;
  let error: Ptr<u8> = zero;
  unsafe {
    napi_create_string_utf8(env, size === 0 ? cString("") : text, size as usize, mutPtrOf(message));
    if (kind === 1) napi_create_type_error(env, zero, message, mutPtrOf(error));
    else napi_create_error(env, zero, message, mutPtrOf(error));
    napi_throw(env, error);
  }
  return zero;
}

// Field byte offsets of FishAddonPending on 64-bit targets:
// 0: deferred, 8: promise, 16: tsfn, 24: ok (i32), 32: text, 40: size, 48: closed (i32), 52: cleanup_done (i32), 56: refs (i32).
function _fishaddon_read_ptr(p: MutPtr<u8>, off: i64): Ptr<u8> {
  return unsafe { (p.offset(off) as Ptr<Ptr<u8>>).read() };
}
function _fishaddon_write_ptr(p: MutPtr<u8>, off: i64, v: Ptr<u8>): void {
  unsafe { (p.offset(off) as MutPtr<Ptr<u8>>).write(v) };
}
function _fishaddon_read_i32(p: MutPtr<u8>, off: i64): i32 {
  return unsafe { (p.offset(off) as Ptr<i32>).read() };
}
function _fishaddon_write_i32(p: MutPtr<u8>, off: i64, v: i32): void {
  unsafe { (p.offset(off) as MutPtr<i32>).write(v) };
}
function _fishaddon_read_usize(p: MutPtr<u8>, off: i64): usize {
  return unsafe { (p.offset(off) as Ptr<usize>).read() };
}
function _fishaddon_write_usize(p: MutPtr<u8>, off: i64, v: usize): void {
  unsafe { (p.offset(off) as MutPtr<usize>).write(v) };
}

function _fishaddon_pending_drop(p: MutPtr<u8>, n: i32): void {
  let doFree = false;
  let textPtr: MutPtr<u8> = unsafe { nullPtr<u8>() };
  _fishaddon_lock();
  const refs = _fishaddon_read_i32(p, 56) - n;
  _fishaddon_write_i32(p, 56, refs);
  if (refs <= 0) {
    doFree = true;
    textPtr = unsafe { _fishaddon_read_ptr(p, 32) as MutPtr<u8> };
  }
  _fishaddon_unlock();
  if (doFree) {
    unsafe {
      if ((textPtr as usize) !== 0) free(textPtr);
      free(p);
    }
  }
}

function _fishaddon_cleanup(arg: Ptr<u8>): void {
  const p: MutPtr<u8> = unsafe { arg as MutPtr<u8> };
  let tsfn: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  _fishaddon_lock();
  _fishaddon_write_i32(p, 52, 1);
  if (_fishaddon_read_i32(p, 48) === 0) tsfn = _fishaddon_read_ptr(p, 16);
  _fishaddon_write_i32(p, 48, 1);
  _fishaddon_write_ptr(p, 16, unsafe { nullPtr<u8>() as Ptr<u8> });
  _fishaddon_unlock();
  if (unsafe { (tsfn as usize) !== 0 }) unsafe { napi_release_threadsafe_function(tsfn, 1) };
  _fishaddon_pending_drop(p, 1);
}

function _fishaddon_settle_js(env: Ptr<u8>, _js: Ptr<u8>, _context: Ptr<u8>, data: Ptr<u8>): void {
  const p: MutPtr<u8> = unsafe { data as MutPtr<u8> };
  let drop: i32 = 1;
  if (unsafe { (env as usize) !== 0 }) {
    let dropHook = false;
    _fishaddon_lock();
    if (_fishaddon_read_i32(p, 52) === 0) {
      _fishaddon_write_i32(p, 52, 1);
      dropHook = true;
    }
    const ok = _fishaddon_read_i32(p, 24);
    const deferred = _fishaddon_read_ptr(p, 0);
    const textPtr = _fishaddon_read_ptr(p, 32);
    const textSize = _fishaddon_read_usize(p, 40);
    _fishaddon_unlock();
    if (dropHook) {
      unsafe { napi_remove_env_cleanup_hook(env, _fishaddon_cleanup, data) };
      if (ok === 2) {
        let undef: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
        unsafe {
          napi_get_undefined(env, mutPtrOf(undef));
          napi_resolve_deferred(env, deferred, undef);
        }
      } else {
        let textVal: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
        unsafe {
          napi_create_string_utf8(
            env,
            (textPtr as usize) !== 0 ? textPtr : cString(""),
            (textPtr as usize) !== 0 ? textSize : (0 as usize),
            mutPtrOf(textVal),
          );
        }
        if (ok !== 0) {
          const parsed = _fishaddon_global_call(env, cString("JSON"), cString("parse"), textVal);
          unsafe { napi_resolve_deferred(env, deferred, parsed) };
        } else {
          let errVal: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
          unsafe {
            napi_create_error(env, nullPtr<u8>() as Ptr<u8>, textVal, mutPtrOf(errVal));
            napi_reject_deferred(env, deferred, errVal);
          }
        }
      }
      drop = 2;
    }
  }
  _fishaddon_pending_drop(p, drop);
}

export function fishaddon_deferred(env: Ptr<u8>): i64 {
  const zero: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  const raw = unsafe { calloc(1, 72) };
  let deferred: Ptr<u8> = zero;
  let promise: Ptr<u8> = zero;
  let tsfn: Ptr<u8> = zero;
  let name: Ptr<u8> = zero;
  unsafe {
    napi_create_promise(env, mutPtrOf(deferred), mutPtrOf(promise));
    napi_create_string_utf8(env, cString("fish"), 4, mutPtrOf(name));
    napi_create_threadsafe_function(
      env,
      zero,
      zero,
      name,
      0,
      1,
      zero,
      zero,
      zero,
      _fishaddon_settle_js,
      mutPtrOf(tsfn),
    );
  }
  _fishaddon_write_ptr(raw, 0, deferred);
  _fishaddon_write_ptr(raw, 8, promise);
  _fishaddon_write_ptr(raw, 16, tsfn);
  _fishaddon_write_i32(raw, 56, 2);
  unsafe {
    napi_add_env_cleanup_hook(env, _fishaddon_cleanup, raw as Ptr<u8>);
    return (raw as usize) as i64;
  }
}

export function fishaddon_promise(id: i64): Ptr<u8> {
  const p: MutPtr<u8> = unsafe { (id as usize) as MutPtr<u8> };
  return _fishaddon_read_ptr(p, 8);
}

export function fishaddon_settle(id: i64, ok: i32, text: Ptr<u8>, size: i64): void {
  const p: MutPtr<u8> = unsafe { (id as usize) as MutPtr<u8> };
  let drop: i32 = 1;
  _fishaddon_lock();
  const closed = _fishaddon_read_i32(p, 48);
  const tsfn = _fishaddon_read_ptr(p, 16);
  if (closed === 0 && unsafe { (tsfn as usize) !== 0 }) {
    _fishaddon_write_i32(p, 24, ok);
    _fishaddon_write_usize(p, 40, size as usize);
    if (size > 0) {
      const buf = unsafe { malloc((size as usize) + 1) };
      if (unsafe { (buf as usize) !== 0 }) {
        unsafe {
          memcpy(buf, text, size as usize);
          buf.offset(size).write(0 as u8);
        }
        _fishaddon_write_ptr(p, 32, unsafe { buf as Ptr<u8> });
      }
    }
    _fishaddon_write_i32(p, 56, _fishaddon_read_i32(p, 56) + 1);
    _fishaddon_write_ptr(p, 16, unsafe { nullPtr<u8>() as Ptr<u8> });
    _fishaddon_write_i32(p, 48, 1);
    const st = unsafe { napi_call_threadsafe_function(tsfn, p as Ptr<u8>, 1) };
    unsafe { napi_release_threadsafe_function(tsfn, 0) };
    if (st !== 0) drop = 2;
  }
  _fishaddon_unlock();
  _fishaddon_pending_drop(p, drop);
}
`;

function glue(exports: Ref<Export[]>): string {
  const externs = exports
    .map(
      (e) =>
        `declare function fishaddon_${e.name}(env: Ptr<u8>, info: Ptr<u8>): Ptr<u8>;\nfunction fishaddon_cb_${e.name}(env: Ptr<u8>, info: Ptr<u8>): Ptr<u8> {\n  return unsafe { fishaddon_${e.name}(env, info) };\n}`,
    )
    .join("\n\n");
  const registered = exports
    .map(
      (e) =>
        `  unsafe {\n    napi_create_function(env, cString(${JSON.stringify(e.name)}), ${e.name.length}, fishaddon_cb_${e.name}, nullPtr<u8>() as Ptr<u8>, mutPtrOf(fnVal));\n    napi_set_named_property(env, exports, cString(${JSON.stringify(e.name)}), fnVal);\n  }`,
    )
    .join("\n");
  return `${GLUE}\n${externs}\n\nexport function napi_register_module_v1(env: Ptr<u8>, exports: Ptr<u8>): Ptr<u8> {\n  let fnVal: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };\n${registered}\n  return exports;\n}\n`;
}

function declarations(exports: Ref<Export[]>): string {
  return exports
    .map(
      (e) =>
        `export declare function ${e.name}(${e.params.map((p) => `${p.name}: ${tsType(p.shape)}`).join(", ")}): ${e.async ? `Promise<${tsType(e.returns)}>` : tsType(e.returns)};\n`,
    )
    .join("");
}

// The addon for the file `src`, whose generated entry imports it as `specifier`.
/** @throws {CompileError} */
export function addonOf(src: string, specifier: string): Addon {
  let ids: Ids = { last: 0 };
  const program = parse(src, ids);
  const exports = exportsOf(program, JAVASCRIPT);
  let conv = new Converters();
  let wrappers: string[] = [];
  for (const e of exports) wrappers.push(wrapper(e, conv));
  const fish = `import { ${exports.map((e) => e.name).join(", ")} } from ${JSON.stringify(specifier)};\n\n${DECLARED}\n${conv.code.join("\n")}\n${wrappers.join("\n")}`;
  return { fish, glue: glue(exports), dts: declarations(exports) };
}
