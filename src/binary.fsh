import { catalogued, CompileError } from "./diag.fsh";
import type { ClassMember, Expr, PropertyName, TypeNode } from "./parser.fsh";

// `@derive(Binary)`: the wire codec written for a class as Fish source, its fields in declaration
// order with no padding or tags, read and written through std's `__bin*` helpers. Decoding reads
// the borrowed input through a cursor, every read bounds-checked, and makes the value with
// `new C()`, setting each field.

// A field's byte order and the width in bytes of its length prefixes, from its `@binary`.
export type BinaryOptions = { little: boolean; prefix: i64 };

export const INTEGER_SIZES = new Map<string, i64>([
  ["u8", 1],
  ["i8", 1],
  ["u16", 2],
  ["i16", 2],
  ["u32", 4],
  ["i32", 4],
  ["u64", 8],
  ["i64", 8],
  ["usize", 8],
  ["isize", 8],
]);
// A decoded value's nesting of classes, past which untrusted input is refused, not recursed into.
export const MAX_DEPTH = 512;
const PREFIXES = new Map<string, i64>([
  ["u8", 1],
  ["u16", 2],
  ["u32", 4],
]);

// `@binary({ endian: "little" | "big", length: "u8" | "u16" | "u32" })`, each part optional.
/** @throws {CompileError} */
export function binaryOptions(d: Ref<Expr>): BinaryOptions {
  let options: BinaryOptions = { little: false, prefix: 4 };
  if (d.kind !== "call") return options;
  const arg: Ref<Expr> | undefined =
    d.args.length === 1 ? d.args[0]! : undefined;
  if (arg === undefined || arg.kind !== "object")
    throw catalogued("E1104", "binary.optionsObject", [], d.start, d.end);
  for (const p of arg.props) {
    const key = p.kind === "property" ? keyName(p.key) : "";
    const value: Ref<Expr> | undefined =
      p.kind === "property" ? p.value : undefined;
    const text =
      value !== undefined && value.kind === "string" ? value.value : "";
    if (key === "endian" && (text === "little" || text === "big"))
      options.little = text === "little";
    else if (key === "length" && PREFIXES.has(text))
      options.prefix = PREFIXES.get(text)!;
    else throw catalogued("E1104", "binary.options", [], p.start, p.end);
  }
  return options;
}

function keyName(key: Ref<PropertyName>): string {
  if (typeof key === "string") return key;
  return key.kind === "string"
    ? key.value
    : key.kind === "ident"
      ? key.name
      : "";
}

// The source of a class `name` holding only the codec's members, for its `members`' fields with
// each field's `options`.
/** @throws {CompileError} */
export function binaryClass(
  name: string,
  members: Ref<ClassMember[]>,
  options: Ref<Map<string, BinaryOptions>>,
): string {
  let names = new Counter();
  let encode = "";
  let decode = "";
  for (const m of members) {
    if (m.kind === "constructor") {
      for (const p of m.params) {
        if (p.modifiers.length > 0)
          throw catalogued(
            "E1104",
            "packing.parameterProperty",
            ["Binary"],
            p.start,
            p.end,
          );
      }
    }
    if (m.kind !== "field" || m.modifiers.includes("static")) continue;
    const field: string | undefined =
      typeof m.name === "string" ? m.name : undefined;
    if (field === undefined)
      throw catalogued(
        "E1104",
        "packing.computedField",
        ["Binary"],
        m.start,
        m.end,
      );
    if (m.modifiers.includes("readonly"))
      throw catalogued(
        "E1104",
        "packing.readonlyField",
        ["Binary", field],
        m.start,
        m.end,
      );
    if (m.type === undefined)
      throw catalogued("E1104", "binary.untypedField", [field], m.start, m.end);
    const o: BinaryOptions = options.get(field) ?? { little: false, prefix: 4 };
    const t: Ref<TypeNode> = m.type;
    if (fixedElement(t) !== undefined) {
      const i = names.next("i");
      encode += `for (const ${i} of this.${field}) { ${encoded(i, fixedElement(t)!, o, names)} }\n`;
      decode += `for (let ${i}: usize = 0; ${i} < v.${field}.length; ${i}++) { v.${field}[${i}] = ${decoded(fixedElement(t)!, o, names).expr}; }\n`;
      continue;
    }
    encode += encoded(`this.${field}`, t, o, names) + "\n";
    const read = decoded(t, o, names);
    decode += `${read.stmts}v.${field} = ${read.expr};\n`;
  }
  return `class ${name} {
  encodeBinary(out: Mut<u8[]>): void {
${encode}  }
  toBinary(): u8[] {
    let out: u8[] = [];
    this.encodeBinary(out);
    return out;
  }
  toFrame(): u8[] {
    let out: u8[] = [0, 0, 0, 0];
    this.encodeBinary(out);
    __binFramed(out);
    return out;
  }
  static decodeBinary(bytes: Ref<u8[]>, at: Mut<BinaryCursor>): ${name} throws BinaryError {
    if (at.depth > ${MAX_DEPTH}) throw new BinaryError("the binary value at offset " + String(at.at) + " nests over ${MAX_DEPTH} deep");
    __binRoom(at);
    at.depth++;
    const __start = at.at;
    let v = new ${name}();
${decode}    if (at.at === __start) __binEmpty(at);
    at.depth--;
    return v;
  }
  static fromBinary(bytes: Ref<u8[]>): ${name} throws BinaryError {
    let at = new BinaryCursor(0, -1);
    const v = ${name}.decodeBinary(bytes, at);
    __binDone(bytes, at);
    return v;
  }
  static readFrame(buffer: Mut<u8[]>, maxBytes: i64 = 16777216): ${name} | undefined throws BinaryError {
    const n = __binFrame(buffer, maxBytes);
    if (n < 0) return undefined;
    let at = new BinaryCursor(4, 4 + n);
    try {
      const v = ${name}.decodeBinary(buffer, at);
      __binDone(buffer, at);
      buffer.splice(0, 4 + n);
      return v;
    } catch (e) {
      buffer.splice(0, 4 + n);
      throw e;
    }
  }
}`;
}

// Fresh local names, so nested arrays' loops don't shadow one another.
export class Counter {
  count: i64 = 0;
  next(this: Mut<this>, base: string): string {
    this.count++;
    return `__bin${base}${this.count}`;
  }
}

// The element type of `FixedArray<T, N>` with T a number or boolean, written as a field.
function fixedElement(t: Ref<TypeNode>): Ref<TypeNode> | undefined {
  if (t.kind !== "ref" || t.name !== "FixedArray" || t.args.length !== 2)
    return undefined;
  const element: Ref<TypeNode> = t.args[0]!;
  const plain =
    element.kind === "ref" &&
    element.args.length === 0 &&
    (INTEGER_SIZES.has(element.name) ||
      element.name === "f32" ||
      element.name === "f64" ||
      element.name === "boolean");
  return plain ? t.args[0]! : undefined;
}

// Whether `t` is `u8[]`, written as a length then its bytes.
export function isBytes(t: Ref<TypeNode>): boolean {
  return (
    t.kind === "array" &&
    t.element.kind === "ref" &&
    t.element.name === "u8" &&
    t.element.args.length === 0
  );
}

// The statement writing `expr`, of type `t`, to `out`.
/** @throws {CompileError} */
function encoded(
  expr: string,
  t: Ref<TypeNode>,
  o: Ref<BinaryOptions>,
  names: Mut<Counter>,
): string {
  const little = o.little ? "true" : "false";
  if (isBytes(t))
    return `__binWriteBytes(out, ${expr}, ${o.prefix}, ${little});`;
  if (t.kind === "array") {
    const x = names.next("x");
    return `__binWriteLength(out, ${expr}.length, ${o.prefix}, ${little}); for (const ${x} of ${expr}) { ${encoded(x, t.element, o, names)} }`;
  }
  if (t.kind !== "ref" || t.args.length > 0) throw unsupportedType(t);
  const size = INTEGER_SIZES.get(t.name);
  if (size !== undefined)
    return `__binWriteUint(out, ${expr} as u64, ${size}, ${little});`;
  if (t.name === "f64") return `__binWriteF64(out, ${expr}, ${little});`;
  if (t.name === "f32") return `__binWriteF32(out, ${expr}, ${little});`;
  if (t.name === "boolean")
    return `__binWriteUint(out, ${expr} ? 1 : 0, 1, false);`;
  if (t.name === "string")
    return `__binWriteString(out, ${expr}, ${o.prefix}, ${little});`;
  if (BUILTIN.has(t.name)) throw unsupportedType(t);
  return `${expr}.encodeBinary(out);`;
}

// The statements reading a value of type `t` and the expression giving it.
/** @throws {CompileError} */
function decoded(
  t: Ref<TypeNode>,
  o: Ref<BinaryOptions>,
  names: Mut<Counter>,
): { stmts: string; expr: string } {
  const little = o.little ? "true" : "false";
  if (isBytes(t))
    return {
      stmts: "",
      expr: `__binReadBytes(bytes, at, ${o.prefix}, ${little})`,
    };
  if (t.kind === "array") {
    const n = names.next("n");
    const xs = names.next("xs");
    const i = names.next("i");
    const inner = decoded(t.element, o, names);
    const stmts = `const ${n} = __binReadLength(bytes, at, ${o.prefix}, ${little});\nlet ${xs}: ${typeText(t)} = [];\nfor (let ${i} = 0; ${i} < ${n}; ${i}++) { ${inner.stmts}${xs}.push(${inner.expr}); }\n`;
    return { stmts, expr: xs };
  }
  if (t.kind !== "ref" || t.args.length > 0) throw unsupportedType(t);
  const size = INTEGER_SIZES.get(t.name);
  if (size !== undefined)
    return {
      stmts: "",
      expr: `(__binReadUint(bytes, at, ${size}, ${little}) as ${t.name})`,
    };
  if (t.name === "f64")
    return { stmts: "", expr: `__binReadF64(bytes, at, ${little})` };
  if (t.name === "f32")
    return { stmts: "", expr: `__binReadF32(bytes, at, ${little})` };
  if (t.name === "boolean")
    return { stmts: "", expr: "__binReadBool(bytes, at)" };
  if (t.name === "string")
    return {
      stmts: "",
      expr: `__binReadString(bytes, at, ${o.prefix}, ${little})`,
    };
  if (BUILTIN.has(t.name)) throw unsupportedType(t);
  return { stmts: "", expr: `${t.name}.decodeBinary(bytes, at)` };
}

// Types with a name of their own that have no wire form here.
export const BUILTIN = new Set([
  "number",
  "bigint",
  "symbol",
  "i128",
  "u128",
  "Map",
  "Set",
  "Option",
  "Array",
  "FixedArray",
  "Record",
  "Date",
  "unknown",
  "any",
  "object",
  "null",
  "undefined",
  "void",
  "never",
]);

// The types a decoded array is written with: names and arrays of them, the only ones it reaches.
export function typeText(t: Ref<TypeNode>): string {
  if (t.kind === "array") return `${typeText(t.element)}[]`;
  return t.kind === "ref" ? t.name : "";
}

function unsupportedType(t: Ref<TypeNode>): CompileError {
  return catalogued("E1104", "binary.fieldType", [], t.start, t.end);
}
