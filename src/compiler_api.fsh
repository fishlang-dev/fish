// Stable Fish compiler API projecting directly from the compiler's parser, module loader,
// type checker, arenas, and diagnostics.
import { readFileSync } from "std:fs";
import { analyze } from "./analysis.fsh";
import { AST } from "./ast.fsh";
import type {
  Arenas,
  Body,
  BodyId,
  ClassId,
  ClassInfo,
  Instance,
  InstanceId,
} from "./arenas.fsh";
import type { Checked } from "./check.fsh";
import { newSession, type Session } from "./compilation.fsh";
import {
  CompileError,
  Lines,
  NOTE,
  shown,
  sourceOf,
  type Names,
  type Note,
  type Source,
} from "./diag.fsh";
import { MEMORY } from "./modules.fsh";
import {
  parseRecovering,
  type ClassMember,
  type Declarator,
  type Expr,
  type Func,
  type Interface,
  type Param,
  type Pattern,
  type PropertyName,
  type Stmt,
  type TypeAlias,
  type TypeMember,
  type TypeNode,
} from "./parser.fsh";
import {
  idOf,
  type Field,
  type InterfaceType,
  type ObjectType,
  type Type as InternalType,
  type TypeRecord,
  type Typing,
  type UnionType,
} from "./typing.fsh";

export { AST };

// A source range with both byte offsets and 1-based line/column coordinates.
export type Span = {
  file: string;
  start: usize;
  end: usize;
  line: usize;
  column: usize;
  endLine: usize;
  endColumn: usize;
};

// A stable projection of a parsed AST node (statement, declaration, or member).
// `kind` matches the parser's AST node kinds in `src/ast.fsh`.
export type AstNode = {
  kind: string;
  name?: string;
  exported: boolean;
  span: Span;
  doc?: string;
  children: AstNode[];
};

// A parsed Fish module's AST, with top-level statements, declarations, and the
// generated `Ast` type schema from `src/ast.fsh`.
export type ProgramAst = {
  file: string;
  statements: AstNode[];
  declarations: AstNode[];
  schema: string;
};

// A field on an object, class, or interface type.
export type TypeField = {
  name: string;
  type: TypeInfo;
  optional: boolean;
  readonly: boolean;
};

// A named parameter in a function type.
export type TypeParamInfo = {
  name: string;
  type: TypeInfo;
};

// Stable tagged union describing any Fish type, projected from the compiler's type system.
// Every variant carries `display`, formatted by the compiler's type printer.
export type TypeInfo =
  | { kind: "primitive"; name: string; display: string }
  | { kind: "literal"; value: string; display: string }
  | {
      kind: "class";
      name: string;
      typeArgs: TypeInfo[];
      fields: TypeField[];
      display: string;
    }
  | {
      kind: "interface";
      name: string;
      typeArgs: TypeInfo[];
      fields: TypeField[];
      display: string;
    }
  | { kind: "object"; fields: TypeField[]; display: string }
  | { kind: "union"; members: TypeInfo[]; name?: string; display: string }
  | {
      kind: "function";
      params: TypeParamInfo[];
      returns: TypeInfo;
      throws?: TypeInfo;
      display: string;
    }
  | {
      kind: "generic";
      name: string;
      bound?: TypeInfo;
      concrete?: TypeInfo;
      display: string;
    }
  | { kind: "array"; element: TypeInfo; display: string }
  | { kind: "tuple"; elements: TypeInfo[]; display: string }
  | {
      kind: "map";
      key: TypeInfo;
      value: TypeInfo;
      isSet: boolean;
      display: string;
    }
  | { kind: "ref"; target: TypeInfo; mutable: boolean; display: string }
  | { kind: "promise"; value: TypeInfo; throws?: TypeInfo; display: string }
  | { kind: "enum"; name: string; member?: string; display: string }
  | { kind: "unknown"; name?: string; display: string };

export type Type = TypeInfo;

export type SymbolKind =
  | "function"
  | "class"
  | "interface"
  | "type"
  | "enum"
  | "variable"
  | "param"
  | "field"
  | "method";

// A declared symbol in a Fish program, with its resolved type and source span.
export type Symbol = {
  name: string;
  kind: SymbolKind;
  exported: boolean;
  type: TypeInfo;
  span: Span;
  doc?: string;
  parent?: string;
};

export type DiagnosticSeverity = "error" | "warning";

// A secondary location attached to a diagnostic.
export type DiagnosticNote = {
  message: string;
  span: Span;
};

// A compiler error or warning with its error code, severity, message, span, and notes.
export type Diagnostic = {
  code: string;
  severity: DiagnosticSeverity;
  message: string;
  span: Span;
  notes: DiagnosticNote[];
};

// Complete inspection view of a Fish source file or module.
export type ProgramView = {
  file: string;
  ast: ProgramAst;
  symbols: Symbol[];
  types: TypeInfo[];
  diagnostics: Diagnostic[];
  ok: boolean;
};

const FIRST_TYPE_ID: usize = 22;

const PRIMITIVE_NAMES = new Set<string>([
  "number",
  "string",
  "boolean",
  "void",
  "null",
  "undefined",
  "never",
  "bigint",
  "symbol",
  "i8",
  "i16",
  "i32",
  "i64",
  "i128",
  "isize",
  "u8",
  "u16",
  "u32",
  "u64",
  "u128",
  "usize",
  "f32",
  "f64",
]);

const EMPTY_SOURCES: Source[] = [];
const EMPTY_NAMES: Names = { local: new Set(), madeUp: new Map() };

// Removes module-flattening suffixes like `foo-fsh2` and virtual memory prefixes.
function cleanName(name: string): string {
  return name.replace(/(?<=[\w$])-fsh\d+\b/g, "");
}

function displayFileName(file: string): string {
  return file.startsWith(MEMORY) ? file.slice(MEMORY.length as i64) : file;
}

function formatShown(text: string, names: Ref<Names>): string {
  return names.local.size === 0 && names.madeUp.size === 0
    ? cleanName(text)
    : shown(text, names);
}

// Projects a source offset range into a 1-based `Span`.
export function makeSpan(
  file: string,
  src: string,
  start: usize,
  end: usize,
  lines: Mut<Lines>,
  sources: Ref<Source[]>,
): Span {
  let targetFile = displayFileName(file);
  let targetSrc = src;
  let sOffset = start;
  let eOffset = end;

  if (sources.length > 0) {
    const resolved = sourceOf(src, file, start, sources);
    targetFile = displayFileName(resolved.file);
    targetSrc = resolved.src;
    sOffset = resolved.offset;
    const len: usize = end > start ? end - start : 0;
    const resolvedEnd = sourceOf(src, file, end, sources);
    eOffset =
      resolvedEnd.file === resolved.file
        ? resolvedEnd.offset
        : sOffset + len <= targetSrc.length
          ? sOffset + len
          : targetSrc.length;
  }

  const clampedStart = sOffset <= targetSrc.length ? sOffset : targetSrc.length;
  const clampedEnd =
    eOffset <= targetSrc.length
      ? eOffset >= clampedStart
        ? eOffset
        : clampedStart
      : targetSrc.length;

  const s = lines.locate(targetFile, targetSrc, clampedStart);
  const e = lines.locate(targetFile, targetSrc, clampedEnd);
  return {
    file: targetFile,
    start: clampedStart,
    end: clampedEnd,
    line: s.line,
    column: s.col,
    endLine: e.line,
    endColumn: e.col,
  };
}

function propNameText(name: Ref<PropertyName>): string {
  if (typeof name === "string") return name;
  if (name.kind === "ident") return name.name;
  if (name.kind === "string") return name.value;
  if (name.kind === "int") return `${name.value}`;
  return "[computed]";
}

function patternName(p: Ref<Pattern>): string {
  switch (p.kind) {
    case "ident":
      return p.name;
    case "default":
      return patternName(p.target);
    case "typed":
      return patternName(p.target);
    case "at":
      return patternName(p.target);
    case "wildcard":
      return "_";
    default:
      return "_";
  }
}

function projectClassMemberNode(
  file: string,
  src: string,
  m: Ref<ClassMember>,
  lines: Mut<Lines>,
): AstNode {
  let node: AstNode = {
    kind: m.kind,
    exported: false,
    span: makeSpan(file, src, m.start, m.end, lines, EMPTY_SOURCES),
    children: [],
  };
  if (m.doc !== undefined) node.doc = m.doc;
  if (
    m.kind === "field" ||
    m.kind === "method" ||
    m.kind === "get" ||
    m.kind === "set"
  ) {
    node.name = propNameText(m.name);
  } else if (m.kind === "constructor") {
    node.name = "constructor";
  }
  return node;
}

function projectTypeMemberNode(
  file: string,
  src: string,
  m: Ref<TypeMember>,
  lines: Mut<Lines>,
): AstNode {
  let node: AstNode = {
    kind: m.kind,
    exported: false,
    span: makeSpan(file, src, m.start, m.end, lines, EMPTY_SOURCES),
    children: [],
  };
  if (m.kind === "property" || m.kind === "method") {
    node.name = propNameText(m.name);
    if (m.doc !== undefined) node.doc = m.doc;
  } else if (m.kind === "get" || m.kind === "set") {
    node.name = propNameText(m.name);
  }
  return node;
}

function projectStmtNode(
  file: string,
  src: string,
  s: Ref<Stmt>,
  exported: boolean,
  lines: Mut<Lines>,
): AstNode {
  if (s.kind === "export") {
    return projectStmtNode(file, src, s.body, true, lines);
  }
  let node: AstNode = {
    kind: s.kind,
    exported,
    span: makeSpan(file, src, s.start, s.end, lines, EMPTY_SOURCES),
    children: [],
  };
  switch (s.kind) {
    case "function": {
      node.name = s.name;
      if (s.doc !== undefined) node.doc = s.doc;
      for (const p of s.params) {
        node.children.push({
          kind: "param",
          name: patternName(p.pattern),
          exported: false,
          span: makeSpan(file, src, p.start, p.end, lines, EMPTY_SOURCES),
          children: [],
        });
      }
      break;
    }
    case "class": {
      if (s.name !== undefined) node.name = s.name;
      if (s.doc !== undefined) node.doc = s.doc;
      for (const m of s.members) {
        node.children.push(projectClassMemberNode(file, src, m, lines));
      }
      break;
    }
    case "interface": {
      node.name = s.name;
      if (s.doc !== undefined) node.doc = s.doc;
      for (const m of s.members) {
        node.children.push(projectTypeMemberNode(file, src, m, lines));
      }
      break;
    }
    case "typeAlias": {
      node.name = s.name;
      if (s.doc !== undefined) node.doc = s.doc;
      break;
    }
    case "enum": {
      node.name = s.name;
      if (s.doc !== undefined) node.doc = s.doc;
      for (const m of s.members) {
        let child: AstNode = {
          kind: "enumMember",
          name: m.name,
          exported: false,
          span: makeSpan(file, src, m.start, m.end, lines, EMPTY_SOURCES),
          children: [],
        };
        if (m.doc !== undefined) child.doc = m.doc;
        node.children.push(child);
      }
      break;
    }
    case "let": {
      if (s.doc !== undefined) node.doc = s.doc;
      if (s.declarations.length === 1) {
        node.name = patternName(s.declarations[0]!.target);
      }
      for (const d of s.declarations) {
        node.children.push({
          kind: "declarator",
          name: patternName(d.target),
          exported,
          span: makeSpan(file, src, d.start, d.end, lines, EMPTY_SOURCES),
          children: [],
        });
      }
      break;
    }
    case "declare": {
      return projectStmtNode(file, src, s.body, exported, lines);
    }
    default:
      break;
  }
  return node;
}

function isDeclarationKind(kind: string): boolean {
  return (
    kind === "function" ||
    kind === "class" ||
    kind === "interface" ||
    kind === "typeAlias" ||
    kind === "enum" ||
    kind === "let"
  );
}

// Projects parsed statements into the stable `ProgramAst` representation.
export function projectAst(
  file: string,
  src: string,
  stmts: Ref<Stmt[]>,
  lines: Mut<Lines>,
): ProgramAst {
  let statements: AstNode[] = [];
  let declarations: AstNode[] = [];
  for (const s of stmts) {
    const node = projectStmtNode(file, src, s, false, lines);
    if (isDeclarationKind(node.kind)) {
      declarations.push(node.clone());
    }
    statements.push(node);
  }
  return {
    file: displayFileName(file),
    statements,
    declarations,
    schema: AST,
  };
}

function projectFields(
  typing: Ref<Typing>,
  fields: Ref<Field[]>,
  seen: Mut<Set<usize>>,
  names: Ref<Names>,
): TypeField[] {
  let out: TypeField[] = [];
  for (const f of fields) {
    out.push({
      name: f.name,
      type: projectTypeInner(typing, f.type, seen, names),
      optional: f.optional !== undefined,
      readonly: f.readonly === true,
    });
  }
  return out;
}

function projectTypeInner(
  typing: Ref<Typing>,
  t: InternalType,
  seen: Mut<Set<usize>>,
  names: Ref<Names>,
): TypeInfo {
  const display = formatShown(typing.show(t), names);
  if (typeof t === "string") {
    return { kind: "primitive", name: t, display };
  }
  const id = idOf(t);
  const r = typing.recRef(t);

  if (seen.has(id)) {
    switch (r.kind) {
      case "class":
        return {
          kind: "class",
          name: cleanName(r.generic !== undefined ? r.generic.name : r.name),
          typeArgs: [],
          fields: [],
          display,
        };
      case "interface":
        return {
          kind: "interface",
          name: cleanName(r.generic !== undefined ? r.generic.name : r.name),
          typeArgs: [],
          fields: [],
          display,
        };
      case "recursive":
        return { kind: "unknown", name: cleanName(r.name), display };
      default:
        return { kind: "unknown", display };
    }
  }

  seen.add(id);
  const result = projectRecord(typing, t, r, display, seen, names);
  seen.delete(id);
  return result;
}

function projectRecord(
  typing: Ref<Typing>,
  t: InternalType,
  r: Ref<TypeRecord>,
  display: string,
  seen: Mut<Set<usize>>,
  names: Ref<Names>,
): TypeInfo {
  switch (r.kind) {
    case "class": {
      let typeArgs: TypeInfo[] = [];
      if (r.generic !== undefined) {
        for (const a of r.generic.args)
          typeArgs.push(projectTypeInner(typing, a, seen, names));
      }
      const name = cleanName(r.generic !== undefined ? r.generic.name : r.name);
      return {
        kind: "class",
        name,
        typeArgs,
        fields: projectFields(typing, r.fields, seen, names),
        display,
      };
    }
    case "interface": {
      let typeArgs: TypeInfo[] = [];
      if (r.generic !== undefined) {
        for (const a of r.generic.args)
          typeArgs.push(projectTypeInner(typing, a, seen, names));
      }
      const name = cleanName(r.generic !== undefined ? r.generic.name : r.name);
      return {
        kind: "interface",
        name,
        typeArgs,
        fields: projectFields(typing, r.fields, seen, names),
        display,
      };
    }
    case "object": {
      if (r.tuple === true && r.match !== true) {
        let elements: TypeInfo[] = [];
        for (const e of typing.elementsOf(t as ObjectType)) {
          elements.push(projectTypeInner(typing, e, seen, names));
        }
        return { kind: "tuple", elements, display };
      }
      return {
        kind: "object",
        fields: projectFields(typing, r.fields, seen, names),
        display,
      };
    }
    case "union": {
      let members: TypeInfo[] = [];
      for (const m of r.members) {
        members.push(projectTypeInner(typing, m, seen, names));
      }
      if (r.name !== undefined) {
        return { kind: "union", members, name: cleanName(r.name), display };
      }
      return { kind: "union", members, display };
    }
    case "function": {
      let params: TypeParamInfo[] = [];
      for (let i: usize = 0; i < r.params.length; i++) {
        const pName = i < r.names.length ? r.names[i]! : `arg${i}`;
        params.push({
          name: pName,
          type: projectTypeInner(typing, r.params[i]!, seen, names),
        });
      }
      const returns = projectTypeInner(typing, r.returns, seen, names);
      if (r.throws !== undefined) {
        return {
          kind: "function",
          params,
          returns,
          throws: projectTypeInner(typing, r.throws, seen, names),
          display,
        };
      }
      return { kind: "function", params, returns, display };
    }
    case "closure": {
      let params: TypeParamInfo[] = [];
      for (let i: usize = 0; i < r.params.length; i++) {
        const pName = i < r.names.length ? r.names[i]! : `arg${i}`;
        params.push({
          name: pName,
          type: projectTypeInner(typing, r.params[i]!, seen, names),
        });
      }
      const returns = projectTypeInner(typing, r.returns, seen, names);
      if (r.throws !== undefined) {
        return {
          kind: "function",
          params,
          returns,
          throws: projectTypeInner(typing, r.throws, seen, names),
          display,
        };
      }
      return { kind: "function", params, returns, display };
    }
    case "param": {
      let out: {
        kind: "generic";
        name: string;
        bound?: TypeInfo;
        concrete?: TypeInfo;
        display: string;
      } = { kind: "generic", name: r.name, display };
      if (r.bound !== undefined)
        out.bound = projectTypeInner(typing, r.bound, seen, names);
      if (r.concrete !== undefined)
        out.concrete = projectTypeInner(typing, r.concrete, seen, names);
      return out;
    }
    case "array":
      return {
        kind: "array",
        element: projectTypeInner(typing, r.element, seen, names),
        display,
      };
    case "fixed":
      return {
        kind: "array",
        element: projectTypeInner(typing, r.element, seen, names),
        display,
      };
    case "map":
      return {
        kind: "map",
        key: projectTypeInner(typing, r.key, seen, names),
        value: projectTypeInner(typing, r.value, seen, names),
        isSet: r.set,
        display,
      };
    case "ref":
      return {
        kind: "ref",
        target: projectTypeInner(typing, r.to, seen, names),
        mutable: r.mutable,
        display,
      };
    case "pointer":
      return {
        kind: "ref",
        target: projectTypeInner(typing, r.to, seen, names),
        mutable: r.mutable,
        display,
      };
    case "future": {
      const value = projectTypeInner(typing, r.gives, seen, names);
      if (r.throws !== undefined) {
        return {
          kind: "promise",
          value,
          throws: projectTypeInner(typing, r.throws, seen, names),
          display,
        };
      }
      return { kind: "promise", value, display };
    }
    case "handle": {
      const value = projectTypeInner(typing, r.gives, seen, names);
      if (r.throws !== undefined) {
        return {
          kind: "promise",
          value,
          throws: projectTypeInner(typing, r.throws, seen, names),
          display,
        };
      }
      return { kind: "promise", value, display };
    }
    case "literal": {
      if (r.owner !== undefined) {
        return {
          kind: "enum",
          name: cleanName(r.owner.enum),
          member: r.owner.member,
          display,
        };
      }
      const val =
        typeof r.value === "string"
          ? JSON.stringify(r.value)
          : `${r.value}`;
      return { kind: "literal", value: val, display };
    }
    case "variant":
      return {
        kind: "enum",
        name: cleanName(r.enum),
        member: r.member,
        display,
      };
    case "dyn":
      return projectTypeInner(typing, r.of, seen, names);
    case "recursive":
      return projectTypeInner(typing, r.of, seen, names);
    case "brand": {
      const base = projectTypeInner(typing, r.base, seen, names);
      return base.kind === "primitive"
        ? { kind: "primitive", name: base.name, display }
        : { kind: "unknown", name: display, display };
    }
    case "unknown":
      return { kind: "unknown", name: r.name, display };
    default:
      return { kind: "unknown", display };
  }
}

// Projects a compiler `InternalType` into the stable `TypeInfo` tagged union.
export function projectType(
  typing: Ref<Typing>,
  t: InternalType,
  names: Ref<Names>,
): TypeInfo {
  let seen = new Set<usize>();
  return projectTypeInner(typing, t, seen, names);
}

// Projects a parsed `TypeNode` into `TypeInfo` (used for uninstantiated aliases/interfaces
// and as a fallback when type checking did not complete).
export function projectTypeNode(node: Ref<TypeNode | undefined>): TypeInfo {
  if (node === undefined) return { kind: "unknown", display: "unknown" };
  switch (node.kind) {
    case "ref": {
      const name = node.name;
      if (PRIMITIVE_NAMES.has(name) && node.args.length === 0) {
        return { kind: "primitive", name, display: name };
      }
      if ((name === "Ref" || name === "Mut") && node.args.length >= 1) {
        const target = projectTypeNode(node.args[0]);
        const display = `${name}<${target.display}>`;
        return {
          kind: "ref",
          target,
          mutable: name === "Mut",
          display,
        };
      }
      if (name === "Promise" && node.args.length >= 1) {
        const value = projectTypeNode(node.args[0]);
        const display = `Promise<${value.display}>`;
        return {
          kind: "promise",
          value,
          display,
        };
      }
      if (name === "Map" && node.args.length >= 2) {
        const key = projectTypeNode(node.args[0]);
        const value = projectTypeNode(node.args[1]);
        const display = `Map<${key.display}, ${value.display}>`;
        return {
          kind: "map",
          key,
          value,
          isSet: false,
          display,
        };
      }
      if (name === "Set" && node.args.length >= 1) {
        const key = projectTypeNode(node.args[0]);
        const display = `Set<${key.display}>`;
        return {
          kind: "map",
          key,
          value: { kind: "primitive", name: "void", display: "void" },
          isSet: true,
          display,
        };
      }
      if (name === "Array" && node.args.length >= 1) {
        const element = projectTypeNode(node.args[0]);
        const display = `${element.display}[]`;
        return {
          kind: "array",
          element,
          display,
        };
      }
      let args: TypeInfo[] = [];
      for (const a of node.args) args.push(projectTypeNode(a));
      const display =
        args.length > 0
          ? `${name}<${args.map((a) => a.display).join(", ")}>`
          : name;
      return { kind: "class", name, typeArgs: args, fields: [], display };
    }
    case "literal": {
      const v: Ref<Expr> = node.value;
      const text =
        v.kind === "string"
          ? JSON.stringify(v.value)
          : v.kind === "int"
            ? `${v.value}`
            : v.kind === "float"
              ? `${v.value}`
              : v.kind === "bool"
                ? `${v.value}`
                : "literal";
      return { kind: "literal", value: text, display: text };
    }
    case "array": {
      const element = projectTypeNode(node.element);
      const wrap = element.kind === "union" || element.kind === "function";
      const display = wrap ? `(${element.display})[]` : `${element.display}[]`;
      return {
        kind: "array",
        element,
        display,
      };
    }
    case "tuple": {
      let elements: TypeInfo[] = [];
      for (const el of node.elements) elements.push(projectTypeNode(el.type));
      const display = `[${elements.map((e) => e.display).join(", ")}]`;
      return {
        kind: "tuple",
        elements,
        display,
      };
    }
    case "union": {
      let members: TypeInfo[] = [];
      for (const m of node.types) members.push(projectTypeNode(m));
      const display = members.map((m) => m.display).join(" | ");
      return {
        kind: "union",
        members,
        display,
      };
    }
    case "object": {
      let fields: TypeField[] = [];
      for (const m of node.members) {
        if (m.kind === "property") {
          fields.push({
            name: propNameText(m.name),
            type: projectTypeNode(m.type),
            optional: m.optional,
            readonly: m.readonly,
          });
        }
      }
      const display =
        fields.length === 0
          ? "{}"
          : `{ ${fields.map((f) => `${f.readonly ? "readonly " : ""}${f.name}${f.optional ? "?" : ""}: ${f.type.display}`).join("; ")} }`;
      return { kind: "object", fields, display };
    }
    case "function": {
      let params: TypeParamInfo[] = [];
      for (const p of node.params) {
        params.push({
          name: patternName(p.pattern),
          type: projectTypeNode(p.type),
        });
      }
      const returns = projectTypeNode(node.returns);
      const throwsInfo =
        node.throws !== undefined ? projectTypeNode(node.throws) : undefined;
      if (throwsInfo !== undefined) {
        const display = formatFuncDisplayThrows(params, returns, throwsInfo);
        return {
          kind: "function",
          params,
          returns,
          throws: throwsInfo,
          display,
        };
      }
      const display = formatFuncDisplay(params, returns);
      return { kind: "function", params, returns, display };
    }
    default:
      return { kind: "unknown", display: "unknown" };
  }
}

function formatFuncDisplay(
  params: Ref<TypeParamInfo[]>,
  returns: Ref<TypeInfo>,
): string {
  const args = params.map((p) => `${p.name}: ${p.type.display}`).join(", ");
  return `(${args}) => ${returns.display}`;
}

function formatFuncDisplayThrows(
  params: Ref<TypeParamInfo[]>,
  returns: Ref<TypeInfo>,
  throwsInfo: Ref<TypeInfo>,
): string {
  return `${formatFuncDisplay(params, returns)} throws ${throwsInfo.display}`;
}

function projectNote(
  file: string,
  src: string,
  note: Ref<Note>,
  lines: Mut<Lines>,
  sources: Ref<Source[]>,
): DiagnosticNote {
  return {
    message: note.message,
    span: makeSpan(file, src, note.start, note.end, lines, sources),
  };
}

// Projects a `CompileError` into a stable `Diagnostic`.
export function projectDiagnostic(
  file: string,
  src: string,
  err: Ref<CompileError>,
  severity: DiagnosticSeverity,
  lines: Mut<Lines>,
  sources: Ref<Source[]>,
): Diagnostic {
  let notes: DiagnosticNote[] = [];
  for (const n of err.notes) {
    notes.push(projectNote(file, src, n, lines, sources));
  }
  return {
    code: err.code,
    severity,
    message: err.message,
    span: makeSpan(file, src, err.start, err.end, lines, sources),
    notes,
  };
}

// Finds the best `Instance` in `arenas` for a `BodyId` (preferring the definition check for
// generics so type parameters remain visible).
function instanceForBody(
  arenas: Ref<Arenas>,
  bodyId: BodyId,
): Ref<Instance> | undefined {
  let fallback: InstanceId | undefined = undefined;
  for (let i: usize = 1; i <= arenas.instanceCount(); i++) {
    const inst = arenas.instanceOf(i as InstanceId);
    if (inst.body !== bodyId) continue;
    if (!inst.concrete) return inst;
    if (fallback === undefined) fallback = i as InstanceId;
  }
  return fallback !== undefined ? arenas.instanceOf(fallback) : undefined;
}

// Finds a top-level function's `Instance` by declaration name and span start.
function findFunctionInstance(
  arenas: Ref<Arenas>,
  name: string,
  start: usize,
): Ref<Instance> | undefined {
  let fallback: InstanceId | undefined = undefined;
  for (let i: usize = 1; i <= arenas.instanceCount(); i++) {
    const inst = arenas.instanceOf(i as InstanceId);
    const body = arenas.bodyOf(inst.body);
    if (
      body.owner !== undefined ||
      body.closure !== undefined ||
      body.comptime !== undefined ||
      body.signature === true
    )
      continue;
    if (cleanName(body.name) !== name) continue;
    if (body.start === start) {
      if (!inst.concrete) return inst;
      fallback = i as InstanceId;
    } else if (fallback === undefined) {
      fallback = i as InstanceId;
    }
  }
  return fallback !== undefined ? arenas.instanceOf(fallback) : undefined;
}

// Finds a top-level `const` or `let` binding's checked type in `arenas`.
function findVariableType(
  arenas: Ref<Arenas>,
  name: string,
  start: usize,
): InternalType | undefined {
  // Top-level `const` declarations are compiled as `comptime: "const"` bodies named `const <name>`.
  for (let i: usize = 1; i <= arenas.instanceCount(); i++) {
    const inst = arenas.instanceOf(i as InstanceId);
    const body = arenas.bodyOf(inst.body);
    if (body.comptime !== "const") continue;
    const rawName = body.name.startsWith("const ")
      ? body.name.slice("const ".length as i64)
      : body.name;
    if (cleanName(rawName) === name && body.start === start) {
      return inst.returns;
    }
  }
  // Top-level `let` declarations live as locals in the top-level / init instance.
  for (let i: usize = 1; i <= arenas.instanceCount(); i++) {
    const inst = arenas.instanceOf(i as InstanceId);
    for (const [node, localId] of inst.locals.entries()) {
      const local = arenas.localOf(localId);
      if (cleanName(local.name) === name && node.start === start) {
        return local.type;
      }
    }
  }
  return undefined;
}

// Finds a `ClassId` in `arenas` by class name.
function findClassId(
  arenas: Ref<Arenas>,
  typing: Ref<Typing>,
  name: string,
): ClassId | undefined {
  for (let c: usize = 1; c <= arenas.classCount(); c++) {
    const info = arenas.classOf(c as ClassId);
    const rec = typing.recClass(info.type);
    if (cleanName(rec.name) === name) return c as ClassId;
  }
  return undefined;
}

// Finds an `InterfaceType` in `typing` by interface name.
function findInterfaceType(
  typing: Ref<Typing>,
  name: string,
): InterfaceType | undefined {
  let id: usize = FIRST_TYPE_ID;
  while (true) {
    const rec = typing.typeOf(id);
    if (rec === undefined) break;
    if (
      rec.kind === "interface" &&
      rec.generic === undefined &&
      cleanName(rec.name) === name
    ) {
      return id as InterfaceType;
    }
    id++;
  }
  return undefined;
}

// Finds a named union (e.g., an enum type) in `typing` by name.
function findNamedUnion(
  typing: Ref<Typing>,
  name: string,
): InternalType | undefined {
  let id: usize = FIRST_TYPE_ID;
  while (true) {
    const rec = typing.typeOf(id);
    if (rec === undefined) break;
    if (
      rec.kind === "union" &&
      rec.name !== undefined &&
      cleanName(rec.name) === name
    ) {
      return id as UnionType;
    }
    id++;
  }
  return undefined;
}

function funcTypeFromInstance(
  arenas: Ref<Arenas>,
  typing: Ref<Typing>,
  inst: Ref<Instance>,
  body: Ref<Body>,
  names: Ref<Names>,
): TypeInfo {
  let params: TypeParamInfo[] = [];
  for (const p of body.params) {
    const pName = patternName(p.pattern);
    if (pName === "this") continue;
    const localId = inst.locals.get(p);
    const pType =
      localId !== undefined
        ? projectType(typing, arenas.localOf(localId).type, names)
        : projectTypeNode(p.type);
    params.push({ name: pName, type: pType });
  }
  const returns = projectType(typing, inst.returns, names);
  const throwsInfo =
    inst.throws !== undefined
      ? projectType(typing, inst.throws, names)
      : undefined;
  if (throwsInfo !== undefined) {
    const display = formatFuncDisplayThrows(params, returns, throwsInfo);
    return { kind: "function", params, returns, throws: throwsInfo, display };
  }
  const display = formatFuncDisplay(params, returns);
  return { kind: "function", params, returns, display };
}

function funcTypeFromAst(fn: Ref<Func>): TypeInfo {
  let params: TypeParamInfo[] = [];
  for (const p of fn.params) {
    const pName = patternName(p.pattern);
    if (pName === "this") continue;
    params.push({ name: pName, type: projectTypeNode(p.type) });
  }
  const returns = projectTypeNode(fn.returnType);
  const throwsInfo =
    fn.throws !== undefined ? projectTypeNode(fn.throws) : undefined;
  if (throwsInfo !== undefined) {
    const display = formatFuncDisplayThrows(params, returns, throwsInfo);
    return { kind: "function", params, returns, throws: throwsInfo, display };
  }
  const display = formatFuncDisplay(params, returns);
  return { kind: "function", params, returns, display };
}

function interfaceTypeFromAst(iface: Ref<Interface>): TypeInfo {
  let fields: TypeField[] = [];
  for (const m of iface.members) {
    if (m.kind === "property") {
      fields.push({
        name: propNameText(m.name),
        type: projectTypeNode(m.type),
        optional: m.optional,
        readonly: m.readonly,
      });
    }
  }
  return {
    kind: "interface",
    name: iface.name,
    typeArgs: [],
    fields,
    display: iface.name,
  };
}

function pushUniqueType(
  types: Mut<TypeInfo[]>,
  seenDisplays: Mut<Set<string>>,
  info: TypeInfo,
): void {
  const key = `${info.kind}:${info.display}`;
  if (seenDisplays.has(key)) return;
  seenDisplays.add(key);
  types.push(info);
}

function extractSymbolsAndTypes(
  file: string,
  src: string,
  stmts: Ref<Stmt[]>,
  lines: Mut<Lines>,
  checked: Ref<Checked | undefined>,
): { symbols: Symbol[]; types: TypeInfo[] } {
  let symbols: Symbol[] = [];
  let types: TypeInfo[] = [];
  let seenDisplays = new Set<string>();

  for (const raw of stmts) {
    const exported = raw.kind === "export";
    const s: Ref<Stmt> = raw.kind === "export" ? raw.body : raw;

    switch (s.kind) {
      case "function": {
        let fnType: TypeInfo = funcTypeFromAst(s);
        let paramTypes: TypeInfo[] = [];
        if (checked !== undefined) {
          const inst = findFunctionInstance(
            checked.tables.arenas,
            s.name,
            s.start,
          );
          if (inst !== undefined) {
            const body = checked.tables.arenas.bodyOf(inst.body);
            fnType = funcTypeFromInstance(
              checked.tables.arenas,
              checked.tables.typing,
              inst,
              body,
              checked.tables.names,
            );
            for (const p of body.params) {
              const pName = patternName(p.pattern);
              if (pName === "this") continue;
              const localId = inst.locals.get(p);
              paramTypes.push(
                localId !== undefined
                  ? projectType(
                      checked.tables.typing,
                      checked.tables.arenas.localOf(localId).type,
                      checked.tables.names,
                    )
                  : projectTypeNode(p.type),
              );
            }
          }
        }
        let fnSym: Symbol = {
          name: s.name,
          kind: "function",
          exported,
          type: fnType.clone(),
          span: makeSpan(file, src, s.start, s.end, lines, EMPTY_SOURCES),
        };
        if (s.doc !== undefined) fnSym.doc = s.doc;
        symbols.push(fnSym);
        pushUniqueType(types, seenDisplays, fnType);

        let pIdx: usize = 0;
        for (const p of s.params) {
          const pName = patternName(p.pattern);
          if (pName === "this") continue;
          const pType =
            pIdx < paramTypes.length
              ? paramTypes[pIdx]!.clone()
              : projectTypeNode(p.type);
          pIdx++;
          symbols.push({
            name: pName,
            kind: "param",
            exported: false,
            type: pType,
            span: makeSpan(file, src, p.start, p.end, lines, EMPTY_SOURCES),
            parent: s.name,
          });
        }
        break;
      }

      case "class": {
        if (s.name === undefined) break;
        const className = s.name;
        let classType: TypeInfo = {
          kind: "class",
          name: className,
          typeArgs: [],
          fields: [],
          display: className,
        };
        const classId =
          checked !== undefined
            ? findClassId(
                checked.tables.arenas,
                checked.tables.typing,
                className,
              )
            : undefined;
        if (checked !== undefined && classId !== undefined) {
          const classInfo = checked.tables.arenas.classOf(classId);
          classType = projectType(
            checked.tables.typing,
            classInfo.type,
            checked.tables.names,
          );
        } else {
          let astFields: TypeField[] = [];
          for (const m of s.members) {
            if (m.kind === "field") {
              astFields.push({
                name: propNameText(m.name),
                type: projectTypeNode(m.type),
                optional: m.optional,
                readonly: m.modifiers.includes("readonly"),
              });
            }
          }
          classType = {
            kind: "class",
            name: className,
            typeArgs: [],
            fields: astFields,
            display: className,
          };
        }
        let classSym: Symbol = {
          name: className,
          kind: "class",
          exported,
          type: classType.clone(),
          span: makeSpan(file, src, s.start, s.end, lines, EMPTY_SOURCES),
        };
        if (s.doc !== undefined) classSym.doc = s.doc;
        symbols.push(classSym);
        pushUniqueType(types, seenDisplays, classType);

        for (const m of s.members) {
          if (m.kind === "field") {
            const fieldName = propNameText(m.name);
            let fieldType = projectTypeNode(m.type);
            if (checked !== undefined && classId !== undefined) {
              const classInfo = checked.tables.arenas.classOf(classId);
              const rec = checked.tables.typing.recClass(classInfo.type);
              for (const f of rec.fields) {
                if (f.name === fieldName) {
                  fieldType = projectType(
                    checked.tables.typing,
                    f.type,
                    checked.tables.names,
                  );
                  break;
                }
              }
            }
            let fSym: Symbol = {
              name: fieldName,
              kind: "field",
              exported: false,
              type: fieldType,
              span: makeSpan(file, src, m.start, m.end, lines, EMPTY_SOURCES),
              parent: className,
            };
            if (m.doc !== undefined) fSym.doc = m.doc;
            symbols.push(fSym);
          } else if (m.kind === "method") {
            const methodName = propNameText(m.name);
            let mParams: TypeParamInfo[] = [];
            for (const p of m.params) {
              const pName = patternName(p.pattern);
              if (pName === "this") continue;
              mParams.push({ name: pName, type: projectTypeNode(p.type) });
            }
            const mReturns = projectTypeNode(m.returnType);
            const mDisplay = formatFuncDisplay(mParams, mReturns);
            let methodType: TypeInfo = {
              kind: "function",
              params: mParams,
              returns: mReturns,
              display: mDisplay,
            };
            if (checked !== undefined && classId !== undefined) {
              const classInfo = checked.tables.arenas.classOf(classId);
              const bodyId =
                classInfo.methods.get(methodName) ??
                classInfo.statics.get(methodName);
              if (bodyId !== undefined) {
                const inst = instanceForBody(checked.tables.arenas, bodyId);
                if (inst !== undefined) {
                  const body = checked.tables.arenas.bodyOf(bodyId);
                  methodType = funcTypeFromInstance(
                    checked.tables.arenas,
                    checked.tables.typing,
                    inst,
                    body,
                    checked.tables.names,
                  );
                }
              }
            }
            let mSym: Symbol = {
              name: methodName,
              kind: "method",
              exported: false,
              type: methodType,
              span: makeSpan(file, src, m.start, m.end, lines, EMPTY_SOURCES),
              parent: className,
            };
            if (m.doc !== undefined) mSym.doc = m.doc;
            symbols.push(mSym);
          }
        }
        break;
      }

      case "interface": {
        let ifaceType: TypeInfo = interfaceTypeFromAst(s);
        if (checked !== undefined) {
          const found = findInterfaceType(checked.tables.typing, s.name);
          if (found !== undefined) {
            ifaceType = projectType(
              checked.tables.typing,
              found,
              checked.tables.names,
            );
          }
        }
        let ifaceSym: Symbol = {
          name: s.name,
          kind: "interface",
          exported,
          type: ifaceType.clone(),
          span: makeSpan(file, src, s.start, s.end, lines, EMPTY_SOURCES),
        };
        if (s.doc !== undefined) ifaceSym.doc = s.doc;
        symbols.push(ifaceSym);
        pushUniqueType(types, seenDisplays, ifaceType);

        for (const m of s.members) {
          if (m.kind === "property") {
            let fSym: Symbol = {
              name: propNameText(m.name),
              kind: "field",
              exported: false,
              type: projectTypeNode(m.type),
              span: makeSpan(file, src, m.start, m.end, lines, EMPTY_SOURCES),
              parent: s.name,
            };
            if (m.doc !== undefined) fSym.doc = m.doc;
            symbols.push(fSym);
          } else if (m.kind === "method") {
            let params: TypeParamInfo[] = [];
            for (const p of m.params) {
              params.push({
                name: patternName(p.pattern),
                type: projectTypeNode(p.type),
              });
            }
            const returns = projectTypeNode(m.returns);
            const throwsInfo =
              m.throws !== undefined ? projectTypeNode(m.throws) : undefined;
            const mDisplay =
              throwsInfo !== undefined
                ? formatFuncDisplayThrows(params, returns, throwsInfo)
                : formatFuncDisplay(params, returns);
            const mType: TypeInfo =
              throwsInfo !== undefined
                ? {
                    kind: "function",
                    params,
                    returns,
                    throws: throwsInfo,
                    display: mDisplay,
                  }
                : {
                    kind: "function",
                    params,
                    returns,
                    display: mDisplay,
                  };
            let mSym: Symbol = {
              name: propNameText(m.name),
              kind: "method",
              exported: false,
              type: mType,
              span: makeSpan(file, src, m.start, m.end, lines, EMPTY_SOURCES),
              parent: s.name,
            };
            if (m.doc !== undefined) mSym.doc = m.doc;
            symbols.push(mSym);
          }
        }
        break;
      }

      case "typeAlias": {
        let aliasType = projectTypeNode(s.type);
        if (checked !== undefined) {
          const namedUnion = findNamedUnion(checked.tables.typing, s.name);
          if (namedUnion !== undefined) {
            aliasType = projectType(
              checked.tables.typing,
              namedUnion,
              checked.tables.names,
            );
          }
        }
        let aliasSym: Symbol = {
          name: s.name,
          kind: "type",
          exported,
          type: aliasType.clone(),
          span: makeSpan(file, src, s.start, s.end, lines, EMPTY_SOURCES),
        };
        if (s.doc !== undefined) aliasSym.doc = s.doc;
        symbols.push(aliasSym);
        pushUniqueType(types, seenDisplays, aliasType);
        break;
      }

      case "enum": {
        let enumType: TypeInfo = {
          kind: "enum",
          name: s.name,
          display: s.name,
        };
        if (checked !== undefined) {
          const found = findNamedUnion(checked.tables.typing, s.name);
          if (found !== undefined) {
            const projected = projectType(
              checked.tables.typing,
              found,
              checked.tables.names,
            );
            enumType = {
              kind: "enum",
              name: s.name,
              display: projected.display,
            };
          }
        }
        let enumSym: Symbol = {
          name: s.name,
          kind: "enum",
          exported,
          type: enumType.clone(),
          span: makeSpan(file, src, s.start, s.end, lines, EMPTY_SOURCES),
        };
        if (s.doc !== undefined) enumSym.doc = s.doc;
        symbols.push(enumSym);
        pushUniqueType(types, seenDisplays, enumType);
        break;
      }

      case "let": {
        for (const d of s.declarations) {
          if (d.target.kind !== "ident") continue;
          const varName = d.target.name;
          let varType = projectTypeNode(d.type);
          if (checked !== undefined) {
            const resolved = findVariableType(
              checked.tables.arenas,
              varName,
              d.start,
            );
            if (resolved !== undefined) {
              varType = projectType(
                checked.tables.typing,
                resolved,
                checked.tables.names,
              );
            }
          }
          let varSym: Symbol = {
            name: varName,
            kind: "variable",
            exported,
            type: varType.clone(),
            span: makeSpan(file, src, d.start, d.end, lines, EMPTY_SOURCES),
          };
          if (s.doc !== undefined) varSym.doc = s.doc;
          symbols.push(varSym);
          pushUniqueType(types, seenDisplays, varType);
        }
        break;
      }

      default:
        break;
    }
  }

  return { symbols, types };
}

function inspectInternal(
  source: string,
  displayFile: string,
  analysisPath: string,
  session?: Session,
): ProgramView {
  let lines = new Lines();
  let diagnostics: Diagnostic[] = [];
  let stmts: Stmt[] = [];
  let parseFailed = false;

  try {
    let ids = { last: 0 as usize };
    const parsed = parseRecovering(source, ids);
    stmts = parsed.program;
    if (parsed.errors.length > 0) {
      parseFailed = true;
      for (const err of parsed.errors) {
        diagnostics.push(
          projectDiagnostic(displayFile, source, err, "error", lines, EMPTY_SOURCES),
        );
      }
    }
  } catch (e) {
    parseFailed = true;
    if (e instanceof CompileError) {
      if (e.errors.length > 0) {
        for (const x of e.errors) {
          diagnostics.push(
            projectDiagnostic(displayFile, source, x, "error", lines, EMPTY_SOURCES),
          );
        }
      } else {
        diagnostics.push(
          projectDiagnostic(displayFile, source, e, "error", lines, EMPTY_SOURCES),
        );
      }
    } else {
      diagnostics.push({
        code: "E0000",
        severity: "error",
        message: (e as { message: string }).message,
        span: makeSpan(displayFile, source, 0, 0, lines, EMPTY_SOURCES),
        notes: [],
      });
    }
  }

  const ast = projectAst(displayFile, source, stmts, lines);

  if (parseFailed) {
    const extracted = extractSymbolsAndTypes(
      displayFile,
      source,
      stmts,
      lines,
      undefined,
    );
    return {
      file: displayFile,
      ast,
      symbols: extracted.symbols,
      types: extracted.types,
      diagnostics,
      ok: false,
    };
  }

  const sess = session ?? newSession();
  try {
    const made = analyze(sess, source, analysisPath);
    for (const w of made.checked.warnings) {
      if (w.code === NOTE) continue;
      diagnostics.push(
        projectDiagnostic(
          displayFile,
          source,
          w,
          "warning",
          lines,
          made.sources,
        ),
      );
    }
    const extracted = extractSymbolsAndTypes(
      displayFile,
      source,
      stmts,
      lines,
      made.checked,
    );
    const ok = !diagnostics.some((d) => d.severity === "error");
    return {
      file: displayFile,
      ast,
      symbols: extracted.symbols,
      types: extracted.types,
      diagnostics,
      ok,
    };
  } catch (e) {
    if (e instanceof CompileError) {
      if (e.errors.length > 0) {
        for (const x of e.errors) {
          const xSources: Ref<Source[]> =
            x.sources.length > 0 ? x.sources : e.sources;
          diagnostics.push(
            projectDiagnostic(displayFile, source, x, "error", lines, xSources),
          );
        }
      } else {
        diagnostics.push(
          projectDiagnostic(displayFile, source, e, "error", lines, e.sources),
        );
      }
    } else {
      diagnostics.push({
        code: "E0000",
        severity: "error",
        message: (e as { message: string }).message,
        span: makeSpan(displayFile, source, 0, 0, lines, EMPTY_SOURCES),
        notes: [],
      });
    }
    const extracted = extractSymbolsAndTypes(
      displayFile,
      source,
      stmts,
      lines,
      undefined,
    );
    return {
      file: displayFile,
      ast,
      symbols: extracted.symbols,
      types: extracted.types,
      diagnostics,
      ok: false,
    };
  }
}

// Inspects Fish source text in memory, returning its AST, symbols, types, and diagnostics.
export function inspectSource(
  source: string,
  filename = "main.fsh",
  session?: Session,
): ProgramView {
  const displayFile = displayFileName(filename);
  const analysisPath =
    filename.startsWith("/") || filename.startsWith(MEMORY)
      ? filename
      : `${MEMORY}${filename}`;
  return inspectInternal(source, displayFile, analysisPath, session);
}

// Reads and inspects a Fish source file on disk, resolving relative imports from its directory.
/** @throws {IoError} */
export function inspectFile(path: string, session?: Session): ProgramView {
  const source = readFileSync(path, "utf8");
  return inspectInternal(source, path, path, session);
}
