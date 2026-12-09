// WebAssembly components: a file's `@component.export` classes and `@component.import` interfaces
// as the WIT a component host reads, and the canonical ABI's flat calling convention between them
// and Fish. An exported interface is one its class implements; a generated entry calls each of its
// functions as `new C().f(...)`, on a class made for each call, and C glue exports that under the
// component's name. An imported interface becomes a class of static methods of its name, calling
// C functions the glue defines over the core module's imports. Values crossing are sized numbers,
// boolean and string.
import { CompileError } from "./diag.fsh";
import { C_TYPES } from "./emit.fsh";
import type { Ids } from "./nodes.fsh";
import { parse, type Expr, type Span, type Stmt, type TypeMember, type TypeNode } from "./parser.fsh";

// What a component build writes: the generated entry, the C glue, the WIT, and its world's name.
export type Component = { fish: string; glue: string; wit: string; world: string };

// A parameter, or a function, with its Fish type and its WIT name.
type Value = { name: string; wit: string; type: string };
type Fn = { name: string; wit: string; params: Value[]; returns: string };
type Iface = { name: string; wit: string; fns: Fn[] };
type Exported = { cls: string; iface: Iface };

const WIT_TYPES = new Map<string, string>([
  ["i8", "s8"], ["i16", "s16"], ["i32", "s32"], ["i64", "s64"], ["u8", "u8"], ["u16", "u16"], ["u32", "u32"], ["u64", "u64"],
  ["f32", "f32"], ["f64", "f64"], ["boolean", "bool"], ["string", "string"],
]);

// The most flat values the canonical ABI passes as parameters before spilling them to memory,
// which isn't built.
const MAX_FLAT = 16;

// WIT's keywords, which a name escapes with `%`.
const KEYWORDS = new Set<string>([
  "use", "type", "func", "u8", "u16", "u32", "u64", "s8", "s16", "s32", "s64", "f32", "f64", "char", "bool", "string", "record", "resource",
  "own", "borrow", "flags", "variant", "enum", "option", "result", "future", "stream", "list", "tuple", "as", "from", "static", "interface",
  "import", "export", "world", "package", "constructor", "include", "with", "async", "error-context",
]);

// `@component.export` or `@component.import`, as "export" or "import".
export function componentMark(d: Ref<Expr>): string | undefined {
  if (d.kind !== "member" || (d.name !== "export" && d.name !== "import")) return undefined;
  const object: Ref<Expr> = d.object;
  return object.kind === "ident" && object.name === "component" ? d.name : undefined;
}

// A Fish name as WIT spells one: lowercase words joined by `-`, split where a lowercase letter or
// digit meets an uppercase one, and at `_`; undefined when that isn't a WIT name.
export function witName(name: string): string | undefined {
  let out = "";
  let lower = false;
  for (const c of name) {
    if (c === "_") {
      if (out !== "" && !out.endsWith("-")) out = `${out}-`;
      lower = false;
      continue;
    }
    const upper = c >= "A" && c <= "Z";
    if (upper && lower) out = `${out}-`;
    out = `${out}${c.toLowerCase()}`;
    lower = !upper;
  }
  return /^[a-z][a-z0-9]*(-[a-z][a-z0-9]*)*$/.test(out) ? out : undefined;
}

const spelled = (name: string) => (KEYWORDS.has(name) ? `%${name}` : name);

/** @throws {CompileError} */
function named(name: string, at: Ref<Span>): string {
  const wit = witName(name);
  if (wit === undefined) throw new CompileError("E1003", `'${name}' has no WIT spelling: WIT names are words of letters and digits, each starting with a letter; rename it`, at.start, at.end);
  return wit!;
}

/** @throws {CompileError} */
function valueType(t: Ref<TypeNode>, result: boolean): string {
  if (t.kind === "ref" && t.args.length === 0 && (WIT_TYPES.has(t.name) || (result && t.name === "void"))) return t.name;
  const what = t.kind === "ref" ? `'${t.name}'` : "this type";
  throw new CompileError("E1003", `a component can't pass ${what} yet; its functions take and give sized numbers, boolean and string`, t.start, t.end);
}

/** @throws {CompileError} */
function functionOf(m: Ref<TypeMember>): Fn {
  const plain = "a component interface's members are methods with their types written, like 'add(a: i32, b: i32): i32'";
  if (m.kind !== "method" || typeof m.name !== "string" || m.optional || m.typeParams.length > 0 || m.static === true || m.returns === undefined) throw new CompileError("E1003", plain, m.start, m.end);
  if (m.throws !== undefined) throw new CompileError("E1003", "a component's function can't throw yet, since WIT's result type isn't passed yet; return a value", m.start, m.end);
  let params: Value[] = [];
  let flat = 0;
  for (const p of m.params) {
    if (p.pattern.kind !== "ident" || p.type === undefined || p.rest || p.optional || p.default !== undefined) throw new CompileError("E1003", plain, p.start, p.end);
    const type = valueType(p.type!, false);
    flat += type === "string" ? 2 : 1;
    params.push({ name: p.pattern.name, wit: named(p.pattern.name, p), type });
  }
  if (flat > MAX_FLAT) throw new CompileError("E1003", `'${m.name}' takes more than ${MAX_FLAT} values once its strings are split in two, which a component passes through memory, not built yet; take fewer`, m.start, m.end);
  return { name: m.name, wit: named(m.name, m), params, returns: valueType(m.returns!, true) };
}

// An interface's functions as a component passes them.
/** @throws {CompileError} */
export function interfaceOf(d: Ref<Stmt>): Iface {
  if (d.kind !== "interface") throw new CompileError("E1104", "'@component.import' marks an interface, as in '@component.import declare interface Host { ... }'", d.start, d.end);
  if (d.typeParams.length > 0 || d.extends.length > 0) throw new CompileError("E1003", `a component's interface can't be generic or extend another; write '${d.name}''s functions out`, d.start, d.end);
  let fns: Fn[] = [];
  for (const m of d.members) fns.push(functionOf(m));
  return { name: d.name, wit: named(d.name, d), fns };
}

// The Fish an imported interface becomes: a class of its name whose static methods call the C
// functions the component's glue defines over the core module's imports. A string goes as its
// UTF-8 bytes and length; one given back is read by its length first, then copied out and freed.
/** @throws {CompileError} */
export function importSource(d: Ref<Stmt>): string {
  const iface = interfaceOf(d);
  let declared: string[] = [];
  let methods: string[] = [];
  for (const f of iface.fns) {
    const symbol = `fishwit_import_${iface.name}_${f.name}`;
    let taken: string[] = [];
    let given: string[] = [];
    let before: string[] = [];
    let args: string[] = [];
    for (let i: usize = 0; i < f.params.length; i++) {
      const type = f.params[i]!.type;
      given.push(`a${i}: ${type}`);
      if (type === "string") {
        taken.push(`p${i}: Ptr<u8>, n${i}: i32`);
        before.push(`    const b${i} = new TextEncoder().encode(a${i});`);
        args.push(`b${i}.length === 0 ? nullPtr<u8>() : ptrOf(b${i}[0]), b${i}.length as i32`);
      } else {
        taken.push(`a${i}: ${type}`);
        args.push(`a${i}`);
      }
    }
    const call = `unsafe { ${symbol}(${args.join(", ")}) }`;
    let body = before;
    if (f.returns === "string") {
      declared.push(`declare function ${symbol}(${taken.join(", ")}): i32;`);
      declared.push(`declare function ${symbol}_result(to: Ptr<u8>): void;`);
      body.push(`    const n = ${call};`);
      body.push("    let bytes: u8[] = new Array(n as i64).fill(0 as u8);");
      body.push(`    unsafe { ${symbol}_result(n === 0 ? nullPtr<u8>() : mutPtrOf(bytes[0])) };`);
      body.push("    return new TextDecoder().decode(bytes);");
    } else {
      declared.push(`declare function ${symbol}(${taken.join(", ")}): ${f.returns};`);
      body.push(f.returns === "void" ? `    ${call};` : `    return ${call};`);
    }
    methods.push(`  static ${f.name}(${given.join(", ")}): ${f.returns} {\n${body.join("\n")}\n  }\n`);
  }
  return `${declared.join("\n")}\nclass ${iface.name} {\n${methods.join("")}}\n`;
}

// A top-level statement's declaration: an export's or an ambient declaration's body, or itself.
function declOf(s: Ref<Stmt>): Ref<Stmt> {
  if (s.kind === "export") return s.body;
  if (s.kind === "declare") return s.body;
  return s;
}

function marked(decorators: Ref<Expr[] | undefined>, mark: string): Ref<Expr> | undefined {
  if (decorators === undefined) return undefined;
  for (const x of decorators) if (componentMark(x) === mark) return x;
  return undefined;
}

// The classes the file exports, with the interface each implements, and the interfaces it imports.
/** @throws {CompileError} */
function surfaceOf(program: Ref<Stmt[]>): { exports: Exported[]; imports: Iface[] } {
  let interfaces = new Map<string, Stmt>();
  for (const s of program) {
    const d = declOf(s);
    if (d.kind === "interface" && marked(d.decorators, "import") === undefined) interfaces.set(d.name, d.clone());
  }
  let exports: Exported[] = [];
  let imports: Iface[] = [];
  for (const s of program) {
    const d = declOf(s);
    if (d.kind === "function" && d.name === "main") throw new CompileError("E1104", "a component's host calls its exports, and nothing runs main; leave main out of a wasm32-wasip2 build, or build for wasm32-wasip1 to run it", d.start, d.end);
    if (d.kind === "interface" && marked(d.decorators, "import") !== undefined) imports.push(interfaceOf(d));
    if (d.kind !== "class") continue;
    const at = marked(d.decorators, "export");
    if (at === undefined) continue;
    const cls = d.name ?? "";
    if (d.typeParams.length > 0 || d.abstract) throw new CompileError("E1104", `'@component.export' makes '${cls}' for each call, so it can't be generic or abstract`, d.start, d.end);
    for (const m of d.members) {
      if (m.kind === "constructor" && m.params.length > 0) throw new CompileError("E1104", `'@component.export' makes '${cls}' with 'new ${cls}()' for each call, so its constructor takes no parameters`, m.start, m.end);
    }
    let any = false;
    for (const t of d.implements) {
      if (t.kind !== "ref" || t.args.length > 0) continue;
      const i = interfaces.get(t.name);
      if (i === undefined) continue;
      if (exports.some((e) => e.iface.name === t.name)) throw new CompileError("E1104", `'${t.name}' is exported by another class already; a component exports an interface once`, t.start, t.end);
      exports.push({ cls, iface: interfaceOf(i) });
      any = true;
    }
    if (!any) throw new CompileError("E1104", `'@component.export' exports the interfaces '${cls}' implements, and it implements none this file declares; declare one here, as in 'class ${cls} implements Calc'`, at!.start, at!.end);
  }
  return { exports, imports };
}

// The WIT: the package, each interface, and the world importing and exporting them.
function witOf(pkg: string, world: string, exports: Ref<Exported[]>, imports: Ref<Iface[]>): string {
  let lines: string[] = [`package fish:${pkg};`, ""];
  let all: Iface[] = [...imports];
  for (const e of exports) all.push(e.iface.clone());
  for (const i of all) {
    lines.push(`interface ${spelled(i.wit)} {`);
    for (const f of i.fns) {
      const params = f.params.map((p) => `${spelled(p.wit)}: ${WIT_TYPES.get(p.type)!}`).join(", ");
      lines.push(`  ${spelled(f.wit)}: func(${params})${f.returns === "void" ? "" : ` -> ${WIT_TYPES.get(f.returns)!}`};`);
    }
    lines.push("}");
    lines.push("");
  }
  lines.push(`world ${spelled(world)} {`);
  for (const i of imports) lines.push(`  import ${spelled(i.wit)};`);
  for (const e of exports) lines.push(`  export ${spelled(e.iface.wit)};`);
  lines.push("}");
  lines.push("");
  return lines.join("\n");
}

// The entry's helpers: a string from the bytes the host wrote into memory, and one given back in
// memory the host frees through the export's post-return function.
const STRINGS = `declare function fishwit_copy(from: Ptr<u8>, to: Ptr<u8>, size: i32): void;
declare function fishwit_give(ret: Ptr<u8>, from: Ptr<u8>, size: i32): void;

function fishwit_lift(p: Ptr<u8>, n: i32): string {
  let bytes: u8[] = new Array(n as i64).fill(0 as u8);
  if (n > 0) unsafe { fishwit_copy(p, mutPtrOf(bytes[0]), n) };
  return new TextDecoder().decode(bytes);
}

function fishwit_lower(s: string, ret: Ptr<u8>): void {
  const b = new TextEncoder().encode(s);
  unsafe { fishwit_give(ret, b.length === 0 ? nullPtr<u8>() : ptrOf(b[0]), b.length as i32) };
}
`;

const passesStrings = (exports: Ref<Exported[]>) => exports.some((e) => e.iface.fns.some((f) => f.returns === "string" || f.params.some((p) => p.type === "string")));

// The generated entry: the exported classes imported from the file, and a function per exported
// interface function, `fishwit_export_<class>_<function>` by their places.
function entryOf(specifier: string, exports: Ref<Exported[]>): string {
  let classes: string[] = [];
  for (const e of exports) if (!classes.includes(e.cls)) classes.push(e.cls);
  let out: string[] = [`import { ${classes.join(", ")} } from ${JSON.stringify(specifier)};\n`];
  if (passesStrings(exports)) out.push(STRINGS);
  for (let k: usize = 0; k < exports.length; k++) {
    const e: Ref<Exported> = exports[k]!;
    for (let j: usize = 0; j < e.iface.fns.length; j++) {
      const f: Ref<Fn> = e.iface.fns[j]!;
      let head: string[] = [];
      let args: string[] = [];
      for (let i: usize = 0; i < f.params.length; i++) {
        if (f.params[i]!.type === "string") {
          head.push(`p${i}: Ptr<u8>, n${i}: i32`);
          args.push(`fishwit_lift(p${i}, n${i})`);
        } else {
          head.push(`a${i}: ${f.params[i]!.type}`);
          args.push(`a${i}`);
        }
      }
      const call = `new ${e.cls}().${f.name}(${args.join(", ")})`;
      if (f.returns === "string") head.push("ret: Ptr<u8>");
      const body = f.returns === "string" ? `fishwit_lower(${call}, ret);` : f.returns === "void" ? `${call};` : `return ${call};`;
      out.push(`export function fishwit_export_${k}_${j}(${head.join(", ")}): ${f.returns === "string" ? "void" : f.returns} {\n  ${body}\n}\n`);
    }
  }
  return out.join("\n");
}

// How C spells a value as Fish gives or takes it, and as the canonical ABI's flat form does: a
// boolean is a C `_Bool` to Fish and an `i32` to the host.
const fishC = (type: string) => C_TYPES.get(type)!;
const flatC = (type: string) => (type === "boolean" ? "int32_t" : C_TYPES.get(type)!);

const GLUE = `#include <stdint.h>
#include <stdlib.h>
#include <string.h>

// A string a call gives back, as the canonical ABI lays out a return area: its address, then its
// length. One for the exports' results, one for the imports'.
static int32_t fishwit_ret[2];
static int32_t fishwit_got[2];

void fishwit_copy(const uint8_t *from, uint8_t *to, int32_t size) { memcpy(to, from, (size_t)size); }

void fishwit_give(int32_t *ret, const uint8_t *from, int32_t size) {
  uint8_t *p = malloc(size > 0 ? (size_t)size : 1);
  if (size > 0) memcpy(p, from, (size_t)size);
  ret[0] = (int32_t)(uintptr_t)p;
  ret[1] = size;
}

// What the host allocates arguments and imports' results in. An empty one is given no memory, so
// only a string with bytes is freed.
__attribute__((export_name("cabi_realloc"))) void *cabi_realloc(void *old, size_t old_size, size_t align, size_t size) {
  (void)old_size;
  if (size == 0) return (void *)align;
  return realloc(old, size);
}
`;

function importGlue(pkg: string, i: Ref<Iface>): string {
  let out: string[] = [];
  for (const f of i.fns) {
    const symbol = `fishwit_import_${i.name}_${f.name}`;
    const raw = `fishwit_raw_${i.name}_${f.name}`;
    let rawParams: string[] = [];
    let params: string[] = [];
    let args: string[] = [];
    for (let n: usize = 0; n < f.params.length; n++) {
      const type = f.params[n]!.type;
      if (type === "string") {
        rawParams.push(`uint8_t *p${n}, int32_t n${n}`);
        params.push(`uint8_t *p${n}, int32_t n${n}`);
        args.push(`p${n}, n${n}`);
      } else {
        rawParams.push(`${flatC(type)} a${n}`);
        params.push(`${fishC(type)} a${n}`);
        args.push(`a${n}`);
      }
    }
    const string = f.returns === "string";
    if (string) {
      rawParams.push("int32_t *ret");
      args.push("fishwit_got");
    }
    const rawReturns = string || f.returns === "void" ? "void" : flatC(f.returns);
    const listed = (l: Ref<string[]>) => (l.length === 0 ? "void" : l.join(", "));
    out.push(`__attribute__((import_module("fish:${pkg}/${i.wit}"), import_name("${f.wit}"))) ${rawReturns} ${raw}(${listed(rawParams)});`);
    const call = `${raw}(${args.join(", ")})`;
    if (string) {
      out.push(`int32_t ${symbol}(${listed(params)}) {\n  ${call};\n  return fishwit_got[1];\n}`);
      out.push(`void ${symbol}_result(uint8_t *to) {\n  if (fishwit_got[1] > 0) {\n    memcpy(to, (void *)(uintptr_t)fishwit_got[0], (size_t)fishwit_got[1]);\n    free((void *)(uintptr_t)fishwit_got[0]);\n  }\n}`);
    } else if (f.returns === "void") out.push(`void ${symbol}(${listed(params)}) { ${call}; }`);
    else if (f.returns === "boolean") out.push(`_Bool ${symbol}(${listed(params)}) { return ${call} != 0; }`);
    else out.push(`${fishC(f.returns)} ${symbol}(${listed(params)}) { return ${call}; }`);
  }
  return out.join("\n\n");
}

function exportGlue(pkg: string, k: usize, e: Ref<Exported>): string {
  let out: string[] = [];
  for (let j: usize = 0; j < e.iface.fns.length; j++) {
    const f: Ref<Fn> = e.iface.fns[j]!;
    const fish = `fishwit_export_${k}_${j}`;
    const name = `fish:${pkg}/${e.iface.wit}#${f.wit}`;
    let fishParams: string[] = [];
    let params: string[] = [];
    let args: string[] = [];
    let frees: string[] = [];
    for (let n: usize = 0; n < f.params.length; n++) {
      const type = f.params[n]!.type;
      if (type === "string") {
        fishParams.push("uint8_t *, int32_t");
        params.push(`uint8_t *p${n}, int32_t n${n}`);
        args.push(`p${n}, n${n}`);
        frees.push(`  if (n${n} > 0) free(p${n});`);
      } else {
        fishParams.push(fishC(type));
        params.push(`${flatC(type)} a${n}`);
        args.push(type === "boolean" ? `a${n} != 0` : `a${n}`);
      }
    }
    const string = f.returns === "string";
    if (string) {
      fishParams.push("int32_t *");
      args.push("fishwit_ret");
    }
    const fishReturns = string || f.returns === "void" ? "void" : fishC(f.returns);
    const returns = string ? "int32_t *" : f.returns === "void" ? "void" : flatC(f.returns);
    const listed = (l: Ref<string[]>) => (l.length === 0 ? "void" : l.join(", "));
    out.push(`${fishReturns} ${fish}(${listed(fishParams)});`);
    const call = `${fish}(${args.join(", ")});`;
    let body: string[] = [fishReturns === "void" ? `  ${call}` : `  ${fishReturns} r = ${call}`];
    for (const l of frees) body.push(l);
    if (string) body.push("  return fishwit_ret;");
    else if (f.returns !== "void") body.push("  return r;");
    out.push(`__attribute__((export_name("${name}"))) ${returns} fishwit_x_${k}_${j}(${listed(params)}) {\n${body.join("\n")}\n}`);
    if (string) out.push(`__attribute__((export_name("cabi_post_${name}"))) void fishwit_post_${k}_${j}(int32_t *ret) { free((void *)(uintptr_t)ret[0]); }`);
  }
  return out.join("\n\n");
}

// The component for the file `src`, whose generated entry imports it as `specifier`, in the WIT
// package `fish:<pkg>` and the world `world`, both Fish names spelled as WIT spells them.
/** @throws {CompileError} */
export function componentOf(src: string, specifier: string, pkg: string, world: string): Component {
  let ids: Ids = { last: 0 };
  const program = parse(src, ids);
  const { exports, imports } = surfaceOf(program);
  const nowhere: Span = { start: 0, end: 0 };
  if (exports.length === 0) throw new CompileError("E1104", "a wasm32-wasip2 build is a component exporting the interfaces its '@component.export' classes implement, and this file has none; mark one, as in '@component.export class CalcImpl implements Calc', or build for wasm32-wasip1 to run main", 0, 0);
  const pkgName = named(pkg, nowhere);
  const worldName = named(world, nowhere);
  let names: string[] = [worldName];
  for (const i of [...imports, ...exports.map((e) => e.iface.clone())]) {
    if (names.includes(i.wit)) throw new CompileError("E1104", `the interface '${i.name}' is '${i.wit}' in WIT, as is ${i.wit === worldName ? `the world, named after the file '${world}'` : "another interface"}; rename one`, 0, 0);
    names.push(i.wit);
  }
  let glue: string[] = [GLUE];
  for (const i of imports) glue.push(importGlue(pkgName, i));
  for (let k: usize = 0; k < exports.length; k++) glue.push(exportGlue(pkgName, k, exports[k]!));
  return { fish: entryOf(specifier, exports), glue: `${glue.join("\n\n")}\n`, wit: witOf(pkgName, worldName, exports, imports), world: worldName };
}
