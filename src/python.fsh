// `fishc build --python`: a CPython extension module from a Fish file's exports, on the stable ABI
// (Py_LIMITED_API, 3.10 and up), so one build loads in every later CPython. As with an addon, a
// generated entry imports the file's exported functions and wraps each in a function the module's
// C half registers, converting every argument from its Python object and the result back, by the
// shapes `src/addon.fsh` reads from the signatures as written. A `.pyi` stub declares them.
import type { CompileError } from "./diag.fsh";
import {
  exportsOf,
  fishType,
  more,
  type Export,
  type Host,
  type Shape,
} from "./addon.fsh";
import type { Ids } from "./nodes.fsh";
import { parse } from "./parser.fsh";

// What the build writes: the generated entry, the module's C half and the stub.
export type PythonModule = { fish: string; glue: string; pyi: string };

const PYTHON: Host = { key: "Python", async: false };

// The ranges of the integer types narrower than 64 bits, which a Python int may overflow.
const NARROW: [string, string, string][] = [
  ["i8", "-128", "127"],
  ["i16", "-32768", "32767"],
  ["i32", "-2147483648", "2147483647"],
  ["u8", "0", "255"],
  ["u16", "0", "65535"],
  ["u32", "0", "4294967295"],
];

const WIDE: [string, string, string] = [
  "i64",
  "-9223372036854775808",
  "9223372036854775807",
];

function unsigned64(s: Ref<Shape>): boolean {
  return s.kind === "number" && (s.name === "u64" || s.name === "usize");
}

function floating(s: Ref<Shape>): boolean {
  return s.kind === "number" && (s.name === "f32" || s.name === "f64");
}

class PyConverters {
  keys: string[] = [];
  code: string[] = [];

  // The function reading a Python object as `s`, throwing a TypeError naming `at` if it isn't
  // one, or a FishPyOverflow if it is an int out of the type's range.
  input(this: Mut<this>, s: Ref<Shape>): string {
    const key = `in ${fishType(s)}`;
    const known = this.keys.indexOf(key);
    if (known >= 0) return `fishpy_in${known}`;
    const name = `fishpy_in${this.keys.length}`;
    this.keys.push(key);
    this.code.push("");
    const slot = this.code.length - 1;
    const t = fishType(s);
    let body: string[] = [];
    switch (s.kind) {
      case "number": {
        if (floating(s)) {
          more(body, [
            "  const k = unsafe { fishpy_kind(v) };",
            `  if (k !== 2 && k !== 3) throw new TypeError(\`\${at} must be a float\`);`,
            `  if (unsafe { fishpy_fits(v, 2) } === 0) throw new FishPyOverflow(\`\${at} is too large for a float\`);`,
            `  return unsafe { fishpy_float(v) } as ${s.name};`,
          ]);
          break;
        }
        body.push(
          `  if (unsafe { fishpy_kind(v) } !== 2) throw new TypeError(\`\${at} must be an int\`);`,
        );
        const range = NARROW.find((r) => r[0] === s.name) ?? WIDE;
        const outside = `throw new FishPyOverflow(\`\${at} must be an int from ${range[1]} to ${range[2]}\`);`;
        if (unsigned64(s)) {
          more(body, [
            `  if (unsafe { fishpy_fits(v, 1) } === 0) throw new FishPyOverflow(\`\${at} must be an int from 0 to 18446744073709551615\`);`,
            `  return unsafe { fishpy_ulong(v) } as ${s.name};`,
          ]);
          break;
        }
        more(body, [
          `  if (unsafe { fishpy_fits(v, 0) } === 0) ${outside}`,
          "  const n = unsafe { fishpy_long(v) };",
        ]);
        if (range[0] !== "i64")
          body.push(
            `  if (!(n >= ${range[1]} && n <= ${range[2]})) ${outside}`,
          );
        body.push(`  return n as ${s.name};`);
        break;
      }
      case "boolean":
        more(body, [
          `  if (unsafe { fishpy_kind(v) } !== 1) throw new TypeError(\`\${at} must be a bool\`);`,
          "  return unsafe { fishpy_long(v) } !== 0;",
        ]);
        break;
      case "string":
        more(body, [
          `  if (unsafe { fishpy_kind(v) } !== 4) throw new TypeError(\`\${at} must be a str\`);`,
          `  if (unsafe { fishpy_text_size(v) } < 0) throw new TypeError(\`\${at} must be a str of valid Unicode\`);`,
          "  return _fishpy_text(v);",
        ]);
        break;
      case "bigint":
        more(body, [
          `  if (unsafe { fishpy_kind(v) } !== 2) throw new TypeError(\`\${at} must be an int\`);`,
          "  const s = unsafe { fishpy_int_text(v) };",
          "  if (unsafe { fishpy_kind(s) } === 0) throw new FishPyPending();",
          "  const text = _fishpy_text(s);",
          "  unsafe { fishpy_release(s) };",
          "  return _fishpy_bigint(text);",
        ]);
        break;
      case "bytes":
        more(body, [
          `  if (unsafe { fishpy_kind(v) } !== 5) throw new TypeError(\`\${at} must be bytes\`);`,
          "  const size = unsafe { fishpy_bytes_size(v) };",
          "  let out: u8[] = new Array(size).fill(0 as u8);",
          "  if (size > 0) unsafe { fishpy_bytes_copy(v, mutPtrOf(out[0]), size) };",
          "  return out;",
        ]);
        break;
      case "array": {
        const of = this.input(s.of);
        more(body, [
          `  if (unsafe { fishpy_kind(v) } !== 7) throw new TypeError(\`\${at} must be a list\`);`,
          `  let out: ${t} = [];`,
          "  const n = unsafe { fishpy_length(v) };",
          `  for (let i: i64 = 0; i < n; i++) out.push(${of}(unsafe { fishpy_element(v, i) }, \`\${at}[\${i}]\`));`,
          "  return out;",
        ]);
        break;
      }
      case "object": {
        body.push(
          `  if (unsafe { fishpy_kind(v) } !== 6) throw new TypeError(\`\${at} must be a dict\`);`,
        );
        let parts: string[] = [];
        if (s.kind === "object")
          for (const f of s.fields) {
            const read = `unsafe { fishpy_item(v, cString("${f.name}")) }`;
            if (f.optional) {
              const of = this.input(f.shape);
              more(body, [
                `  const f_${f.name} = ${read};`,
                `  const k_${f.name} = unsafe { fishpy_kind(f_${f.name}) };`,
              ]);
              parts.push(
                `${f.name}: k_${f.name} === 0 ? undefined : ${of}(f_${f.name}, \`\${at}['${f.name}']\`)`,
              );
            } else
              parts.push(
                `${f.name}: ${this.input(f.shape)}(${read}, \`\${at}['${f.name}']\`)`,
              );
          }
        body.push(`  return { ${parts.join(", ")} };`);
        break;
      }
      case "option": {
        if (s.kind !== "option") break;
        const of = this.input(s.of);
        more(body, [
          `  if (unsafe { fishpy_kind(v) } === 0) return ${s.empty};`,
          `  return ${of}(v, at);`,
        ]);
        break;
      }
      case "void":
        body.push("  return;");
        break;
    }
    this.code[slot] =
      `function ${name}(v: Ptr<u8>, at: string): ${t} throws TypeError | FishPyOverflow | FishPyPending {\n${body.join("\n")}\n}\n`;
    return name;
  }

  // The function making the Python object, a new reference, for a Fish value of shape `s`.
  output(this: Mut<this>, s: Ref<Shape>): string {
    const key = `out ${fishType(s)}`;
    const known = this.keys.indexOf(key);
    if (known >= 0) return `fishpy_out${known}`;
    const name = `fishpy_out${this.keys.length}`;
    this.keys.push(key);
    this.code.push("");
    const slot = this.code.length - 1;
    let body: string[] = [];
    switch (s.kind) {
      case "number":
        if (floating(s))
          body.push("  return unsafe { fishpy_make_float(x as f64) };");
        else if (unsigned64(s))
          body.push("  return unsafe { fishpy_make_ulong(x as u64) };");
        else body.push("  return unsafe { fishpy_make_long(x as i64) };");
        break;
      case "boolean":
        body.push("  return unsafe { fishpy_make_bool(x ? 1 : 0) };");
        break;
      case "string":
        body.push("  return _fishpy_string(x);");
        break;
      case "bigint":
        more(body, [
          "  const text = new TextEncoder().encode(x.toString());",
          "  return unsafe { fishpy_make_int(ptrOf(text[0]), text.length as i64) };",
        ]);
        break;
      case "bytes":
        body.push(
          "  return unsafe { fishpy_make_bytes(x.length === 0 ? nullPtr<u8>() : ptrOf(x[0]), x.length as i64) };",
        );
        break;
      case "array": {
        const of = this.output(s.of);
        more(body, [
          "  const out = unsafe { fishpy_make_list() };",
          `  for (const e of x) unsafe { fishpy_push(out, ${of}(e)) };`,
          "  return out;",
        ]);
        break;
      }
      case "object": {
        body.push("  const out = unsafe { fishpy_make_dict() };");
        if (s.kind === "object")
          for (const f of s.fields) {
            const set = `unsafe { fishpy_set_item(out, cString("${f.name}"), ${this.output(f.shape)}(`;
            if (f.optional)
              more(body, [
                `  const f_${f.name} = x.${f.name};`,
                `  if (f_${f.name} !== undefined) ${set}f_${f.name}!)) };`,
              ]);
            else body.push(`  ${set}x.${f.name})) };`);
          }
        body.push("  return out;");
        break;
      }
      case "option": {
        if (s.kind !== "option") break;
        const of = this.output(s.of);
        more(body, [
          `  if (x === ${s.empty}) return unsafe { fishpy_none() };`,
          `  return ${of}(x!);`,
        ]);
        break;
      }
      case "void":
        body.push("  return unsafe { fishpy_none() };");
        break;
    }
    const param =
      s.kind === "void"
        ? ""
        : `x: ${s.kind === "number" || s.kind === "boolean" ? fishType(s) : `Ref<${fishType(s)}>`}`;
    this.code[slot] =
      `function ${name}(${param}): Ptr<u8> {\n${body.join("\n")}\n}\n`;
    return name;
  }
}

// The C functions the generated entry calls, all in the module's C half. A Python object is a
// `Ptr<u8>`; every one given to Fish is borrowed, and every one Fish makes is a new reference.
const DECLARED = `declare function fishpy_arg(args: Ptr<u8>, i: i64): Ptr<u8>;
declare function fishpy_kind(v: Ptr<u8>): i32;
declare function fishpy_fits(v: Ptr<u8>, mode: i32): i32;
declare function fishpy_long(v: Ptr<u8>): i64;
declare function fishpy_ulong(v: Ptr<u8>): u64;
declare function fishpy_float(v: Ptr<u8>): f64;
declare function fishpy_text_size(v: Ptr<u8>): i64;
declare function fishpy_text_copy(v: Ptr<u8>, out: MutPtr<u8>, size: i64): void;
declare function fishpy_int_text(v: Ptr<u8>): Ptr<u8>;
declare function fishpy_release(v: Ptr<u8>): void;
declare function fishpy_bytes_size(v: Ptr<u8>): i64;
declare function fishpy_bytes_copy(v: Ptr<u8>, out: MutPtr<u8>, size: i64): void;
declare function fishpy_length(v: Ptr<u8>): i64;
declare function fishpy_element(v: Ptr<u8>, i: i64): Ptr<u8>;
declare function fishpy_item(v: Ptr<u8>, name: Ptr<u8>): Ptr<u8>;
declare function fishpy_make_long(n: i64): Ptr<u8>;
declare function fishpy_make_ulong(n: u64): Ptr<u8>;
declare function fishpy_make_float(n: f64): Ptr<u8>;
declare function fishpy_make_bool(b: i32): Ptr<u8>;
declare function fishpy_make_string(text: Ptr<u8>, size: i64): Ptr<u8>;
declare function fishpy_make_int(text: Ptr<u8>, size: i64): Ptr<u8>;
declare function fishpy_make_bytes(data: Ptr<u8>, size: i64): Ptr<u8>;
declare function fishpy_none(): Ptr<u8>;
declare function fishpy_make_dict(): Ptr<u8>;
declare function fishpy_set_item(d: Ptr<u8>, name: Ptr<u8>, v: Ptr<u8>): void;
declare function fishpy_make_list(): Ptr<u8>;
declare function fishpy_push(l: Ptr<u8>, v: Ptr<u8>): void;
declare function fishpy_raise(type: i32, text: Ptr<u8>, size: i64): Ptr<u8>;

// An int out of a Fish type's range, raised in Python as OverflowError.
class FishPyOverflow extends Error {}

// A Python exception already set by a C-API call (such as int-to-str digit limit).
class FishPyPending extends Error {}

// The text of a str already known to be valid Unicode.
function _fishpy_text(v: Ptr<u8>): string {
  const size = unsafe { fishpy_text_size(v) };
  let bytes: u8[] = new Array(size + 1).fill(0 as u8);
  unsafe { fishpy_text_copy(v, mutPtrOf(bytes[0]), size) };
  bytes.pop();
  return new TextDecoder().decode(bytes);
}

// A bigint from the decimal text Python's str gives an int.
function _fishpy_bigint(text: string): bigint {
  let n: bigint = 0n;
  for (const c of text) if (c !== "-") n = n * 10n + BigInt(c.charCodeAt(0) - 48);
  return text.startsWith("-") ? -n : n;
}

function _fishpy_string(s: Ref<string>): Ptr<u8> {
  const bytes = new TextEncoder().encode(s);
  return unsafe { fishpy_make_string(bytes.length === 0 ? nullPtr<u8>() : ptrOf(bytes[0]), bytes.length as i64) };
}

function _fishpy_raised(type: i32, message: Ref<string>): Ptr<u8> {
  const bytes = new TextEncoder().encode(message);
  return unsafe { fishpy_raise(type, bytes.length === 0 ? nullPtr<u8>() : ptrOf(bytes[0]), bytes.length as i64) };
}
`;

function wrapper(e: Ref<Export>, conv: Mut<PyConverters>): string {
  let lines: string[] = [];
  let args: string[] = [];
  for (let i = 0; i < e.params.length; i++) {
    lines.push(
      `    const a${i} = ${conv.input(e.params[i]!.shape)}(unsafe { fishpy_arg(args, ${i}) }, "${e.name}() argument '${e.params[i]!.name}'");`,
    );
    args.push(`a${i}`);
  }
  const call = `${e.name}(${args.join(", ")})`;
  if (e.returns.kind === "void")
    more(lines, [`    ${call};`, "    return unsafe { fishpy_none() };"]);
  else
    more(lines, [
      `    const r = ${call};`,
      `    return ${conv.output(e.returns)}(r);`,
    ]);
  const converting = e.params.length > 0;
  const kind = converting
    ? "e instanceof TypeError ? 1 : e instanceof FishPyOverflow ? 2 : e instanceof FishPyPending ? 3 : 0"
    : "e instanceof TypeError ? 1 : 0";
  const body =
    converting || e.throws
      ? [
          "  try {",
          ...lines,
          "  } catch (e) {",
          `    return _fishpy_raised(${kind}, e.message);`,
          "  }",
        ]
      : lines.map((l) => l.slice(2));
  return `export function fishpy_${e.name}(args: Ptr<u8>): Ptr<u8> {\n${body.join("\n")}\n}\n`;
}

// The Fish glue for the CPython 3.10+ stable ABI (Py_LIMITED_API). CPython's C macros
// (PyModuleDef_HEAD_INIT, Py_INCREF, Py_DECREF, Py_XDECREF, Py_None, PyBool_Check, PyLong_Check,
// PyFloat_Check, PyUnicode_Check, PyBytes_Check, PyDict_Check, PyList_Check, PyModule_Create)
// are expanded by hand in Fish using @c structs and stable-ABI functions.
const GLUE = String.raw`const METH_VARARGS: i32 = 1;
const PYTHON_ABI_VERSION: i32 = 3;

@c
class PyModuleDefBase {
  ob_refcnt: isize = 1;
  ob_type: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  m_init: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  m_index: isize = 0;
  m_copy: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
}

@c
class PyMethodDef {
  ml_name: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  ml_meth: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  ml_flags: i32 = 0;
  ml_doc: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
}

@c
class PyModuleDef {
  m_base: PyModuleDefBase = new PyModuleDefBase();
  m_name: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  m_doc: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  m_size: isize = -1;
  m_methods: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  m_slots: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  m_traverse: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  m_clear: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  m_free: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
}

declare function malloc(size: usize): MutPtr<u8>;
declare function calloc(n: usize, size: usize): MutPtr<u8>;
declare function free(p: MutPtr<u8>): void;
declare function memcpy(dst: MutPtr<u8>, src: Ptr<u8>, n: usize): MutPtr<u8>;

declare function PyTuple_GetItem(args: Ptr<u8>, i: isize): Ptr<u8>;
declare function PyTuple_Size(args: Ptr<u8>): isize;
declare function PyEval_GetBuiltins(): Ptr<u8>;
declare function PyDict_GetItemString(d: Ptr<u8>, key: Ptr<u8>): Ptr<u8>;
declare function PyDict_SetItemString(d: Ptr<u8>, key: Ptr<u8>, v: Ptr<u8>): i32;
declare function PyDict_New(): Ptr<u8>;
declare function PyObject_IsInstance(v: Ptr<u8>, cls: Ptr<u8>): i32;
declare function PyLong_AsLongLong(v: Ptr<u8>): i64;
declare function PyLong_AsUnsignedLongLong(v: Ptr<u8>): u64;
declare function PyLong_AsLongLongAndOverflow(v: Ptr<u8>, overflow: MutPtr<i32>): i64;
declare function PyLong_FromLongLong(n: i64): Ptr<u8>;
declare function PyLong_FromUnsignedLongLong(n: u64): Ptr<u8>;
declare function PyLong_FromString(s: Ptr<u8>, pend: MutPtr<Ptr<u8>>, base: i32): Ptr<u8>;
declare function PyFloat_AsDouble(v: Ptr<u8>): f64;
declare function PyFloat_FromDouble(n: f64): Ptr<u8>;
declare function PyBool_FromLong(b: isize): Ptr<u8>;
declare function PyUnicode_AsUTF8AndSize(v: Ptr<u8>, size: MutPtr<isize>): Ptr<u8>;
declare function PyUnicode_FromStringAndSize(text: Ptr<u8>, size: isize): Ptr<u8>;
declare function PyObject_Str(v: Ptr<u8>): Ptr<u8>;
declare function PyBytes_Size(v: Ptr<u8>): isize;
declare function PyBytes_AsString(v: Ptr<u8>): Ptr<u8>;
declare function PyBytes_FromStringAndSize(data: Ptr<u8>, size: isize): Ptr<u8>;
declare function PyList_Size(v: Ptr<u8>): isize;
declare function PyList_GetItem(v: Ptr<u8>, i: isize): Ptr<u8>;
declare function PyList_New(len: isize): Ptr<u8>;
declare function PyList_Append(l: Ptr<u8>, v: Ptr<u8>): i32;
declare function Py_IncRef(v: Ptr<u8>): void;
declare function Py_DecRef(v: Ptr<u8>): void;
declare function PyErr_Occurred(): Ptr<u8>;
declare function PyErr_Clear(): void;
declare function PyErr_SetObject(exc: Ptr<u8>, val: Ptr<u8>): void;
declare function PyErr_NoMemory(): Ptr<u8>;
declare function Py_BuildValue(fmt: Ptr<u8>): Ptr<u8>;
declare function PyModule_Create2(def: MutPtr<PyModuleDef>, apiVersion: i32): Ptr<u8>;
declare function PyModule_AddObject(mod: Ptr<u8>, name: Ptr<u8>, val: Ptr<u8>): i32;
declare function PyCFunction_NewEx(ml: MutPtr<PyMethodDef>, self: Ptr<u8>, mod: Ptr<u8>): Ptr<u8>;
declare function fishpy_set_method(
  slot: MutPtr<PyMethodDef>,
  name: Ptr<u8>,
  meth: (self: Ptr<u8>, args: Ptr<u8>) => Ptr<u8>,
  flags: i32,
): void;

function _fishpy_builtin(name: Ptr<u8>): Ptr<u8> {
  const b = unsafe { PyEval_GetBuiltins() };
  if (unsafe { (b as usize) === 0 }) return unsafe { nullPtr<u8>() as Ptr<u8> };
  return unsafe { PyDict_GetItemString(b, name) };
}

function _fishpy_none_borrowed(): Ptr<u8> {
  const n = unsafe { Py_BuildValue(cString("")) };
  unsafe { Py_DecRef(n) };
  return n;
}

export function fishpy_arg(args: Ptr<u8>, i: i64): Ptr<u8> {
  return unsafe { PyTuple_GetItem(args, i as isize) };
}

// None or a missing dict key is 0; bool is 1 before int's 2, since a bool is an int.
export function fishpy_kind(v: Ptr<u8>): i32 {
  if (unsafe { (v as usize) === 0 }) return 0;
  if (unsafe { (v as usize) === (_fishpy_none_borrowed() as usize) }) return 0;
  if (unsafe { PyObject_IsInstance(v, _fishpy_builtin(cString("bool"))) } > 0) return 1;
  if (unsafe { PyObject_IsInstance(v, _fishpy_builtin(cString("int"))) } > 0) return 2;
  if (unsafe { PyObject_IsInstance(v, _fishpy_builtin(cString("float"))) } > 0) return 3;
  if (unsafe { PyObject_IsInstance(v, _fishpy_builtin(cString("str"))) } > 0) return 4;
  if (unsafe { PyObject_IsInstance(v, _fishpy_builtin(cString("bytes"))) } > 0) return 5;
  if (unsafe { PyObject_IsInstance(v, _fishpy_builtin(cString("dict"))) } > 0) return 6;
  if (unsafe { PyObject_IsInstance(v, _fishpy_builtin(cString("list"))) } > 0) return 7;
  return 8;
}

// Whether a number fits an i64 (as 0), a u64 (1) or a double (2).
export function fishpy_fits(v: Ptr<u8>, mode: i32): i32 {
  let fits: i32 = 1;
  if (mode === 2) {
    const d = unsafe { PyFloat_AsDouble(v) };
    if (d === -1.0 && unsafe { (PyErr_Occurred() as usize) !== 0 }) fits = 0;
  } else if (mode === 1) {
    const u = unsafe { PyLong_AsUnsignedLongLong(v) };
    if (u === (0 as u64) - (1 as u64) && unsafe { (PyErr_Occurred() as usize) !== 0 }) fits = 0;
  } else {
    let overflow: i32 = 0;
    unsafe { PyLong_AsLongLongAndOverflow(v, mutPtrOf(overflow)) };
    if (overflow !== 0 || unsafe { (PyErr_Occurred() as usize) !== 0 }) fits = 0;
  }
  unsafe { PyErr_Clear() };
  return fits;
}

export function fishpy_long(v: Ptr<u8>): i64 {
  return unsafe { PyLong_AsLongLong(v) };
}

export function fishpy_ulong(v: Ptr<u8>): u64 {
  return unsafe { PyLong_AsUnsignedLongLong(v) };
}

export function fishpy_float(v: Ptr<u8>): f64 {
  return unsafe { PyFloat_AsDouble(v) };
}

// -1 for a str that isn't valid Unicode, as one holding a lone surrogate isn't.
export function fishpy_text_size(v: Ptr<u8>): i64 {
  if (unsafe { (v as usize) === 0 }) return -1;
  let n: isize = 0;
  const s = unsafe { PyUnicode_AsUTF8AndSize(v, mutPtrOf(n)) };
  if (unsafe { (s as usize) === 0 }) {
    unsafe { PyErr_Clear() };
    return -1;
  }
  return n as i64;
}

export function fishpy_text_copy(v: Ptr<u8>, out: MutPtr<u8>, size: i64): void {
  let n: isize = 0;
  const s = unsafe { PyUnicode_AsUTF8AndSize(v, mutPtrOf(n)) };
  if (unsafe { (s as usize) !== 0 }) {
    const count = (n as i64) < size ? (n as usize) : (size as usize);
    if (count > 0) unsafe { memcpy(out, s, count) };
  }
}

export function fishpy_int_text(v: Ptr<u8>): Ptr<u8> {
  return unsafe { PyObject_Str(v) };
}

export function fishpy_release(v: Ptr<u8>): void {
  unsafe { Py_DecRef(v) };
}

export function fishpy_bytes_size(v: Ptr<u8>): i64 {
  return unsafe { PyBytes_Size(v) } as i64;
}

export function fishpy_bytes_copy(v: Ptr<u8>, out: MutPtr<u8>, size: i64): void {
  if (size > 0) unsafe { memcpy(out, PyBytes_AsString(v), size as usize) };
}

export function fishpy_length(v: Ptr<u8>): i64 {
  return unsafe { PyList_Size(v) } as i64;
}

export function fishpy_element(v: Ptr<u8>, i: i64): Ptr<u8> {
  return unsafe { PyList_GetItem(v, i as isize) };
}

export function fishpy_item(v: Ptr<u8>, name: Ptr<u8>): Ptr<u8> {
  return unsafe { PyDict_GetItemString(v, name) };
}

export function fishpy_make_long(n: i64): Ptr<u8> {
  return unsafe { PyLong_FromLongLong(n) };
}

export function fishpy_make_ulong(n: u64): Ptr<u8> {
  return unsafe { PyLong_FromUnsignedLongLong(n) };
}

export function fishpy_make_float(n: f64): Ptr<u8> {
  return unsafe { PyFloat_FromDouble(n) };
}

export function fishpy_make_bool(b: i32): Ptr<u8> {
  return unsafe { PyBool_FromLong(b as isize) };
}

export function fishpy_make_string(text: Ptr<u8>, size: i64): Ptr<u8> {
  return unsafe { PyUnicode_FromStringAndSize(size === 0 ? cString("") : text, size as isize) };
}

export function fishpy_make_bytes(data: Ptr<u8>, size: i64): Ptr<u8> {
  return unsafe { PyBytes_FromStringAndSize(size === 0 ? cString("") : data, size as isize) };
}

export function fishpy_make_int(text: Ptr<u8>, size: i64): Ptr<u8> {
  const s = unsafe { malloc((size as usize) + 1) };
  if (unsafe { (s as usize) === 0 }) return unsafe { PyErr_NoMemory() };
  unsafe {
    if (size > 0) memcpy(s, text, size as usize);
    s.offset(size).write(0 as u8);
    const v = PyLong_FromString(s as Ptr<u8>, nullPtr<u8>() as MutPtr<Ptr<u8>>, 10);
    free(s);
    return v;
  }
}

export function fishpy_none(): Ptr<u8> {
  return unsafe { Py_BuildValue(cString("")) };
}

export function fishpy_make_dict(): Ptr<u8> {
  return unsafe { PyDict_New() };
}

export function fishpy_make_list(): Ptr<u8> {
  return unsafe { PyList_New(0) };
}

export function fishpy_set_item(d: Ptr<u8>, name: Ptr<u8>, v: Ptr<u8>): void {
  if (unsafe { (d as usize) !== 0 && (v as usize) !== 0 && (PyErr_Occurred() as usize) === 0 })
    unsafe { PyDict_SetItemString(d, name, v) };
  unsafe { Py_DecRef(v) };
}

export function fishpy_push(l: Ptr<u8>, v: Ptr<u8>): void {
  if (unsafe { (l as usize) !== 0 && (v as usize) !== 0 && (PyErr_Occurred() as usize) === 0 })
    unsafe { PyList_Append(l, v) };
  unsafe { Py_DecRef(v) };
}

export function fishpy_raise(kind: i32, text: Ptr<u8>, size: i64): Ptr<u8> {
  const zero: Ptr<u8> = unsafe { nullPtr<u8>() as Ptr<u8> };
  if (kind === 3 && unsafe { (PyErr_Occurred() as usize) !== 0 }) return zero;
  const message = unsafe { PyUnicode_FromStringAndSize(size === 0 ? cString("") : text, size as isize) };
  const exc =
    kind === 1
      ? _fishpy_builtin(cString("TypeError"))
      : kind === 2
        ? _fishpy_builtin(cString("OverflowError"))
        : _fishpy_builtin(cString("RuntimeError"));
  unsafe {
    PyErr_SetObject(exc, message);
    Py_DecRef(message);
  }
  return zero;
}

function _fishpy_arity_error(msg: string): Ptr<u8> {
  const bytes = new TextEncoder().encode(msg);
  return fishpy_raise(
    1,
    bytes.length === 0 ? unsafe { nullPtr<u8>() as Ptr<u8> } : ptrOf(bytes[0]),
    bytes.length as i64,
  );
}
`;

// Tiny unavoidable C shim to write a C function pointer into PyMethodDef.ml_meth.
export const PYTHON_SHIM_C = String.raw`#include <stdint.h>
typedef struct {
  const char *ml_name;
  void *(*ml_meth)(void *, void *);
  int32_t ml_flags;
  const char *ml_doc;
} fishpy_method_def;

void fishpy_set_method(fishpy_method_def *slot, const char *name, void *(*meth)(void *, void *), int32_t flags) {
  slot->ml_name = name;
  slot->ml_meth = meth;
  slot->ml_flags = flags;
  slot->ml_doc = 0;
}
`;

function glue(exports: Ref<Export[]>, module: string): string {
  let parts: string[] = [];
  for (const e of exports) {
    const n = e.params.length;
    const plural = n === 1 ? "" : "s";
    parts.push(`declare function fishpy_${e.name}(args: Ptr<u8>): Ptr<u8>;

function fishpy_call_${e.name}(_self: Ptr<u8>, args: Ptr<u8>): Ptr<u8> {
  const given = unsafe { PyTuple_Size(args) } as i64;
  if (given !== ${n}) {
    return _fishpy_arity_error(\`${e.name}() takes ${n} positional argument${plural} but \${given} were given\`);
  }
  const r = unsafe { fishpy_${e.name}(args) };
  if (unsafe { (r as usize) !== 0 && (PyErr_Occurred() as usize) !== 0 }) {
    unsafe { Py_DecRef(r) };
    return unsafe { nullPtr<u8>() as Ptr<u8> };
  }
  return r;
}
`);
  }
  let regLines: string[] = [];
  for (let i = 0; i < exports.length; i++) {
    const e: Ref<Export> = exports[i]!;
    regLines.push(
      `  unsafe { fishpy_set_method(methods.offset(${i}), cString(${JSON.stringify(e.name)}), fishpy_call_${e.name}, METH_VARARGS) };`,
    );
  }
  return `${GLUE}\n${parts.join("\n")}\nexport function PyInit_${module}(): Ptr<u8> {\n  const methods: MutPtr<PyMethodDef> = unsafe { calloc(${exports.length + 1}, 32) as MutPtr<PyMethodDef> };\n${regLines.join("\n")}\n  // PyModuleDef layout on 64-bit: ob_refcnt(0)=1, m_name(40), m_size(56)=-1, m_methods(64).\n  const defRaw = unsafe { calloc(1, 104) };\n  unsafe {\n    (defRaw.offset(0) as MutPtr<isize>).write(1);\n    (defRaw.offset(40) as MutPtr<Ptr<u8>>).write(cString(${JSON.stringify(module)}));\n    (defRaw.offset(56) as MutPtr<isize>).write(-1);\n    (defRaw.offset(64) as MutPtr<Ptr<u8>>).write(methods as Ptr<u8>);\n    return PyModule_Create2(defRaw as MutPtr<PyModuleDef>, PYTHON_ABI_VERSION);\n  }\n}\n`;
}

// The stub's spellings, with each object type a TypedDict declared before its first use: under
// the name it was written as, or `_Object<n>` when written in place.
class Stub {
  keys: string[] = [];
  names: string[] = [];
  dicts: string[] = [];
  optional = false;

  pyType(this: Mut<this>, s: Ref<Shape>): string {
    switch (s.kind) {
      case "number":
        return floating(s) ? "float" : "int";
      case "bigint":
        return "int";
      case "boolean":
        return "bool";
      case "string":
        return "str";
      case "bytes":
        return "bytes";
      case "array":
        return `list[${this.pyType(s.of)}]`;
      case "option":
        return `${this.pyType(s.of)} | None`;
      case "object": {
        const key = `${s.name ?? ""} ${fishType(s)}`;
        const known = this.keys.indexOf(key);
        if (known >= 0) return this.names[known as usize]!;
        let fields: string[] = [];
        for (const f of s.fields) {
          const t = this.pyType(f.shape);
          if (f.optional) this.optional = true;
          fields.push(
            `${JSON.stringify(f.name)}: ${f.optional ? `NotRequired[${t}]` : t}`,
          );
        }
        let name = s.name ?? `_Object${this.keys.length + 1}`;
        while (this.names.includes(name)) name = `${name}_`;
        this.keys.push(key);
        this.names.push(name);
        this.dicts.push(
          `${name} = TypedDict(${JSON.stringify(name)}, {${fields.join(", ")}})\n`,
        );
        return name;
      }
    }
    return "None";
  }
}

function stub(exports: Ref<Export[]>): string {
  let s = new Stub();
  let defs: string[] = [];
  for (const e of exports)
    defs.push(
      `def ${e.name}(${e.params.map((p) => `${p.name}: ${s.pyType(p.shape)}`).join(", ")}) -> ${s.pyType(e.returns)}: ...\n`,
    );
  const imports =
    s.dicts.length === 0
      ? ""
      : `from typing import ${s.optional ? "NotRequired, " : ""}TypedDict\n\n`;
  return `${imports}${s.dicts.join("")}${s.dicts.length === 0 ? "" : "\n"}${defs.join("")}`;
}

// The module `module` for the file `src`, whose generated entry imports it as `specifier`.
/** @throws {CompileError} */
export function pythonOf(
  src: string,
  specifier: string,
  module: string,
): PythonModule {
  let ids: Ids = { last: 0 };
  const program = parse(src, ids);
  const exports = exportsOf(program, PYTHON);
  let conv = new PyConverters();
  let wrappers: string[] = [];
  for (const e of exports) wrappers.push(wrapper(e, conv));
  const fish = `import { ${exports.map((e) => e.name).join(", ")} } from ${JSON.stringify(specifier)};\n\n${DECLARED}\n${conv.code.join("\n")}\n${wrappers.join("\n")}`;
  return { fish, glue: glue(exports, module), pyi: stub(exports) };
}
