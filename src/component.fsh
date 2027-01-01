// WebAssembly components: a file's `@component.export` classes and `@component.import` interfaces
// as the WIT a component host reads, and the canonical ABI between them and Fish. An exported
// interface is one its class implements; a generated entry calls each of its functions as
// `new C().f(...)`, on a class made for each call, and C glue exports that under the component's
// name. An imported interface becomes a class of static methods of its name, calling C functions
// the glue defines over the core module's imports.
//
// Generated Fish lifts and lowers every value from and to the canonical ABI's memory layout; the C
// glue moves the flat core values a call passes into and out of that layout. It holds each flat
// value as the zero-extended bits of its own type in a 64-bit slot, which reads back right whatever
// type the slot was joined to, so only the call's edges care about the joined types.
import { catalogued, CompileError } from "./diag.fsh";
import type { Ids } from "./nodes.fsh";
import {
  parse,
  type Expr,
  type Span,
  type Stmt,
  type TypeMember,
  type TypeNode,
} from "./parser.fsh";

// What a component build writes: the generated entry, the Fish canonical ABI glue, the tiny
// wasm32 export/import attribute shim, the WIT, and its world's name.
export type Component = {
  fish: string;
  glue: string;
  shim: string;
  wit: string;
  world: string;
};

// A value as WIT types it. A named type keeps its Fish name and its WIT one; an enum is a
// string-literal union when `literal`, else a Fish enum; a variant is a Fish enum whose cases hold
// one value or none. `ok` and a case's `payload` hold one type or none.
type Wit =
  | { kind: "prim"; name: string }
  | { kind: "string" }
  | { kind: "list"; of: Wit }
  | { kind: "option"; of: Wit }
  | { kind: "record"; name: string; wit: string; fields: Field[] }
  | { kind: "enum"; name: string; wit: string; cases: Case[]; literal: boolean }
  | { kind: "variant"; name: string; wit: string; cases: Case[] }
  | { kind: "result"; ok: Wit[]; err: Wit };
type Field = { name: string; wit: string; type: Wit };
type Case = { name: string; wit: string; payload: Wit[] };

// A function's parameters, its result (none for void) and what it throws (none, or one type, its
// `result`'s error). An interface's `pkg` is the WIT package it belongs to, "" for the file's own.
type Fn = {
  name: string;
  wit: string;
  params: Field[];
  returns: Wit[];
  throws: Wit[];
};
type Iface = { name: string; wit: string; pkg: string; fns: Fn[] };
type Exported = { cls: string; iface: Iface };

// The declarations a component's types may name, by name: type aliases, interfaces and enums.
type Decls = Map<string, Stmt>;

const PRIMS = new Map<string, string>([
  ["i8", "s8"],
  ["i16", "s16"],
  ["i32", "s32"],
  ["i64", "s64"],
  ["u8", "u8"],
  ["u16", "u16"],
  ["u32", "u32"],
  ["u64", "u64"],
  ["f32", "f32"],
  ["f64", "f64"],
  ["boolean", "bool"],
]);

// The most flat values the canonical ABI passes as parameters, and as results, before it passes
// them through memory.
const MAX_FLAT_PARAMS: usize = 16;
const MAX_FLAT_RESULTS: usize = 1;

// WIT's keywords, which a name escapes with `%`.
const KEYWORDS = new Set<string>([
  "use",
  "type",
  "func",
  "u8",
  "u16",
  "u32",
  "u64",
  "s8",
  "s16",
  "s32",
  "s64",
  "f32",
  "f64",
  "char",
  "bool",
  "string",
  "record",
  "resource",
  "own",
  "borrow",
  "flags",
  "variant",
  "enum",
  "option",
  "result",
  "future",
  "stream",
  "list",
  "tuple",
  "as",
  "from",
  "static",
  "interface",
  "import",
  "export",
  "world",
  "package",
  "constructor",
  "include",
  "with",
  "async",
  "error-context",
]);

// A WIT package, `namespace:name`, with an optional `@major.minor.patch`.
const PACKAGE =
  /^[a-z][a-z0-9]*(-[a-z][a-z0-9]*)*:[a-z][a-z0-9]*(-[a-z][a-z0-9]*)*(@[0-9]+\.[0-9]+\.[0-9]+)?$/;

// `@component.export` or `@component.import`, called or not, as "export" or "import".
export function componentMark(d: Ref<Expr>): string | undefined {
  const m: Ref<Expr> = d.kind === "call" ? d.callee : d;
  if (m.kind !== "member" || (m.name !== "export" && m.name !== "import"))
    return undefined;
  const object: Ref<Expr> = m.object;
  return object.kind === "ident" && object.name === "component"
    ? m.name
    : undefined;
}

// The package `@component.import("ns:pkg")` names, or "" for the file's own when it names none.
/** @throws {CompileError} */
export function importPackage(d: Ref<Expr>): string {
  if (d.kind !== "call") return "";
  if (d.args.length === 1) {
    const a: Ref<Expr> = d.args[0]!;
    if (a.kind === "string" && PACKAGE.test(a.value)) return a.value;
  }
  throw catalogued("E1104", "component.importPackage", [], d.start, d.end);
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
  if (wit === undefined)
    throw catalogued("E1003", "component.noWitName", [name], at.start, at.end);
  return wit!;
}

const isRef = (t: Ref<TypeNode>, name: string) =>
  t.kind === "ref" && t.args.length === 0 && t.name === name;

/** @throws {CompileError} */
function witOf(t: Ref<TypeNode>, decls: Ref<Decls>, path: Ref<string[]>): Wit {
  if (t.kind === "ref") {
    if (t.args.length === 0 && PRIMS.has(t.name))
      return { kind: "prim", name: t.name };
    if (t.args.length === 0 && t.name === "string") return { kind: "string" };
    if (t.args.length === 1 && t.name === "Array")
      return { kind: "list", of: witOf(t.args[0]!, decls, path) };
    if (t.args.length === 1 && t.name === "Option")
      return { kind: "option", of: witOf(t.args[0]!, decls, path) };
    if (t.args.length === 0) {
      const d = decls.get(t.name);
      if (d !== undefined) return namedOf(d, decls, path);
    }
  }
  if (t.kind === "array")
    return { kind: "list", of: witOf(t.element, decls, path) };
  if (t.kind === "union") {
    let rest: TypeNode[] = [];
    for (const u of t.types)
      if (!isRef(u, "undefined") && !isRef(u, "null")) rest.push(u.clone());
    if (rest.length === 1 && t.types.length > rest.length)
      return { kind: "option", of: witOf(rest[0]!, decls, path) };
  }
  if (t.kind === "ref")
    throw catalogued("E1003", "component.cantPass", [t.name], t.start, t.end);
  throw catalogued("E1003", "component.cantPassType", [], t.start, t.end);
}

// A declaration a component's type names: an object type alias or an interface of fields is a
// record, a union of string literals or an enum of bare cases is an enum, an enum whose cases hold
// a value is a variant, and any other alias is what it stands for.
/** @throws {CompileError} */
function namedOf(d: Ref<Stmt>, decls: Ref<Decls>, path: Ref<string[]>): Wit {
  if (d.kind !== "typeAlias" && d.kind !== "interface" && d.kind !== "enum")
    throw catalogued("E1003", "component.declaredTypes", [], d.start, d.end);
  const name = d.name;
  if (path.includes(name))
    throw catalogued("E1003", "component.holdsItself", [name], d.start, d.end);
  let inner: string[] = [...path];
  inner.push(name);
  if (d.kind === "enum") {
    let cases: Case[] = [];
    let holds = false;
    for (const m of d.members) {
      let payload: Wit[] = [];
      if (m.payload !== undefined) {
        if (m.payload!.length !== 1)
          throw catalogued(
            "E1003",
            "component.caseHoldsOne",
            [m.name],
            m.start,
            m.end,
          );
        payload.push(witOf(m.payload![0]!, decls, inner));
        holds = true;
      }
      cases.push({ name: m.name, wit: named(m.name, m), payload });
    }
    if (cases.length === 0)
      throw catalogued("E1003", "component.noCases", [name], d.start, d.end);
    const wit = named(name, d);
    return holds
      ? { kind: "variant", name, wit, cases }
      : { kind: "enum", name, wit, cases, literal: false };
  }
  if (d.typeParams.length > 0)
    throw catalogued("E1003", "component.generic", [name], d.start, d.end);
  if (d.kind === "interface") {
    if (d.extends.length > 0)
      throw catalogued(
        "E1003",
        "component.recordExtends",
        [name],
        d.start,
        d.end,
      );
    return recordOf(name, d.members, decls, inner, d);
  }
  const t: Ref<TypeNode> = d.type;
  if (t.kind === "object") return recordOf(name, t.members, decls, inner, d);
  if (
    t.kind === "union" &&
    t.types.every((u) => u.kind === "literal" && u.value.kind === "string")
  ) {
    let cases: Case[] = [];
    for (const u of t.types)
      if (u.kind === "literal" && u.value.kind === "string")
        cases.push({
          name: u.value.value,
          wit: named(u.value.value, u),
          payload: [],
        });
    return { kind: "enum", name, wit: named(name, d), cases, literal: true };
  }
  return witOf(t, decls, inner);
}

/** @throws {CompileError} */
function recordOf(
  name: string,
  members: Ref<TypeMember[]>,
  decls: Ref<Decls>,
  path: Ref<string[]>,
  at: Ref<Span>,
): Wit {
  let fields: Field[] = [];
  for (const m of members) {
    if (
      m.kind !== "property" ||
      typeof m.name !== "string" ||
      m.optional ||
      m.type === undefined
    )
      throw catalogued(
        "E1003",
        "component.recordFields",
        [name],
        m.start,
        m.end,
      );
    fields.push({
      name: m.name,
      wit: named(m.name, m),
      type: witOf(m.type!, decls, path),
    });
  }
  if (fields.length === 0)
    throw catalogued("E1003", "component.noFields", [name], at.start, at.end);
  return { kind: "record", name, wit: named(name, at), fields };
}

/** @throws {CompileError} */
function functionOf(m: Ref<TypeMember>, decls: Ref<Decls>): Fn {
  if (
    m.kind !== "method" ||
    typeof m.name !== "string" ||
    m.optional ||
    m.typeParams.length > 0 ||
    m.static === true ||
    m.returns === undefined
  )
    throw catalogued("E1003", "component.methodForm", [], m.start, m.end);
  let params: Field[] = [];
  for (const p of m.params) {
    if (
      p.pattern.kind !== "ident" ||
      p.type === undefined ||
      p.rest ||
      p.optional ||
      p.default !== undefined
    )
      throw catalogued("E1003", "component.methodForm", [], p.start, p.end);
    params.push({
      name: p.pattern.name,
      wit: named(p.pattern.name, p),
      type: witOf(p.type!, decls, []),
    });
  }
  const returns: Wit[] = isRef(m.returns!, "void")
    ? []
    : [witOf(m.returns!, decls, [])];
  const throws: Wit[] =
    m.throws === undefined ? [] : [witOf(m.throws!, decls, [])];
  return { name: m.name, wit: named(m.name, m), params, returns, throws };
}

// An interface's functions as a component passes them, in the package `pkg`.
/** @throws {CompileError} */
function interfaceOf(d: Ref<Stmt>, decls: Ref<Decls>, pkg: string): Iface {
  if (d.kind !== "interface")
    throw catalogued("E1104", "component.importInterface", [], d.start, d.end);
  if (d.typeParams.length > 0 || d.extends.length > 0)
    throw catalogued(
      "E1003",
      "component.interfaceGeneric",
      [d.name],
      d.start,
      d.end,
    );
  let fns: Fn[] = [];
  for (const m of d.members) fns.push(functionOf(m, decls));
  return { name: d.name, wit: named(d.name, d), pkg, fns };
}

// A top-level statement's declaration: an export's or an ambient declaration's body, or itself.
function declOf(s: Ref<Stmt>): Ref<Stmt> {
  if (s.kind === "export") return s.body;
  if (s.kind === "declare") return s.body;
  return s;
}

function marked(
  decorators: Ref<Expr[] | undefined>,
  mark: string,
): Ref<Expr> | undefined {
  if (decorators === undefined) return undefined;
  for (const x of decorators) if (componentMark(x) === mark) return x;
  return undefined;
}

// The file's type aliases, enums and interfaces other than imported ones, by name.
function declsOf(program: Ref<Stmt[]>): Decls {
  let decls = new Map<string, Stmt>();
  for (const s of program) {
    const d = declOf(s);
    if (d.kind === "typeAlias" || d.kind === "enum")
      decls.set(d.name, d.clone());
    if (d.kind === "interface" && marked(d.decorators, "import") === undefined)
      decls.set(d.name, d.clone());
  }
  return decls;
}

// The size and alignment of a value laid out in memory, the canonical ABI's.
type Layout = { size: usize; align: usize };

const alignTo = (n: usize, a: usize): usize =>
  n % a === 0 ? n : n + a - (n % a);
const discSize = (cases: usize): usize =>
  cases <= 256 ? 1 : cases <= 65536 ? 2 : 4;
const discType = (cases: usize) =>
  cases <= 256 ? "u8" : cases <= 65536 ? "u16" : "u32";

function primSize(name: string): usize {
  if (name === "i8" || name === "u8" || name === "boolean") return 1;
  if (name === "i16" || name === "u16") return 2;
  if (name === "i32" || name === "u32" || name === "f32") return 4;
  return 8;
}

// A variant's, enum's, option's or result's cases, each the type it holds or none.
function casesOf(t: Ref<Wit>): Wit[][] {
  if (t.kind === "option") return [[], [t.of.clone()]];
  if (t.kind === "result") return [t.ok.clone(), [t.err.clone()]];
  let out: Wit[][] = [];
  if (t.kind === "enum" || t.kind === "variant")
    for (const c of t.cases) out.push(c.payload.clone());
  return out;
}

function fieldTypes(t: Ref<Wit>): Wit[] {
  let out: Wit[] = [];
  if (t.kind === "record") for (const f of t.fields) out.push(f.type.clone());
  return out;
}

// Where each of `types` sits laid out one after another, as a record's fields are, and the whole.
function offsetsOf(types: Ref<Wit[]>): {
  offsets: usize[];
  size: usize;
  align: usize;
} {
  let offsets: usize[] = [];
  let at: usize = 0;
  let align: usize = 1;
  for (const t of types) {
    const l = layoutOf(t);
    at = alignTo(at, l.align);
    offsets.push(at);
    at += l.size;
    if (l.align > align) align = l.align;
  }
  return { offsets, size: alignTo(at, align), align };
}

// Where a variant-like value's case value sits, past its discriminant.
function payloadOffset(t: Ref<Wit>): usize {
  const cases = casesOf(t);
  let align: usize = 1;
  for (const p of cases)
    for (const x of p) if (layoutOf(x).align > align) align = layoutOf(x).align;
  return alignTo(discSize(cases.length), align);
}

function layoutOf(t: Ref<Wit>): Layout {
  if (t.kind === "prim")
    return { size: primSize(t.name), align: primSize(t.name) };
  if (t.kind === "string" || t.kind === "list") return { size: 8, align: 4 };
  if (t.kind === "record") {
    const o = offsetsOf(fieldTypes(t));
    return { size: o.size, align: o.align };
  }
  const cases = casesOf(t);
  let align = discSize(cases.length);
  let size: usize = 0;
  for (const p of cases) {
    for (const x of p) {
      const l = layoutOf(x);
      if (l.align > align) align = l.align;
      if (l.size > size) size = l.size;
    }
  }
  return { size: alignTo(payloadOffset(t) + size, align), align };
}

const joined = (a: string, b: string) =>
  a === b
    ? a
    : (a === "i32" || a === "f32") && (b === "i32" || b === "f32")
      ? "i32"
      : "i64";

// The core types a value passes as when flat: "i32", "i64", "f32" or "f64".
function flatOf(t: Ref<Wit>): string[] {
  if (t.kind === "prim")
    return t.name === "i64" || t.name === "u64"
      ? ["i64"]
      : t.name === "f32" || t.name === "f64"
        ? [t.name]
        : ["i32"];
  if (t.kind === "string" || t.kind === "list") return ["i32", "i32"];
  if (t.kind === "record") {
    let out: string[] = [];
    for (const f of t.fields) for (const c of flatOf(f.type)) out.push(c);
    return out;
  }
  let out: string[] = ["i32"];
  for (const p of casesOf(t)) {
    for (const x of p) {
      const f = flatOf(x);
      for (let i: usize = 0; i < f.length; i++) {
        if (i + 1 < out.length) out[i + 1] = joined(out[i + 1]!, f[i]!);
        else out.push(f[i]!);
      }
    }
  }
  return out;
}

// A function's parameters as the record of them the canonical ABI lays out, and its result.
function tupleOf(f: Ref<Fn>): Wit {
  return { kind: "record", name: "", wit: "", fields: f.params.clone() };
}

function resultOf(f: Ref<Fn>): Wit[] {
  if (f.throws.length > 0)
    return [
      { kind: "result", ok: f.returns.clone(), err: f.throws[0]!.clone() },
    ];
  return f.returns.clone();
}

function witType(t: Ref<Wit>): string {
  if (t.kind === "prim") return PRIMS.get(t.name)!;
  if (t.kind === "string") return "string";
  if (t.kind === "list") return `list<${witType(t.of)}>`;
  if (t.kind === "option") return `option<${witType(t.of)}>`;
  if (t.kind === "result")
    return `result<${t.ok.length === 0 ? "_" : witType(t.ok[0]!)}, ${witType(t.err)}>`;
  return spelled(t.wit);
}

function nameOf(t: Ref<Wit>): string {
  if (t.kind === "record" || t.kind === "enum" || t.kind === "variant")
    return t.name;
  return "";
}

// The named types `t` holds, itself included, each once in `out`, what one holds before it.
function namedIn(t: Ref<Wit>, out: Mut<Wit[]>): void {
  if (t.kind === "list" || t.kind === "option") namedIn(t.of, out);
  if (t.kind === "result") {
    for (const x of t.ok) namedIn(x, out);
    namedIn(t.err, out);
  }
  if (t.kind === "record") for (const f of t.fields) namedIn(f.type, out);
  if (t.kind === "variant")
    for (const c of t.cases) for (const x of c.payload) namedIn(x, out);
  const name = nameOf(t);
  if (name === "") return;
  for (const x of out) if (nameOf(x) === name) return;
  out.push(t.clone());
}

function namedOfIface(i: Ref<Iface>): Wit[] {
  let out: Wit[] = [];
  for (const f of i.fns) {
    for (const p of f.params) namedIn(p.type, out);
    for (const x of f.returns) namedIn(x, out);
    for (const x of f.throws) namedIn(x, out);
  }
  return out;
}

function typeLines(t: Ref<Wit>, ind: string): string[] {
  let lines: string[] = [];
  if (t.kind === "record") {
    lines.push(`${ind}record ${spelled(t.wit)} {`);
    for (const f of t.fields)
      lines.push(`${ind}  ${spelled(f.wit)}: ${witType(f.type)},`);
  } else if (t.kind === "enum" || t.kind === "variant") {
    lines.push(`${ind}${t.kind} ${spelled(t.wit)} {`);
    for (const c of t.cases)
      lines.push(
        `${ind}  ${spelled(c.wit)}${c.payload.length === 0 ? "" : `(${witType(c.payload[0]!)})`},`,
      );
  }
  lines.push(`${ind}}`);
  return lines;
}

function interfaceLines(i: Ref<Iface>, ind: string): string[] {
  let lines: string[] = [`${ind}interface ${spelled(i.wit)} {`];
  for (const t of namedOfIface(i))
    for (const l of typeLines(t, `${ind}  `)) lines.push(l);
  for (const f of i.fns) {
    const params = f.params
      .map((p) => `${spelled(p.wit)}: ${witType(p.type)}`)
      .join(", ");
    const result = resultOf(f);
    lines.push(
      `${ind}  ${spelled(f.wit)}: func(${params})${result.length === 0 ? "" : ` -> ${witType(result[0]!)}`};`,
    );
  }
  lines.push(`${ind}}`);
  return lines;
}

// The name a core module imports an interface's functions from, and its world names it by: the
// interface alone in the file's own package, else qualified by its package and version.
function moduleOf(own: string, i: Ref<Iface>): string {
  if (i.pkg === "") return `fish:${own}/${i.wit}`;
  const at = i.pkg.indexOf("@");
  return at < 0
    ? `${i.pkg}/${i.wit}`
    : `${i.pkg.slice(0, at)}/${i.wit}${i.pkg.slice(at)}`;
}

// The WIT: the package, each of its interfaces, the world importing and exporting them, and each
// other package an import belongs to, nested.
function witOfComponent(
  pkg: string,
  world: string,
  exports: Ref<Exported[]>,
  imports: Ref<Iface[]>,
): string {
  let lines: string[] = [`package fish:${pkg};`, ""];
  let own: Iface[] = [];
  for (const i of imports) if (i.pkg === "") own.push(i.clone());
  for (const e of exports) own.push(e.iface.clone());
  for (const i of own) {
    for (const l of interfaceLines(i, "")) lines.push(l);
    lines.push("");
  }
  lines.push(`world ${spelled(world)} {`);
  for (const i of imports)
    lines.push(`  import ${i.pkg === "" ? spelled(i.wit) : moduleOf(pkg, i)};`);
  for (const e of exports) lines.push(`  export ${spelled(e.iface.wit)};`);
  lines.push("}");
  let packages: string[] = [];
  for (const i of imports)
    if (i.pkg !== "" && !packages.includes(i.pkg)) packages.push(i.pkg);
  for (const p of packages) {
    lines.push("");
    lines.push(`package ${p} {`);
    for (const i of imports)
      if (i.pkg === p) for (const l of interfaceLines(i, "  ")) lines.push(l);
    lines.push("}");
  }
  lines.push("");
  return lines.join("\n");
}

// How Fish spells a value's type.
function fishType(t: Ref<Wit>): string {
  if (t.kind === "prim") return t.name;
  if (t.kind === "string") return "string";
  if (t.kind === "list")
    return t.of.kind === "option"
      ? `(${fishType(t.of)})[]`
      : `${fishType(t.of)}[]`;
  if (t.kind === "option") return `${fishType(t.of)} | undefined`;
  return nameOf(t);
}

const place = (at: string) => (at.includes(" ") ? `(${at})` : at);
const read = (type: string, at: string) =>
  `unsafe { (${place(at)} as Ptr<${type}>).read() }`;
const write = (type: string, at: string, v: string) =>
  `unsafe { (${place(at)} as MutPtr<${type}>).write(${v}) };`;
const past = (at: string, off: usize) => (off === 0 ? at : `${at} + ${off}`);

// What Fish declares of the glue: memory it allocates for the other side, released past a mark,
// and memory the other side allocated, freed once read.
const FISH_DECLARED = `declare function fishwit_alloc(size: u32, align: u32): u32;
declare function fishwit_mark(): u32;
declare function fishwit_release(mark: u32): void;
declare function fishwit_free(p: u32): void;
`;

// The Fish functions reading each type from memory and writing it there, made once per type,
// named from `prefix`. A read frees the strings and lists it reads, which the other side gave.
class FishGen {
  prefix: string;
  out: string[] = [];
  made: Map<string, string> = new Map<string, string>();
  count: usize = 0;

  constructor(prefix: string) {
    this.prefix = prefix;
  }

  // The function reading a `t` at an address, `(a: usize): T`.
  lift(this: Mut<this>, t: Ref<Wit>): string {
    const key = `lift ${fishType(t)}`;
    const had = this.made.get(key);
    if (had !== undefined) return had;
    const name = `${this.prefix}lift_${this.count}`;
    this.count += 1;
    this.made.set(key, name);
    const single =
      (t.kind === "enum" || t.kind === "variant") &&
      t.cases.length === 1 &&
      t.cases[0]!.payload.length === 0;
    const body = this.liftBody(t);
    this.out.push(
      `function ${name}(${single ? "_a" : "a"}: usize): ${fishType(t)} {\n${body.join("\n")}\n}\n`,
    );
    return name;
  }

  // The function writing a `t` to an address, `(v: T, a: usize): void`, `v` lent unless a number
  // or boolean.
  lower(this: Mut<this>, t: Ref<Wit>): string {
    const key = `lower ${fishType(t)}`;
    const had = this.made.get(key);
    if (had !== undefined) return had;
    const name = `${this.prefix}lower_${this.count}`;
    this.count += 1;
    this.made.set(key, name);
    const single = t.kind === "enum" && t.cases.length === 1;
    const body = this.lowerBody(t);
    const v =
      t.kind === "prim"
        ? `v: ${t.name}`
        : `${single ? "_v" : "v"}: Ref<${fishType(t)}>`;
    this.out.push(
      `function ${name}(${v}, a: usize): void {\n${body.join("\n")}\n}\n`,
    );
    return name;
  }

  liftBody(this: Mut<this>, t: Ref<Wit>): string[] {
    if (t.kind === "prim")
      return [
        t.name === "boolean"
          ? `  return ${read("u8", "a")} !== 0;`
          : `  return ${read(t.name, "a")};`,
      ];
    const span = [
      `  const p = ${read("u32", "a")} as usize;`,
      `  const n = ${read("u32", "a + 4")} as usize;`,
    ];
    if (t.kind === "string") {
      return [
        ...span,
        "  let bytes: u8[] = [];",
        `  for (let i: usize = 0; i < n; i++) bytes.push(${read("u8", "p + i")});`,
        "  if (n > 0) unsafe { fishwit_free(p as u32) };",
        "  return new TextDecoder().decode(bytes);",
      ];
    }
    if (t.kind === "list") {
      const each = this.lift(t.of);
      const size = layoutOf(t.of).size;
      return [
        ...span,
        `  let out: ${fishType(t)} = [];`,
        `  for (let i: usize = 0; i < n; i++) out.push(${each}(p + i * ${size}));`,
        "  if (n > 0) unsafe { fishwit_free(p as u32) };",
        "  return out;",
      ];
    }
    if (t.kind === "option") {
      const each = this.lift(t.of);
      return [
        `  if (${read("u8", "a")} === 0) return undefined;`,
        `  return ${each}(${past("a", payloadOffset(t))});`,
      ];
    }
    if (t.kind === "record") {
      const o = offsetsOf(fieldTypes(t));
      let fields: string[] = [];
      for (let i: usize = 0; i < t.fields.length; i++) {
        const f: Ref<Field> = t.fields[i]!;
        fields.push(
          `${f.name}: ${this.lift(f.type)}(${past("a", o.offsets[i]!)})`,
        );
      }
      return [`  return { ${fields.join(", ")} };`];
    }
    if (t.kind === "enum" || t.kind === "variant") {
      const off = payloadOffset(t);
      let lines: string[] = [];
      if (t.cases.length > 1)
        lines.push(`  const d = ${read(discType(t.cases.length), "a")};`);
      for (let k: usize = 0; k < t.cases.length; k++) {
        const c: Ref<Case> = t.cases[k]!;
        let value =
          t.kind === "enum" && t.literal
            ? JSON.stringify(c.name)
            : `${t.name}.${c.name}`;
        if (c.payload.length > 0)
          value = `${value}(${this.lift(c.payload[0]!)}(${past("a", off)}))`;
        lines.push(
          k + 1 === t.cases.length
            ? `  return ${value};`
            : `  if (d === ${k}) return ${value};`,
        );
      }
      return lines;
    }
    return [];
  }

  lowerBody(this: Mut<this>, t: Ref<Wit>): string[] {
    if (t.kind === "prim")
      return t.name === "boolean"
        ? ["  const b: u8 = v ? 1 : 0;", `  ${write("u8", "a", "b")}`]
        : [`  ${write(t.name, "a", "v")}`];
    const span = [
      `  ${write("u32", "a", "p as u32")}`,
      `  ${write("u32", "a + 4", "n as u32")}`,
    ];
    if (t.kind === "string") {
      return [
        "  const b = new TextEncoder().encode(v);",
        "  const n = b.length as usize;",
        "  const p = unsafe { fishwit_alloc(n as u32, 1) } as usize;",
        `  for (let i: usize = 0; i < n; i++) ${write("u8", "p + i", "b[i]!")}`,
        ...span,
      ];
    }
    if (t.kind === "list") {
      const each = this.lower(t.of);
      const l = layoutOf(t.of);
      return [
        "  const n = v.length as usize;",
        `  const p = unsafe { fishwit_alloc((n * ${l.size}) as u32, ${l.align}) } as usize;`,
        `  for (let i: usize = 0; i < n; i++) ${each}(v[i]!, p + i * ${l.size});`,
        ...span,
      ];
    }
    if (t.kind === "option") {
      const each = this.lower(t.of);
      return [
        "  if (v === undefined) {",
        `    ${write("u8", "a", "0 as u8")}`,
        "  } else {",
        `    ${write("u8", "a", "1 as u8")}`,
        `    ${each}(v, ${past("a", payloadOffset(t))});`,
        "  }",
      ];
    }
    if (t.kind === "record") {
      const o = offsetsOf(fieldTypes(t));
      let lines: string[] = [];
      for (let i: usize = 0; i < t.fields.length; i++) {
        const f: Ref<Field> = t.fields[i]!;
        lines.push(
          `  ${this.lower(f.type)}(v.${f.name}, ${past("a", o.offsets[i]!)});`,
        );
      }
      return lines;
    }
    if (t.kind === "enum") {
      const d = discType(t.cases.length);
      if (t.cases.length === 1) return [`  ${write(d, "a", `0 as ${d}`)}`];
      let lines: string[] = ["  let d: u32 = 0;"];
      for (let k: usize = 1; k < t.cases.length; k++) {
        const c: Ref<Case> = t.cases[k]!;
        lines.push(
          `  if (v === ${t.literal ? JSON.stringify(c.name) : `${t.name}.${c.name}`}) d = ${k};`,
        );
      }
      lines.push(`  ${write(d, "a", `d as ${d}`)}`);
      return lines;
    }
    if (t.kind === "variant") {
      const d = discType(t.cases.length);
      const off = payloadOffset(t);
      let lines: string[] = ["  match (v) {"];
      for (let k: usize = 0; k < t.cases.length; k++) {
        const c: Ref<Case> = t.cases[k]!;
        const tag = write(d, "a", `${k} as ${d}`);
        if (c.payload.length === 0)
          lines.push(`    case ${c.name} => { ${tag} },`);
        else
          lines.push(
            `    case ${c.name}(x) => { ${tag} ${this.lower(c.payload[0]!)}(x, ${past("a", off)}); },`,
          );
      }
      lines.push("  };");
      return lines;
    }
    return [];
  }
}

// The Fish an imported interface becomes: a class of its name whose static methods write their
// arguments to memory, call the C function the component's glue defines over the core module's
// import, and read its result back, freeing what they wrote. `file` is the interface's file,
// whose declarations its types name.
/** @throws {CompileError} */
export function importSource(d: Ref<Stmt>, file: Ref<Stmt[]>): string {
  const iface = interfaceOf(d, declsOf(file), "");
  let g = new FishGen(`fishwit_${iface.name}_`);
  let declared: string[] = [FISH_DECLARED];
  let methods: string[] = [];
  for (const f of iface.fns) {
    const symbol = `fishwit_import_${iface.name}_${f.name}`;
    declared.push(`declare function ${symbol}(at: u32): u32;`);
    let given: string[] = [];
    let body: string[] = ["    const m = unsafe { fishwit_mark() };"];
    let arg = "0";
    if (f.params.length > 0) {
      const tuple = tupleOf(f);
      const l = layoutOf(tuple);
      const o = offsetsOf(fieldTypes(tuple));
      body.push(
        `    const at = unsafe { fishwit_alloc(${l.size}, ${l.align}) } as usize;`,
      );
      for (let i: usize = 0; i < f.params.length; i++) {
        const p: Ref<Field> = f.params[i]!;
        given.push(`a${i}: ${fishType(p.type)}`);
        body.push(
          `    ${g.lower(p.type)}(a${i}, ${past("at", o.offsets[i]!)});`,
        );
      }
      arg = "at as u32";
    }
    const release = "    unsafe { fishwit_release(m) };";
    const result = resultOf(f);
    if (result.length === 0)
      add(body, [`    unsafe { ${symbol}(${arg}) };`, release]);
    else {
      body.push(`    const r = unsafe { ${symbol}(${arg}) } as usize;`);
      const r: Ref<Wit> = result[0]!;
      if (r.kind === "result") {
        const off = payloadOffset(r);
        add(body, [
          `    if (${read("u8", "r")} !== 0) {`,
          `      const e = ${g.lift(r.err)}(${past("r", off)});`,
          `  ${release}`,
          "      throw e;",
          "    }",
        ]);
        if (r.ok.length > 0)
          add(body, [
            `    const out = ${g.lift(r.ok[0]!)}(${past("r", off)});`,
            release,
            "    return out;",
          ]);
        else body.push(release);
      } else
        add(body, [
          `    const out = ${g.lift(r)}(r);`,
          release,
          "    return out;",
        ]);
    }
    const returns = f.returns.length === 0 ? "void" : fishType(f.returns[0]!);
    const throws =
      f.throws.length === 0 ? "" : ` throws ${fishType(f.throws[0]!)}`;
    methods.push(
      `  static ${f.name}(${given.join(", ")}): ${returns}${throws} {\n${body.join("\n")}\n  }\n`,
    );
  }
  return `${declared.join("\n")}\n${g.out.join("\n")}\nclass ${iface.name} {\n${methods.join("")}}\n`;
}

// The classes the file exports, with the interface each implements, and the interfaces it imports.
/** @throws {CompileError} */
function surfaceOf(program: Ref<Stmt[]>): {
  exports: Exported[];
  imports: Iface[];
} {
  const decls = declsOf(program);
  let shared = new Set<string>();
  for (const s of program) {
    const d = declOf(s);
    if (
      s.kind === "export" &&
      (d.kind === "typeAlias" || d.kind === "enum" || d.kind === "interface")
    )
      shared.add(d.name);
  }
  let exports: Exported[] = [];
  let imports: Iface[] = [];
  for (const s of program) {
    const d = declOf(s);
    if (d.kind === "function" && d.name === "main")
      throw catalogued("E1104", "component.noMain", [], d.start, d.end);
    if (d.kind === "interface") {
      const mark = marked(d.decorators, "import");
      if (mark !== undefined)
        imports.push(interfaceOf(d, decls, importPackage(mark!)));
    }
    if (d.kind !== "class") continue;
    const at = marked(d.decorators, "export");
    if (at === undefined) continue;
    const cls = d.name ?? "";
    if (d.typeParams.length > 0 || d.abstract)
      throw catalogued(
        "E1104",
        "component.exportGeneric",
        [cls],
        d.start,
        d.end,
      );
    for (const m of d.members) {
      if (m.kind === "constructor" && m.params.length > 0)
        throw catalogued(
          "E1104",
          "component.exportConstructor",
          [cls],
          m.start,
          m.end,
        );
    }
    let any = false;
    for (const t of d.implements) {
      if (t.kind !== "ref" || t.args.length > 0) continue;
      const i = decls.get(t.name);
      if (i === undefined || i.kind !== "interface") continue;
      if (exports.some((e) => e.iface.name === t.name))
        throw catalogued(
          "E1104",
          "component.exportedTwice",
          [t.name],
          t.start,
          t.end,
        );
      const iface = interfaceOf(i, decls, "");
      for (const n of namedOfIface(iface)) {
        const name = nameOf(n);
        const decl = decls.get(name);
        if (!shared.has(name) && decl !== undefined)
          throw catalogued(
            "E1104",
            "component.exportShared",
            [name, t.name],
            decl.start,
            decl.end,
          );
      }
      exports.push({ cls, iface });
      any = true;
    }
    if (!any)
      throw catalogued(
        "E1104",
        "component.implementsNone",
        [cls],
        at!.start,
        at!.end,
      );
  }
  return { exports, imports };
}

// The generated entry: the exported classes and the types they pass imported from the file, and a
// function per exported interface function, `fishwit_export_<class>_<function>` by their places,
// reading its arguments from memory and writing its result there, which the glue passes on.
function entryOf(specifier: string, exports: Ref<Exported[]>): string {
  let names: string[] = [];
  for (const e of exports) if (!names.includes(e.cls)) names.push(e.cls);
  for (const e of exports)
    for (const t of namedOfIface(e.iface))
      if (!names.includes(nameOf(t))) names.push(nameOf(t));
  let g = new FishGen("fishwit_");
  let wrappers: string[] = [];
  for (let k: usize = 0; k < exports.length; k++) {
    const e: Ref<Exported> = exports[k]!;
    for (let j: usize = 0; j < e.iface.fns.length; j++) {
      const f: Ref<Fn> = e.iface.fns[j]!;
      let lines: string[] = [
        `export function fishwit_export_${k}_${j}(${f.params.length === 0 ? "_at" : "at"}: u32): u32 {`,
      ];
      let args: string[] = [];
      if (f.params.length > 0) {
        const o = offsetsOf(fieldTypes(tupleOf(f)));
        lines.push("  const a = at as usize;");
        for (let i: usize = 0; i < f.params.length; i++) {
          lines.push(
            `  const p${i} = ${g.lift(f.params[i]!.type)}(${past("a", o.offsets[i]!)});`,
          );
          args.push(`p${i}`);
        }
      }
      const call = `new ${e.cls}().${f.name}(${args.join(", ")})`;
      const result = resultOf(f);
      if (result.length === 0) add(lines, [`  ${call};`, "  return 0;"]);
      else {
        const r: Ref<Wit> = result[0]!;
        const l = layoutOf(r);
        lines.push(
          `  const out = unsafe { fishwit_alloc(${l.size}, ${l.align}) } as usize;`,
        );
        if (r.kind === "result") {
          const off = payloadOffset(r);
          lines.push("  try {");
          if (r.ok.length > 0)
            add(lines, [
              `    const r = ${call};`,
              `    ${write("u8", "out", "0 as u8")}`,
              `    ${g.lower(r.ok[0]!)}(r, ${past("out", off)});`,
            ]);
          else
            add(lines, [
              `    ${call};`,
              `    ${write("u8", "out", "0 as u8")}`,
            ]);
          add(lines, [
            "  } catch (e) {",
            `    ${write("u8", "out", "1 as u8")}`,
            `    ${g.lower(r.err)}(e, ${past("out", off)});`,
            "  }",
          ]);
        } else add(lines, [`  const r = ${call};`, `  ${g.lower(r)}(r, out);`]);
        lines.push("  return out as u32;");
      }
      lines.push("}\n");
      wrappers.push(lines.join("\n"));
    }
  }
  return `import { ${names.join(", ")} } from ${JSON.stringify(specifier)};\n\n${FISH_DECLARED}\n${g.out.join("\n")}\n${wrappers.join("\n")}`;
}

// Fish canonical ABI glue: arena allocation for host-visible buffers, bitcast helpers, and
// flat-value marshaling. Compiled through Fish's --lib C-ABI pipeline.
const GLUE = String.raw`declare function malloc(size: usize): MutPtr<u8>;
declare function realloc(p: MutPtr<u8>, size: usize): MutPtr<u8>;
declare function free(p: MutPtr<u8>): void;
declare function abort(): void;

const _fishwit_held = new Atomic<usize>(0);
const _fishwit_count = new Atomic<u32>(0);
const _fishwit_room = new Atomic<u32>(0);

export function fishwit_alloc(size: u32, align: u32): u32 {
  if (size === 0) return align;
  const p = unsafe { malloc(size as usize) };
  if (unsafe { (p as usize) === 0 }) {
    unsafe { abort() };
    return 0;
  }
  const count = _fishwit_count.load();
  const room = _fishwit_room.load();
  let held = unsafe { _fishwit_held.load() as MutPtr<usize> };
  if (count === room) {
    if (room >= 0x10000000) {
      unsafe {
        free(p);
        abort();
      }
      return 0;
    }
    const nextRoom: u32 = room === 0 ? 16 : room * 2;
    const nextHeld = unsafe {
      realloc(held as MutPtr<u8>, (nextRoom as usize) * 8) as MutPtr<usize>
    };
    if (unsafe { (nextHeld as usize) === 0 }) {
      unsafe {
        free(p);
        abort();
      }
      return 0;
    }
    held = nextHeld;
    _fishwit_held.store(unsafe { held as usize });
    _fishwit_room.store(nextRoom);
  }
  unsafe { held.offset(count as i64).write(p as usize) };
  _fishwit_count.store(count + 1);
  return unsafe { p as usize } as u32;
}

export function fishwit_mark(): u32 {
  return _fishwit_count.load();
}

export function fishwit_release(mark: u32): void {
  let count = _fishwit_count.load();
  const held = unsafe { _fishwit_held.load() as MutPtr<usize> };
  while (count > mark) {
    count -= 1;
    const addr = unsafe { held.offset(count as i64).read() };
    if (addr !== 0) unsafe { free(addr as MutPtr<u8>) };
  }
  _fishwit_count.store(count);
}

export function fishwit_free(p: u32): void {
  if (p !== 0) unsafe { free((p as usize) as MutPtr<u8>) };
}

export function fishwit_cabi_realloc(
  old: MutPtr<u8>,
  _oldSize: usize,
  align: usize,
  size: usize,
): MutPtr<u8> {
  if (size === 0) return unsafe { align as MutPtr<u8> };
  return unsafe { realloc(old, size) };
}

function fishwit_f32(b: u32): f32 {
  return unsafe { (ptrOf(b) as Ptr<f32>).read() };
}

function fishwit_f64(b: u64): f64 {
  return unsafe { (ptrOf(b) as Ptr<f64>).read() };
}

function fishwit_bits32(f: f32): u64 {
  return unsafe { (ptrOf(f) as Ptr<u32>).read() } as u64;
}

function fishwit_bits64(f: f64): u64 {
  return unsafe { (ptrOf(f) as Ptr<u64>).read() };
}
`;

const CORE_C = new Map<string, string>([
  ["i32", "int32_t"],
  ["i64", "int64_t"],
  ["f32", "float"],
  ["f64", "double"],
]);
const coreC = (ct: string) => CORE_C.get(ct)!;

// A flat core value into its slot's bits, and a slot's bits back to a core value.
function pack(ct: string, e: string): string {
  if (ct === "i32") return `(${e} as u32) as u64`;
  if (ct === "i64") return `${e} as u64`;
  return ct === "f32" ? `fishwit_bits32(${e})` : `fishwit_bits64(${e})`;
}

function unpack(ct: string, e: string): string {
  if (ct === "i32") return `(${e} as u32) as i32`;
  if (ct === "i64") return `${e} as i64`;
  return ct === "f32" ? `fishwit_f32(${e} as u32)` : `fishwit_f64(${e})`;
}

const memFish = (name: string) => (name === "boolean" ? "u8" : name);
const signed = (name: string) =>
  name === "i8" || name === "i16" || name === "i32";
const fAt = (base: string, off: usize) =>
  off === 0 ? base : `unsafe { ${base}.offset(${off}) }`;

// Fish writing a `t` to memory at `base` from the flat slots `s[k]` on.
function fStore(
  t: Ref<Wit>,
  base: string,
  s: string,
  k: usize,
  ind: string,
  out: Mut<string[]>,
): void {
  const slot = `${s}[${k}]!`;
  if (t.kind === "prim") {
    if (t.name === "boolean")
      out.push(
        `${ind}unsafe { (${base} as MutPtr<u8>).write((${slot} as u32) !== 0 ? (1 as u8) : (0 as u8)) };`,
      );
    else if (t.name === "f32")
      out.push(
        `${ind}unsafe { (${base} as MutPtr<f32>).write(fishwit_f32(${slot} as u32)) };`,
      );
    else if (t.name === "f64")
      out.push(
        `${ind}unsafe { (${base} as MutPtr<f64>).write(fishwit_f64(${slot})) };`,
      );
    else if (t.name === "i64" || t.name === "u64")
      out.push(`${ind}unsafe { (${base} as MutPtr<u64>).write(${slot}) };`);
    else {
      const mt = memFish(t.name);
      out.push(
        `${ind}unsafe { (${base} as MutPtr<${mt}>).write((${slot} as u32) as ${mt}) };`,
      );
    }
    return;
  }
  if (t.kind === "string" || t.kind === "list") {
    add(out, [
      `${ind}unsafe { (${base} as MutPtr<u32>).write(${slot} as u32) };`,
      `${ind}unsafe { (${fAt(base, 4)} as MutPtr<u32>).write(${s}[${k + 1}]! as u32) };`,
    ]);
    return;
  }
  if (t.kind === "record") {
    const o = offsetsOf(fieldTypes(t));
    let next = k;
    for (let i: usize = 0; i < t.fields.length; i++) {
      const f: Ref<Wit> = t.fields[i]!.type;
      fStore(f, fAt(base, o.offsets[i]!), s, next, ind, out);
      next += flatOf(f).length;
    }
    return;
  }
  const cases = casesOf(t);
  const d = discType(cases.length);
  out.push(
    `${ind}unsafe { (${base} as MutPtr<${d}>).write((${slot} as u32) as ${d}) };`,
  );
  if (!cases.some((p) => p.length > 0)) return;
  const off = payloadOffset(t);
  out.push(`${ind}switch (${slot} as u32) {`);
  for (let i: usize = 0; i < cases.length; i++) {
    if (cases[i]!.length === 0) continue;
    out.push(`${ind}  case ${i}: {`);
    fStore(cases[i]![0]!, fAt(base, off), s, k + 1, `${ind}    `, out);
    out.push(`${ind}    break;`);
    out.push(`${ind}  }`);
  }
  out.push(`${ind}  default: break;`);
  out.push(`${ind}}`);
}

// Fish reading a `t` from memory at `base` into the flat slots `s[k]` on.
function fLoad(
  t: Ref<Wit>,
  base: string,
  s: string,
  k: usize,
  ind: string,
  out: Mut<string[]>,
): void {
  const slot = `${s}[${k}]`;
  if (t.kind === "prim") {
    if (t.name === "f32")
      out.push(
        `${ind}${slot} = fishwit_bits32(unsafe { (${base} as Ptr<f32>).read() });`,
      );
    else if (t.name === "f64")
      out.push(
        `${ind}${slot} = fishwit_bits64(unsafe { (${base} as Ptr<f64>).read() });`,
      );
    else if (t.name === "i64" || t.name === "u64")
      out.push(`${ind}${slot} = unsafe { (${base} as Ptr<u64>).read() };`);
    else if (signed(t.name))
      out.push(
        `${ind}${slot} = ((unsafe { (${base} as Ptr<${memFish(t.name)}>).read() } as i32) as u32) as u64;`,
      );
    else
      out.push(
        `${ind}${slot} = (unsafe { (${base} as Ptr<${memFish(t.name)}>).read() } as u32) as u64;`,
      );
    return;
  }
  if (t.kind === "string" || t.kind === "list") {
    add(out, [
      `${ind}${slot} = unsafe { (${base} as Ptr<u32>).read() } as u64;`,
      `${ind}${s}[${k + 1}] = unsafe { (${fAt(base, 4)} as Ptr<u32>).read() } as u64;`,
    ]);
    return;
  }
  if (t.kind === "record") {
    const o = offsetsOf(fieldTypes(t));
    let next = k;
    for (let i: usize = 0; i < t.fields.length; i++) {
      const f: Ref<Wit> = t.fields[i]!.type;
      fLoad(f, fAt(base, o.offsets[i]!), s, next, ind, out);
      next += flatOf(f).length;
    }
    return;
  }
  const cases = casesOf(t);
  const d = discType(cases.length);
  out.push(
    `${ind}${slot} = (unsafe { (${base} as Ptr<${d}>).read() } as u32) as u64;`,
  );
  if (!cases.some((p) => p.length > 0)) return;
  const off = payloadOffset(t);
  out.push(`${ind}switch (${slot}! as u32) {`);
  for (let i: usize = 0; i < cases.length; i++) {
    if (cases[i]!.length === 0) continue;
    out.push(`${ind}  case ${i}: {`);
    fLoad(cases[i]![0]!, fAt(base, off), s, k + 1, `${ind}    `, out);
    out.push(`${ind}    break;`);
    out.push(`${ind}  }`);
  }
  out.push(`${ind}  default: break;`);
  out.push(`${ind}}`);
}

// Each of `lines` pushed onto `to`, in order.
function add(to: Mut<string[]>, lines: string[]): void {
  for (const l of lines) to.push(l);
}

const listed = (l: Ref<string[]>) => (l.length === 0 ? "void" : l.join(", "));

function paramsFlat(f: Ref<Fn>): string[] {
  let out: string[] = [];
  for (const p of f.params) for (const c of flatOf(p.type)) out.push(c);
  return out;
}

function zeroArray(n: usize): string {
  let items: string[] = [];
  for (let i: usize = 0; i < n; i++) items.push("0");
  return `[${items.join(", ")}]`;
}

function importGlue(i: Ref<Iface>): string {
  let out: string[] = [];
  for (const f of i.fns) {
    const symbol = `fishwit_import_${i.name}_${f.name}`;
    const raw = `fishwit_raw_${i.name}_${f.name}`;
    const flat = paramsFlat(f);
    const spill = flat.length > MAX_FLAT_PARAMS;
    const result = resultOf(f);
    const flatR: string[] = result.length === 0 ? [] : flatOf(result[0]!);
    let rawParams: string[] = spill
      ? ["p0: i32"]
      : flat.map((c, idx) => `p${idx}: ${c}`);
    if (flatR.length > MAX_FLAT_RESULTS)
      rawParams.push(`p${rawParams.length}: i32`);
    const rawReturns = flatR.length === 1 ? flatR[0]! : "void";
    out.push(`declare function ${raw}(${rawParams.join(", ")}): ${rawReturns};`);
    let body: string[] = [];
    let args: string[] = [];
    if (f.params.length > 0) {
      if (spill) args.push("at as i32");
      else {
        add(body, [
          "  const p: Ptr<u8> = unsafe { (at as usize) as Ptr<u8> };",
          `  let s: FixedArray<u64, ${flat.length}> = ${zeroArray(flat.length)};`,
        ]);
        fLoad(tupleOf(f), "p", "s", 0, "  ", body);
        for (let n: usize = 0; n < flat.length; n++)
          args.push(unpack(flat[n]!, `s[${n}]!`));
      }
    }
    if (result.length === 0)
      add(body, [`  unsafe { ${raw}(${args.join(", ")}) };`, "  return 0;"]);
    else {
      const l = layoutOf(result[0]!);
      if (flatR.length === 1) {
        add(body, [
          `  let t: FixedArray<u64, 1> = [${pack(flatR[0]!, `unsafe { ${raw}(${args.join(", ")}) }`)}];`,
          `  const outAddr = fishwit_alloc(${l.size}, ${l.align});`,
          "  const out: MutPtr<u8> = unsafe { (outAddr as usize) as MutPtr<u8> };",
        ]);
        fStore(result[0]!, "out", "t", 0, "  ", body);
        body.push("  return outAddr;");
      } else {
        args.push("out as i32");
        add(body, [
          `  const out = fishwit_alloc(${l.size}, ${l.align});`,
          `  unsafe { ${raw}(${args.join(", ")}) };`,
          "  return out;",
        ]);
      }
    }
    const paramName = f.params.length === 0 ? "_at" : "at";
    out.push(`export function ${symbol}(${paramName}: u32): u32 {\n${body.join("\n")}\n}`);
  }
  return out.join("\n\n");
}

function exportGlue(k: usize, e: Ref<Exported>): string {
  let out: string[] = [];
  for (let j: usize = 0; j < e.iface.fns.length; j++) {
    const f: Ref<Fn> = e.iface.fns[j]!;
    const fish = `fishwit_export_${k}_${j}`;
    const flat = paramsFlat(f);
    const spill = flat.length > MAX_FLAT_PARAMS;
    const result = resultOf(f);
    const flatR: string[] = result.length === 0 ? [] : flatOf(result[0]!);
    out.push(`declare function ${fish}(at: u32): u32;`);
    let params: string[] = [];
    let body: string[] = [];
    if (f.params.length === 0) body.push(`  const r = unsafe { ${fish}(0) };`);
    else if (spill) {
      params.push("a0: i32");
      add(body, [
        `  const r = unsafe { ${fish}(a0 as u32) };`,
        "  fishwit_free(a0 as u32);",
      ]);
    } else {
      for (let n: usize = 0; n < flat.length; n++)
        params.push(`a${n}: ${flat[n]!}`);
      let packed: string[] = [];
      for (let n: usize = 0; n < flat.length; n++)
        packed.push(pack(flat[n]!, `a${n}`));
      add(body, [
        `  let s: FixedArray<u64, ${flat.length}> = [${packed.join(", ")}];`,
        `  const at: MutPtr<u8> = unsafe { malloc(${layoutOf(tupleOf(f)).size}) };`,
        "  if (unsafe { (at as usize) === 0 }) unsafe { abort() };",
      ]);
      fStore(tupleOf(f), "at", "s", 0, "  ", body);
      add(body, [
        `  const r = unsafe { ${fish}((at as usize) as u32) };`,
        "  unsafe { free(at) };",
      ]);
    }
    let returns = "void";
    if (flatR.length === 0) add(body, ["  const _unused = r;", "  fishwit_release(0);"]);
    else if (flatR.length === 1) {
      returns = flatR[0]!;
      body.push("  let t: FixedArray<u64, 1> = [0];");
      body.push("  const rp: Ptr<u8> = unsafe { (r as usize) as Ptr<u8> };");
      fLoad(result[0]!, "rp", "t", 0, "  ", body);
      add(body, [
        "  fishwit_release(0);",
        `  return ${unpack(flatR[0]!, "t[0]!")};`,
      ]);
    } else {
      returns = "i32";
      body.push("  return r as i32;");
    }
    out.push(
      `export function fishwit_x_${k}_${j}(${params.join(", ")}): ${returns} {\n${body.join("\n")}\n}`,
    );
    if (flatR.length > MAX_FLAT_RESULTS)
      out.push(
        `export function fishwit_post_${k}_${j}(_r: i32): void {\n  fishwit_release(0);\n}`,
      );
  }
  return out.join("\n\n");
}

// Tiny unavoidable wasm32 attribute shim: clang's import_module/import_name/export_name attributes
// for WIT names containing ':', '/', '#', and '-', forwarding directly to the Fish --lib functions.
function shimOf(
  own: string,
  exports: Ref<Exported[]>,
  imports: Ref<Iface[]>,
): string {
  let out: string[] = [
    "#include <stddef.h>",
    "#include <stdint.h>",
    "void *fishwit_cabi_realloc(void *old, size_t old_size, size_t align, size_t size);",
    '__attribute__((export_name("cabi_realloc"))) void *cabi_realloc(void *old, size_t old_size, size_t align, size_t size) { return fishwit_cabi_realloc(old, old_size, align, size); }',
  ];
  for (const i of imports) {
    for (const f of i.fns) {
      const raw = `fishwit_raw_${i.name}_${f.name}`;
      const flat = paramsFlat(f);
      const spill = flat.length > MAX_FLAT_PARAMS;
      const result = resultOf(f);
      const flatR: string[] = result.length === 0 ? [] : flatOf(result[0]!);
      let rawParams: string[] = spill ? ["int32_t"] : flat.map((c) => coreC(c));
      if (flatR.length > MAX_FLAT_RESULTS) rawParams.push("int32_t");
      const rawReturns = flatR.length === 1 ? coreC(flatR[0]!) : "void";
      out.push(
        `__attribute__((import_module("${moduleOf(own, i)}"), import_name("${f.wit}"))) ${rawReturns} ${raw}(${listed(rawParams)});`,
      );
    }
  }
  for (let k: usize = 0; k < exports.length; k++) {
    const e: Ref<Exported> = exports[k]!;
    for (let j: usize = 0; j < e.iface.fns.length; j++) {
      const f: Ref<Fn> = e.iface.fns[j]!;
      const name = `fish:${own}/${e.iface.wit}#${f.wit}`;
      const flat = paramsFlat(f);
      const spill = flat.length > MAX_FLAT_PARAMS;
      const result = resultOf(f);
      const flatR: string[] = result.length === 0 ? [] : flatOf(result[0]!);
      let params: string[] = [];
      let args: string[] = [];
      if (f.params.length > 0) {
        if (spill) {
          params.push("int32_t a0");
          args.push("a0");
        } else {
          for (let n: usize = 0; n < flat.length; n++) {
            params.push(`${coreC(flat[n]!)} a${n}`);
            args.push(`a${n}`);
          }
        }
      }
      const returns =
        flatR.length === 0
          ? "void"
          : flatR.length === 1
            ? coreC(flatR[0]!)
            : "int32_t";
      const retPrefix = returns === "void" ? "" : "return ";
      out.push(
        `${returns} fishwit_x_${k}_${j}(${listed(params)});`,
      );
      out.push(
        `__attribute__((export_name("${name}"))) ${returns} fishwit_w_${k}_${j}(${listed(params)}) { ${retPrefix}fishwit_x_${k}_${j}(${args.join(", ")}); }`,
      );
      if (flatR.length > MAX_FLAT_RESULTS) {
        out.push(`void fishwit_post_${k}_${j}(int32_t r);`);
        out.push(
          `__attribute__((export_name("cabi_post_${name}"))) void fishwit_wp_${k}_${j}(int32_t r) { fishwit_post_${k}_${j}(r); }`,
        );
      }
    }
  }
  return `${out.join("\n")}\n`;
}

// The component for the file `src`, whose generated entry imports it as `specifier`, in the WIT
// package `fish:<pkg>` and the world `world`, both Fish names spelled as WIT spells them.
/** @throws {CompileError} */
export function componentOf(
  src: string,
  specifier: string,
  pkg: string,
  world: string,
): Component {
  let ids: Ids = { last: 0 };
  const program = parse(src, ids);
  const { exports, imports } = surfaceOf(program);
  const nowhere: Span = { start: 0, end: 0 };
  if (exports.length === 0)
    throw catalogued("E1104", "component.noExports", [], 0, 0);
  const pkgName = named(pkg, nowhere);
  const worldName = named(world, nowhere);
  let names: string[] = [`/${worldName}`];
  for (const i of [...imports, ...exports.map((e) => e.iface.clone())]) {
    const key = `${i.pkg}/${i.wit}`;
    if (names.includes(key))
      throw key === names[0]!
        ? catalogued(
            "E1104",
            "component.sameWitWorld",
            [i.name, i.wit, world],
            0,
            0,
          )
        : catalogued(
            "E1104",
            "component.sameWitInterface",
            [i.name, i.wit],
            0,
            0,
          );
    names.push(key);
  }
  let glue: string[] = [GLUE];
  for (const i of imports) glue.push(importGlue(i));
  for (let k: usize = 0; k < exports.length; k++)
    glue.push(exportGlue(k, exports[k]!));
  return {
    fish: entryOf(specifier, exports),
    glue: `${glue.join("\n\n")}\n`,
    shim: shimOf(pkgName, exports, imports),
    wit: witOfComponent(pkgName, worldName, exports, imports),
    world: worldName,
  };
}
