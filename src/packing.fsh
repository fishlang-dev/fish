import { catalogued, CompileError } from "./diag.fsh";
import {
  BUILTIN,
  Counter,
  INTEGER_SIZES,
  isBytes,
  typeText,
} from "./binary.fsh";
import type { ClassMember, TypeNode } from "./parser.fsh";

// `@derive(MessagePack)` and `@derive(Cbor)`: a class's codec written as Fish source, the class a
// map keyed by its field names, as any MessagePack or CBOR library writes an object. Values are
// read and written through std's `__mp*` and `__cbor*` helpers, which pick the smallest integer
// and length forms; decoding skips keys it doesn't know and throws on a missing field.

// `derive` is the name written in `@derive(...)`, `shown` the format's in errors, `prefix` std's
// helpers' and `suffix` the codec's methods'.
export type PackedFormat = {
  derive: string;
  shown: string;
  prefix: string;
  suffix: string;
};

export const MESSAGE_PACK: PackedFormat = {
  derive: "MessagePack",
  shown: "MessagePack",
  prefix: "__mp",
  suffix: "MessagePack",
};
export const CBOR: PackedFormat = {
  derive: "Cbor",
  shown: "CBOR",
  prefix: "__cbor",
  suffix: "Cbor",
};

// A decoded value's nesting of classes, past which untrusted input is refused, not recursed into.
const MAX_DEPTH = 512;

// The source of a class `name` holding only the codec's members, for its `members`' fields.
/** @throws {CompileError} */
export function packedClass(
  name: string,
  members: Ref<ClassMember[]>,
  f: Ref<PackedFormat>,
): string {
  let names = new Counter();
  let count = 0;
  let encode = "";
  let seen = "";
  let cases = "";
  let missing = "";
  for (const m of members) {
    if (m.kind === "constructor") {
      for (const p of m.params) {
        if (p.modifiers.length > 0)
          throw catalogued(
            "E1104",
            "packing.parameterProperty",
            [f.derive],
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
        [f.derive],
        m.start,
        m.end,
      );
    if (m.modifiers.includes("readonly"))
      throw catalogued(
        "E1104",
        "packing.readonlyField",
        [f.derive, field],
        m.start,
        m.end,
      );
    if (m.type === undefined)
      throw catalogued(
        "E1104",
        "packing.untypedField",
        [f.derive, field],
        m.start,
        m.end,
      );
    const t: Ref<TypeNode> = m.type;
    count++;
    encode += `${f.prefix}WriteString(out, "${field}");\n${encoded(`this.${field}`, t, f, names)}\n`;
    const read = decoded(t, f, names);
    seen += `let __seen_${field} = false;\n`;
    cases += `if (__key === "${field}") { ${read.stmts}v.${field} = ${read.expr}; __seen_${field} = true; }\nelse `;
    missing += `if (!__seen_${field}) throw new BinaryError("the ${f.shown} map for '${name}' has no '${field}'");\n`;
  }
  return `class ${name} {
  encode${f.suffix}(out: Mut<u8[]>): void {
    ${f.prefix}WriteMap(out, ${count});
${encode}  }
  to${f.suffix}(): u8[] {
    let out: u8[] = [];
    this.encode${f.suffix}(out);
    return out;
  }
  static decode${f.suffix}(bytes: Ref<u8[]>, at: Mut<BinaryCursor>, depth: i64): ${name} throws BinaryError {
    if (depth > ${MAX_DEPTH}) throw new BinaryError("the ${f.shown} value at offset " + String(at.at) + " nests over ${MAX_DEPTH} deep");
    let v = new ${name}();
${seen}    const __count = ${f.prefix}ReadMap(bytes, at);
    for (let __k = 0; __k < __count; __k++) {
      const __key = ${f.prefix}ReadString(bytes, at);
      ${cases}${f.prefix}Skip(bytes, at, depth + 1);
    }
${missing}    return v;
  }
  static from${f.suffix}(bytes: Ref<u8[]>): ${name} throws BinaryError {
    let at = new BinaryCursor(0, -1);
    const v = ${name}.decode${f.suffix}(bytes, at, 0);
    __binDone(bytes, at);
    return v;
  }
}`;
}

// The statement writing `expr`, of type `t`, to `out`.
/** @throws {CompileError} */
function encoded(
  expr: string,
  t: Ref<TypeNode>,
  f: Ref<PackedFormat>,
  names: Mut<Counter>,
): string {
  if (isBytes(t)) return `${f.prefix}WriteBytes(out, ${expr});`;
  if (t.kind === "array") {
    const x = names.next("x");
    return `${f.prefix}WriteArray(out, ${expr}.length); for (const ${x} of ${expr}) { ${encoded(x, t.element, f, names)} }`;
  }
  if (t.kind !== "ref" || t.args.length > 0) throw unsupportedType(t, f);
  if (INTEGER_SIZES.has(t.name))
    return t.name.startsWith("i")
      ? `${f.prefix}WriteSigned(out, ${expr} as i64);`
      : `${f.prefix}WriteUnsigned(out, ${expr} as u64);`;
  if (t.name === "f64") return `${f.prefix}WriteF64(out, ${expr});`;
  if (t.name === "f32") return `${f.prefix}WriteF32(out, ${expr});`;
  if (t.name === "boolean") return `${f.prefix}WriteBool(out, ${expr});`;
  if (t.name === "string") return `${f.prefix}WriteString(out, ${expr});`;
  if (BUILTIN.has(t.name)) throw unsupportedType(t, f);
  return `${expr}.encode${f.suffix}(out);`;
}

// The statements reading a value of type `t` and the expression giving it.
/** @throws {CompileError} */
function decoded(
  t: Ref<TypeNode>,
  f: Ref<PackedFormat>,
  names: Mut<Counter>,
): { stmts: string; expr: string } {
  if (isBytes(t)) return { stmts: "", expr: `${f.prefix}ReadBytes(bytes, at)` };
  if (t.kind === "array") {
    const n = names.next("n");
    const xs = names.next("xs");
    const i = names.next("i");
    const inner = decoded(t.element, f, names);
    const stmts = `const ${n} = ${f.prefix}ReadArray(bytes, at);\nlet ${xs}: ${typeText(t)} = [];\nfor (let ${i} = 0; ${i} < ${n}; ${i}++) { ${inner.stmts}${xs}.push(${inner.expr}); }\n`;
    return { stmts, expr: xs };
  }
  if (t.kind !== "ref" || t.args.length > 0) throw unsupportedType(t, f);
  const size = INTEGER_SIZES.get(t.name);
  if (size !== undefined) {
    const read = t.name.startsWith("i") ? "ReadSigned" : "ReadUnsigned";
    return {
      stmts: "",
      expr: `(${f.prefix}${read}(bytes, at, ${size}) as ${t.name})`,
    };
  }
  if (t.name === "f64")
    return { stmts: "", expr: `${f.prefix}ReadF64(bytes, at)` };
  if (t.name === "f32")
    return { stmts: "", expr: `${f.prefix}ReadF32(bytes, at)` };
  if (t.name === "boolean")
    return { stmts: "", expr: `${f.prefix}ReadBool(bytes, at)` };
  if (t.name === "string")
    return { stmts: "", expr: `${f.prefix}ReadString(bytes, at)` };
  if (BUILTIN.has(t.name)) throw unsupportedType(t, f);
  return {
    stmts: "",
    expr: `${t.name}.decode${f.suffix}(bytes, at, depth + 1)`,
  };
}

function unsupportedType(t: Ref<TypeNode>, f: Ref<PackedFormat>): CompileError {
  return catalogued("E1104", "packing.fieldType", [f.derive], t.start, t.end);
}
