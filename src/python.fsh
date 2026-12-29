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

// The C half: the conversions on the stable ABI, a function per export checking its argument
// count, and the module definition. Errors raised are TypeError, OverflowError for type 2, and
// RuntimeError for anything a Fish function throws.
const GLUE = String.raw`#define PY_SSIZE_T_CLEAN
#include <Python.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

PyObject *fishpy_arg(PyObject *args, int64_t i) { return PyTuple_GetItem(args, (Py_ssize_t)i); }

// None or a missing dict key is 0; bool is 1 before int's 2, since a bool is an int.
int32_t fishpy_kind(PyObject *v) {
  if (v == NULL || v == Py_None) return 0;
  if (PyBool_Check(v)) return 1;
  if (PyLong_Check(v)) return 2;
  if (PyFloat_Check(v)) return 3;
  if (PyUnicode_Check(v)) return 4;
  if (PyBytes_Check(v)) return 5;
  if (PyDict_Check(v)) return 6;
  if (PyList_Check(v)) return 7;
  return 8;
}

// Whether a number fits an i64 (as 0), a u64 (1) or a double (2).
int32_t fishpy_fits(PyObject *v, int32_t mode) {
  int fits = 1;
  if (mode == 2) fits = !(PyFloat_AsDouble(v) == -1.0 && PyErr_Occurred());
  else if (mode == 1) fits = !(PyLong_AsUnsignedLongLong(v) == (unsigned long long)-1 && PyErr_Occurred());
  else {
    int overflow = 0;
    PyLong_AsLongLongAndOverflow(v, &overflow);
    fits = overflow == 0 && !PyErr_Occurred();
  }
  PyErr_Clear();
  return fits;
}

int64_t fishpy_long(PyObject *v) { return PyLong_AsLongLong(v); }
uint64_t fishpy_ulong(PyObject *v) { return PyLong_AsUnsignedLongLong(v); }
double fishpy_float(PyObject *v) { return PyFloat_AsDouble(v); }

// -1 for a str that isn't valid Unicode, as one holding a lone surrogate isn't.
int64_t fishpy_text_size(PyObject *v) {
  if (v == NULL) return -1;
  Py_ssize_t n = 0;
  if (PyUnicode_AsUTF8AndSize(v, &n) == NULL) {
    PyErr_Clear();
    return -1;
  }
  return (int64_t)n;
}

void fishpy_text_copy(PyObject *v, char *out, int64_t size) {
  Py_ssize_t n = 0;
  const char *s = PyUnicode_AsUTF8AndSize(v, &n);
  if (s != NULL) memcpy(out, s, (size_t)(n < size ? n : size));
}

PyObject *fishpy_int_text(PyObject *v) { return PyObject_Str(v); }
void fishpy_release(PyObject *v) { Py_XDECREF(v); }
int64_t fishpy_bytes_size(PyObject *v) { return (int64_t)PyBytes_Size(v); }
void fishpy_bytes_copy(PyObject *v, void *out, int64_t size) { memcpy(out, PyBytes_AsString(v), (size_t)size); }
int64_t fishpy_length(PyObject *v) { return (int64_t)PyList_Size(v); }
PyObject *fishpy_element(PyObject *v, int64_t i) { return PyList_GetItem(v, (Py_ssize_t)i); }
PyObject *fishpy_item(PyObject *v, const char *name) { return PyDict_GetItemString(v, name); }

PyObject *fishpy_make_long(int64_t n) { return PyLong_FromLongLong(n); }
PyObject *fishpy_make_ulong(uint64_t n) { return PyLong_FromUnsignedLongLong(n); }
PyObject *fishpy_make_float(double n) { return PyFloat_FromDouble(n); }
PyObject *fishpy_make_bool(int32_t b) { return PyBool_FromLong(b); }
PyObject *fishpy_make_string(const char *text, int64_t size) { return PyUnicode_FromStringAndSize(size == 0 ? "" : text, (Py_ssize_t)size); }
PyObject *fishpy_make_bytes(const char *data, int64_t size) { return PyBytes_FromStringAndSize(size == 0 ? "" : data, (Py_ssize_t)size); }

PyObject *fishpy_make_int(const char *text, int64_t size) {
  char *s = malloc((size_t)size + 1);
  if (!s) return PyErr_NoMemory();
  memcpy(s, text, (size_t)size);
  s[size] = 0;
  PyObject *v = PyLong_FromString(s, NULL, 10);
  free(s);
  return v;
}

PyObject *fishpy_none(void) {
  Py_INCREF(Py_None);
  return Py_None;
}

PyObject *fishpy_make_dict(void) { return PyDict_New(); }
PyObject *fishpy_make_list(void) { return PyList_New(0); }

void fishpy_set_item(PyObject *d, const char *name, PyObject *v) {
  if (d && v && !PyErr_Occurred()) PyDict_SetItemString(d, name, v);
  Py_XDECREF(v);
}

void fishpy_push(PyObject *l, PyObject *v) {
  if (l && v && !PyErr_Occurred()) PyList_Append(l, v);
  Py_XDECREF(v);
}

PyObject *fishpy_raise(int32_t type, const char *text, int64_t size) {
  if (type == 3 && PyErr_Occurred()) return NULL;
  PyObject *message = PyUnicode_FromStringAndSize(size == 0 ? "" : text, (Py_ssize_t)size);
  PyErr_SetObject(type == 1 ? PyExc_TypeError : type == 2 ? PyExc_OverflowError : PyExc_RuntimeError, message);
  Py_XDECREF(message);
  return NULL;
}
`;

function glue(exports: Ref<Export[]>, module: string): string {
  let parts: string[] = [];
  for (const e of exports) {
    const n = e.params.length;
    parts.push(`PyObject *fishpy_${e.name}(PyObject *args);

static PyObject *fishpy_call_${e.name}(PyObject *self, PyObject *args) {
  Py_ssize_t given = PyTuple_Size(args);
  if (given != ${n}) {
    PyErr_Format(PyExc_TypeError, "${e.name}() takes ${n} positional argument${n === 1 ? "" : "s"} but %zd were given", given);
    return NULL;
  }
  PyObject *r = fishpy_${e.name}(args);
  if (r != NULL && PyErr_Occurred()) {
    Py_DECREF(r);
    return NULL;
  }
  return r;
}
`);
  }
  const methods = exports
    .map((e) => `  {"${e.name}", fishpy_call_${e.name}, METH_VARARGS, NULL},\n`)
    .join("");
  return `${GLUE}\n${parts.join("\n")}\nstatic PyMethodDef fishpy_methods[] = {\n${methods}  {NULL, NULL, 0, NULL},\n};\n\nstatic struct PyModuleDef fishpy_module = {PyModuleDef_HEAD_INIT, "${module}", NULL, -1, fishpy_methods};\n\nPyMODINIT_FUNC PyInit_${module}(void) { return PyModule_Create(&fishpy_module); }\n`;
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
