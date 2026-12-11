// A package's public API as its lib exports it, and the changes between two versions of it that
// break code written against the older one.
import { readFileSync } from "std:fs";
import { join, relative, sep } from "std:path";
import { CompileError } from "./diag.fsh";
import { lexer } from "./lexer.fsh";
import { resolveSpecifier } from "./modules.fsh";
import {
  parse,
  type ClassMember,
  type Expr,
  type Param,
  type PropertyName,
  type Span,
  type Stmt,
  type TypeMember,
  type TypeNode,
  type TypeParam,
} from "./parser.fsh";
import type { Ids } from "./nodes.fsh";

// A callable's parameter: its type as written, and whether a call may leave it out.
export type ApiParam = { type: string; optional: boolean; rest: boolean };

// One name a package exports, or a member of one, under `key`, its dotted path; `parent` is the
// key of what it is a member of, or empty. `text` is its signature as written, token by token,
// without a callable's parameters, which are `params`. `required` marks a member that code written
// without it breaks on: a required member of an interface or object type, which object literals
// and implementations must now give, an abstract class member, and an enum member, which a
// `match` covering every member no longer covers.
export type ApiEntry = {
  key: string;
  parent: string;
  what: string;
  text: string;
  params: ApiParam[] | undefined;
  required: boolean;
};

// The public API of the package unpacked at `root` whose lib is `lib`, by key. A name declared
// with overloads is one entry, its signatures together.
/** @throws {Error | IoError} */
export function publicApi(root: string, lib: string): ApiEntry[] {
  let seen = new Set<string>();
  let found = exportsOf(root, join(root, lib), seen);
  let out: ApiEntry[] = [];
  while (found.length > 0) {
    const e = found.shift()!;
    let merged = false;
    for (let i: usize = 0; i < out.length; i++) {
      if (out[i]!.key !== e.key) continue;
      const both = `${signature(out[i]!)} | ${signature(e)}`;
      out[i]!.text = both;
      out[i]!.params = undefined;
      merged = true;
      break;
    }
    if (!merged) out.push(e);
  }
  out.sort((a, b) => (a.key < b.key ? -1 : a.key > b.key ? 1 : 0));
  return out;
}

// The changes from `old` to `now` that break code written against `old`, one line each: a name or
// member gone, a signature changed, a parameter a call must now give, or a required member added
// to something the old version already had.
export function breakingChanges(
  old: Ref<ApiEntry[]>,
  now: Ref<ApiEntry[]>,
): string[] {
  let out: string[] = [];
  for (const o of old) {
    const n = now.find((x) => x.key === o.key);
    if (n === undefined) {
      out.push(`removed ${o.what}`);
      continue;
    }
    if (
      o.text !== n.text ||
      (o.params === undefined) !== (n.params === undefined)
    ) {
      out.push(`changed ${o.what}`);
      continue;
    }
    if (o.params !== undefined && n.params !== undefined)
      paramChanges(o.what, o.params!, n.params!, out);
  }
  for (const n of now) {
    if (
      !n.required ||
      old.some((x) => x.key === n.key) ||
      !old.some((x) => x.key === n.parent)
    )
      continue;
    out.push(
      `added ${n.what}, which code written against the earlier version doesn't give or cover`,
    );
  }
  return out;
}

function paramChanges(
  what: string,
  old: Ref<ApiParam[]>,
  now: Ref<ApiParam[]>,
  out: Mut<string[]>,
): void {
  for (let i: usize = 0; i < old.length; i++) {
    if (i >= now.length) {
      out.push(`removed parameter ${i + 1} of ${what}`);
      return;
    }
    if (old[i]!.type !== now[i]!.type || old[i]!.rest !== now[i]!.rest)
      out.push(`changed parameter ${i + 1} of ${what}`);
    else if (old[i]!.optional && !now[i]!.optional)
      out.push(`parameter ${i + 1} of ${what} is no longer optional`);
  }
  for (let i = old.length; i < now.length; i++) {
    if (!now[i]!.optional && !now[i]!.rest)
      out.push(`${what} takes a new required parameter ${i + 1}`);
  }
}

// An entry's whole signature, parameters included.
function signature(e: Ref<ApiEntry>): string {
  if (e.params === undefined) return e.text;
  return `${e.text} (${e.params!.map((p) => `${p.rest ? "..." : ""}${p.optional ? "?" : ""}${p.type}`).join(", ")})`;
}

// What `file` exports, keyed from its own names; a file already being read gives nothing more, as
// a cycle of `export *` adds no names.
/** @throws {Error | IoError} */
function exportsOf(
  root: string,
  file: string,
  seen: Mut<Set<string>>,
): ApiEntry[] {
  if (seen.has(file)) return [];
  seen.add(file);
  const src = readFileSync(file, "utf8");
  let ids: Ids = { last: 0 };
  let program: Stmt[] = [];
  try {
    program = parse(src, ids);
  } catch (e) {
    throw new Error(
      `${relative(root, file)} doesn't parse: ${(e as CompileError).message}`,
    );
  }
  let out: ApiEntry[] = [];
  try {
    exported(root, file, src, program, "", seen, out);
  } catch (e) {
    if (e instanceof CompileError)
      throw new Error(`${relative(root, file)} doesn't parse: ${e.message}`);
    throw e;
  }
  return out;
}

// The entries `body`, the statements of a file or namespace, exports under `prefix`.
/** @throws {CompileError | Error | IoError} */
function exported(
  root: string,
  file: string,
  src: string,
  body: Ref<Stmt[]>,
  prefix: string,
  seen: Mut<Set<string>>,
  out: Mut<ApiEntry[]>,
): void {
  for (const s of body) {
    if (s.kind === "export")
      declared(root, file, src, s.body, undefined, prefix, seen, out);
    else if (s.kind === "exportDefault") {
      if (s.declaration !== undefined)
        declared(root, file, src, s.declaration!, "default", prefix, seen, out);
      else {
        const named = identName(s.value);
        if (named !== undefined)
          local(root, file, src, body, named!, "default", prefix, seen, out);
        else
          out.push(
            plain(prefix, "default", "the default export", "default value"),
          );
      }
    } else if (s.kind === "exportNamed") {
      for (const spec of s.specifiers) {
        const name = spec.alias ?? spec.name;
        if (s.module === undefined)
          local(root, file, src, body, spec.name, name, prefix, seen, out);
        else if (!relativeSpecifier(s.module!))
          out.push(
            plain(
              prefix,
              name,
              `re-export '${prefix}${name}'`,
              `from ${s.module!} ${spec.name}`,
            ),
          );
        else
          renamed(
            fromModule(root, file, s.module!, s, seen),
            spec.name,
            `${prefix}${name}`,
            out,
          );
      }
    } else if (s.kind === "exportAll") {
      const as = s.alias !== undefined ? `${prefix}${s.alias!}.` : prefix;
      if (!relativeSpecifier(s.module))
        out.push(
          plain(
            prefix,
            s.alias ?? `* from ${s.module}`,
            `re-export of '${s.module}'`,
            `from ${s.module} *`,
          ),
        );
      else {
        let all = fromModule(root, file, s.module, s, seen);
        while (all.length > 0) {
          let e = all.shift()!;
          e.key = `${as}${e.key}`;
          if (e.parent !== "") e.parent = `${as}${e.parent}`;
          out.push(e);
        }
      }
    }
  }
}

function identName(e: Ref<Expr | undefined>): string | undefined {
  if (e === undefined) return undefined;
  if (e.kind === "ident") return e.name;
  return undefined;
}

function relativeSpecifier(specifier: string): boolean {
  return /^\.\.?(\/|$)/.test(specifier);
}

// What the file `specifier` names exports, refused when it is outside the package.
/** @throws {Error | IoError} */
function fromModule(
  root: string,
  file: string,
  specifier: string,
  at: Ref<Span>,
  seen: Mut<Set<string>>,
): ApiEntry[] {
  let looked: string[] = [];
  let found = "";
  try {
    found = resolveSpecifier(file, specifier, at, looked);
  } catch (e) {
    throw new Error(
      `'${relative(root, file)}' exports from '${specifier}', which the package doesn't hold`,
    );
  }
  if (!found.startsWith(root + sep))
    throw new Error(
      `'${relative(root, file)}' exports from '${specifier}', which is outside the package`,
    );
  return exportsOf(root, found, seen);
}

// The entries of `all` under `name`, now under `as`.
function renamed(
  all: ApiEntry[],
  name: string,
  as: string,
  out: Mut<ApiEntry[]>,
): void {
  while (all.length > 0) {
    let e = all.shift()!;
    if (e.key !== name && !e.key.startsWith(`${name}.`)) continue;
    e.key = `${as}${e.key.slice(name.length as i64)}`;
    if (e.parent !== "")
      e.parent = `${as}${e.parent.slice(name.length as i64)}`;
    e.what = e.what.replace(`'${name}`, `'${as}`);
    out.push(e);
  }
}

// The declaration in `body` named `name`, exported as `as`; an imported name is recorded by the
// name alone.
/** @throws {CompileError | Error | IoError} */
function local(
  root: string,
  file: string,
  src: string,
  body: Ref<Stmt[]>,
  name: string,
  as: string,
  prefix: string,
  seen: Mut<Set<string>>,
  out: Mut<ApiEntry[]>,
): void {
  let found = false;
  for (const s of body) {
    if (declares(s, name)) {
      declared(root, file, src, s, as, prefix, seen, out);
      found = true;
    }
  }
  if (!found)
    out.push(
      plain(prefix, as, `re-export '${prefix}${as}'`, `imported ${name}`),
    );
}

function declares(s: Ref<Stmt>, name: string): boolean {
  if (s.kind === "declare") return declares(s.body, name);
  if (s.kind === "export") return declares(s.body, name);
  if (
    s.kind === "function" ||
    s.kind === "interface" ||
    s.kind === "typeAlias" ||
    s.kind === "enum" ||
    s.kind === "namespace"
  )
    return s.name === name;
  if (s.kind === "class") return s.name === name;
  if (s.kind === "let")
    return s.declarations.some(
      (d) => d.target.kind === "ident" && d.target.name === name,
    );
  return false;
}

function plain(
  prefix: string,
  name: string,
  what: string,
  text: string,
): ApiEntry {
  return {
    key: `${prefix}${name}`,
    parent: "",
    what,
    text,
    params: undefined,
    required: false,
  };
}

// The entries one exported declaration adds, under `as` when it is exported by another name.
/** @throws {CompileError | Error | IoError} */
function declared(
  root: string,
  file: string,
  src: string,
  s: Ref<Stmt>,
  as: string | undefined,
  prefix: string,
  seen: Mut<Set<string>>,
  out: Mut<ApiEntry[]>,
): void {
  if (s.kind === "declare") {
    declared(root, file, src, s.body, as, prefix, seen, out);
    return;
  }
  if (s.kind === "export") {
    declared(root, file, src, s.body, as, prefix, seen, out);
    return;
  }
  if (s.kind === "function") {
    const key = `${prefix}${as ?? s.name}`;
    out.push(
      callable(
        src,
        key,
        "",
        `function '${key}'`,
        `function${s.async ? " async" : ""}${s.generator ? "*" : ""}`,
        s.typeParams,
        s.params,
        s.returnType,
        s.throws,
        false,
      ),
    );
  } else if (s.kind === "class") {
    const key = `${prefix}${as ?? s.name ?? "default"}`;
    const ext =
      s.extends !== undefined
        ? ` extends ${written(src, s.extends!.start, s.extends!.end)}`
        : "";
    const impl =
      s.implements.length > 0
        ? ` implements ${s.implements.map((t) => written(src, t.start, t.end)).join(" , ")}`
        : "";
    out.push({
      key,
      parent: "",
      what: `class '${key}'`,
      text: `class${s.abstract ? " abstract" : ""}${typeParams(src, s.typeParams)}${ext}${impl}`,
      params: undefined,
      required: false,
    });
    for (const m of s.members) classMember(src, key, m, out);
  } else if (s.kind === "interface") {
    const key = `${prefix}${as ?? s.name}`;
    const ext =
      s.extends.length > 0
        ? ` extends ${s.extends.map((t) => written(src, t.start, t.end)).join(" , ")}`
        : "";
    out.push({
      key,
      parent: "",
      what: `interface '${key}'`,
      text: `interface${typeParams(src, s.typeParams)}${ext}`,
      params: undefined,
      required: false,
    });
    for (const m of s.members) typeMember(src, key, m, out);
  } else if (s.kind === "typeAlias") {
    const key = `${prefix}${as ?? s.name}`;
    if (s.type.kind === "object") {
      out.push({
        key,
        parent: "",
        what: `type '${key}'`,
        text: `type${typeParams(src, s.typeParams)} object`,
        params: undefined,
        required: false,
      });
      for (const m of s.type.members) typeMember(src, key, m, out);
    } else
      out.push({
        key,
        parent: "",
        what: `type '${key}'`,
        text: `type${typeParams(src, s.typeParams)} = ${written(src, s.type.start, s.type.end)}`,
        params: undefined,
        required: false,
      });
  } else if (s.kind === "enum") {
    const key = `${prefix}${as ?? s.name}`;
    out.push({
      key,
      parent: "",
      what: `enum '${key}'`,
      text: `enum${s.const ? " const" : ""}${typeParams(src, s.typeParams)}`,
      params: undefined,
      required: false,
    });
    for (const m of s.members) {
      const value =
        m.init !== undefined
          ? ` = ${written(src, m.init!.start, m.init!.end)}`
          : m.payload !== undefined
            ? `(${m.payload!.map((t) => written(src, t.start, t.end)).join(" , ")})`
            : "";
      out.push({
        key: `${key}.${m.name}`,
        parent: key,
        what: `enum member '${key}.${m.name}'`,
        text: `member${value}`,
        params: undefined,
        required: true,
      });
    }
  } else if (s.kind === "let") {
    for (const d of s.declarations) {
      if (d.target.kind !== "ident") continue;
      const key = `${prefix}${as ?? d.target.name}`;
      // An unannotated value's type is inferred from its initializer, which this doesn't follow.
      const type =
        d.type !== undefined
          ? written(src, d.type!.start, d.type!.end)
          : "inferred";
      out.push({
        key,
        parent: "",
        what: `${s.keyword === "const" ? "constant" : "variable"} '${key}'`,
        text: `${s.keyword === "const" ? "const" : "let"}: ${type}`,
        params: undefined,
        required: false,
      });
    }
  } else if (s.kind === "namespace" && s.body !== undefined) {
    const key = `${prefix}${as ?? s.name}`;
    out.push({
      key,
      parent: "",
      what: `namespace '${key}'`,
      text: "namespace",
      params: undefined,
      required: false,
    });
    exported(root, file, src, s.body!, `${key}.`, seen, out);
  }
}

// A public class member's entry: private members and static blocks are no part of the API.
/** @throws {CompileError} */
function classMember(
  src: string,
  owner: string,
  m: Ref<ClassMember>,
  out: Mut<ApiEntry[]>,
): void {
  if (m.kind === "staticBlock" || m.modifiers.some((x) => x === "private"))
    return;
  const fixed = m.modifiers.some((x) => x === "static") ? "static " : "";
  const abstract = m.modifiers.some((x) => x === "abstract");
  const readonly = m.modifiers.some((x) => x === "readonly") ? " readonly" : "";
  if (m.kind === "constructor") {
    out.push(
      callable(
        src,
        `${owner}.constructor`,
        owner,
        `the constructor of '${owner}'`,
        "constructor",
        [],
        m.params,
        undefined,
        m.throws,
        false,
      ),
    );
    // A parameter property is a field.
    for (const p of m.params) {
      if (
        p.modifiers.length === 0 ||
        p.modifiers.some((x) => x === "private") ||
        p.pattern.kind !== "ident"
      )
        continue;
      const ro = p.modifiers.some((x) => x === "readonly") ? " readonly" : "";
      out.push({
        key: `${owner}.${p.pattern.name}`,
        parent: owner,
        what: `field '${owner}.${p.pattern.name}'`,
        text: `field${ro}: ${p.type !== undefined ? written(src, p.type!.start, p.type!.end) : "inferred"}`,
        params: undefined,
        required: false,
      });
    }
    return;
  }
  if (m.kind === "index") {
    out.push({
      key: `${owner}.${fixed}[index]`,
      parent: owner,
      what: `the index signature of '${owner}'`,
      text: `index (${m.params.map((p) => paramType(src, p)).join(" , ")}): ${written(src, m.type.start, m.type.end)}${readonly}`,
      params: undefined,
      required: false,
    });
    return;
  }
  const name = memberName(src, m.name);
  if (name.startsWith("#")) return;
  const key = `${owner}.${fixed}${m.kind === "get" || m.kind === "set" ? `${m.kind} ` : ""}${name}`;
  if (m.kind === "field") {
    out.push({
      key,
      parent: owner,
      what: `field '${owner}.${fixed}${name}'`,
      text: `${fixed}field${m.optional ? "?" : ""}${readonly}: ${m.type !== undefined ? written(src, m.type!.start, m.type!.end) : "inferred"}`,
      params: undefined,
      required: abstract,
    });
  } else if (m.kind === "method") {
    out.push(
      callable(
        src,
        key,
        owner,
        `method '${owner}.${fixed}${name}'`,
        `${fixed}method${m.optional ? "?" : ""}${m.generator ? "*" : ""}`,
        m.typeParams,
        m.params,
        m.returnType,
        m.throws,
        abstract,
      ),
    );
  } else if (m.kind === "get" || m.kind === "set") {
    out.push(
      callable(
        src,
        key,
        owner,
        `${m.kind === "get" ? "getter" : "setter"} '${owner}.${fixed}${name}'`,
        `${fixed}${m.kind}`,
        [],
        m.params,
        m.returnType,
        m.throws,
        abstract,
      ),
    );
  }
}

// A member of an interface or object type.
/** @throws {CompileError} */
function typeMember(
  src: string,
  owner: string,
  m: Ref<TypeMember>,
  out: Mut<ApiEntry[]>,
): void {
  if (m.kind === "property") {
    const name = memberName(src, m.name);
    out.push({
      key: `${owner}.${name}`,
      parent: owner,
      what: `property '${owner}.${name}'`,
      text: `property${m.optional ? "?" : ""}${m.readonly ? " readonly" : ""}: ${m.type !== undefined ? written(src, m.type!.start, m.type!.end) : "any"}`,
      params: undefined,
      required: !m.optional,
    });
  } else if (m.kind === "method") {
    const name = memberName(src, m.name);
    out.push(
      callable(
        src,
        `${owner}.${name}`,
        owner,
        `method '${owner}.${name}'`,
        `method${m.optional ? "?" : ""}`,
        m.typeParams,
        m.params,
        m.returns,
        m.throws,
        !m.optional,
      ),
    );
  } else if (m.kind === "call" || m.kind === "construct") {
    out.push(
      callable(
        src,
        `${owner}.(${m.kind})`,
        owner,
        `the ${m.kind} signature of '${owner}'`,
        m.kind,
        m.typeParams,
        m.params,
        m.returns,
        undefined,
        true,
      ),
    );
  } else if (m.kind === "index") {
    out.push({
      key: `${owner}.[index]`,
      parent: owner,
      what: `the index signature of '${owner}'`,
      text: `index (${m.params.map((p) => paramType(src, p)).join(" , ")}): ${written(src, m.type.start, m.type.end)}${m.readonly ? " readonly" : ""}`,
      params: undefined,
      required: true,
    });
  } else if (m.kind === "get" || m.kind === "set") {
    const name = memberName(src, m.name);
    out.push(
      callable(
        src,
        `${owner}.${m.kind} ${name}`,
        owner,
        `${m.kind === "get" ? "getter" : "setter"} '${owner}.${name}'`,
        m.kind,
        [],
        m.params,
        m.returns,
        undefined,
        true,
      ),
    );
  }
}

// A callable's entry: its kind, type parameters, receiver, return and error types as `text`, and
// each parameter after the receiver. An unannotated return type is inferred from the body, which
// this doesn't follow.
/** @throws {CompileError} */
function callable(
  src: string,
  key: string,
  parent: string,
  what: string,
  kind: string,
  tps: Ref<TypeParam[]>,
  params: Ref<Param[]>,
  returns: Ref<TypeNode | undefined>,
  throws: Ref<TypeNode | undefined>,
  required: boolean,
): ApiEntry {
  let receiver = "";
  let list: ApiParam[] = [];
  for (const p of params) {
    if (p.pattern.kind === "ident" && p.pattern.name === "this")
      receiver = ` this: ${paramType(src, p)}`;
    else
      list.push({
        type: paramType(src, p),
        optional: p.optional || p.default !== undefined,
        rest: p.rest,
      });
  }
  const ret =
    returns !== undefined
      ? written(src, returns!.start, returns!.end)
      : "inferred";
  const err =
    throws !== undefined
      ? ` throws ${written(src, throws!.start, throws!.end)}`
      : "";
  return {
    key,
    parent,
    what,
    text: `${kind}${typeParams(src, tps)}${receiver} => ${ret}${err}`,
    params: list,
    required,
  };
}

/** @throws {CompileError} */
function paramType(src: string, p: Ref<Param>): string {
  return p.type !== undefined
    ? written(src, p.type!.start, p.type!.end)
    : "inferred";
}

/** @throws {CompileError} */
function typeParams(src: string, tps: Ref<TypeParam[]>): string {
  if (tps.length === 0) return "";
  return ` < ${written(src, tps[0]!.start, tps[tps.length - 1]!.end)} >`;
}

/** @throws {CompileError} */
function memberName(src: string, name: Ref<PropertyName>): string {
  if (typeof name === "string") return name;
  return `[${written(src, name.start, name.end)}]`;
}

// The source from `start` to `end`, its tokens joined by single spaces, so layout and comments don't count.
/** @throws {CompileError} */
function written(src: string, start: usize, end: usize): string {
  let tokens = lexer(src, start);
  let parts: string[] = [];
  for (
    let t = tokens.next();
    t.kind !== "eof" && t.start < end;
    t = tokens.next()
  )
    parts.push(src.slice(t.start as i64, t.end as i64));
  return parts.join(" ");
}
