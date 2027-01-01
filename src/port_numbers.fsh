import { dirname, resolve } from "std:path";
import type { Edit } from "./migrate.fsh";
import {
  parse,
  type ClassMember,
  type Declarator,
  type Expr,
  type ObjectProp,
  type Param,
  type Pattern,
  type PropertyName,
  type Stmt,
  type TypeMember,
  type TypeNode,
} from "./parser.fsh";
import { applied } from "./routes.fsh";

// Whole-number (`i64`) inference and propagation for `fishc port`: analyzes `number` annotations
// on interface, type alias, and class fields, function and method parameters, return types, and
// local declarations within a file and across files in a project port. Slots backed only by
// whole-number sources are rewritten from `number` to `i64`; slots that mix whole-number sources
// with division, float literals, or external/JSON boundaries remain `number` and are marked for
// review.

export const MIXED_NUMBER_COMMENT =
  "// TODO(port): number mixes integer and float/external values; review";

export type NumberFile = {
  path: string;
  text: string;
};

export type NumberFileResult = {
  path: string;
  text: string;
  count: usize;
  guided: usize;
};

type Slot = {
  fileIndex: usize;
  start: usize;
  end: usize;
  commentAt: usize;
  rewritable: boolean;
  hasInt: boolean;
  hasFloat: boolean;
};

type TypeShape = {
  numSlot: i64;
  elemSlot: i64;
  keySlot: i64;
  valSlot: i64;
  typeName: string;
  elemTypeName: string;
  valTypeName: string;
  inlineId: i64;
  isExplicitInt: boolean;
  isExplicitFloat: boolean;
  isExternal: boolean;
};

type FuncSig = {
  fileIndex: usize;
  params: TypeShape[];
  returnType: TypeShape;
};

type TypeDef = {
  name: string;
  fileIndex: usize;
  bases: string[];
  fields: Map<string, TypeShape>;
  methods: Map<string, usize>;
  aliasTarget: TypeShape | undefined;
};

type ExprInfo = {
  slot: i64;
  hasInt: boolean;
  hasFloat: boolean;
  shape: TypeShape;
};

type ImportRef = {
  targetFile: usize;
  exportName: string;
  localName: string;
};

type NamedReExportEdge = {
  targetFile: usize;
  importedName: string;
  exportedName: string;
};

type ParsedFile = {
  path: string;
  resolved: string;
  text: string;
  program: Stmt[];
  parsed: boolean;
};

type AnalysisState = {
  slots: Slot[];
  edges: usize[][];
  inlineObjects: Map<string, TypeShape>[];
  typeDefs: TypeDef[];
  funcSigs: FuncSig[];
  // Per-file visible symbols (local + imported)
  visibleTypes: Map<string, usize>[];
  visibleFuncs: Map<string, usize>[];
  visibleVars: Map<string, TypeShape>[];
  // Per-file direct declarations by statement/member start for lookup during AST walk
  funcSigByNode: Map<usize, usize>[];
  typeDefByNode: Map<usize, usize>[];
};

const INTEGER_TYPES = new Set<string>([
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
]);

const FLOAT_TYPES = new Set<string>(["f32", "f64"]);

const WRAPPER_TYPES = new Set<string>([
  "Ref",
  "Mut",
  "Promise",
  "Option",
  "Lock",
  "RwLock",
  "Cell",
  "Readonly",
  "Partial",
  "Required",
]);

const INT_MATH_METHODS = new Set<string>([
  "floor",
  "ceil",
  "round",
  "trunc",
  "imul",
  "clz32",
]);

const FLOAT_MATH_METHODS = new Set<string>([
  "random",
  "sqrt",
  "sin",
  "cos",
  "tan",
  "asin",
  "acos",
  "atan",
  "atan2",
  "exp",
  "expm1",
  "log",
  "log1p",
  "log2",
  "log10",
  "pow",
  "cbrt",
  "hypot",
  "sinh",
  "cosh",
  "tanh",
  "asinh",
  "acosh",
  "atanh",
  "fround",
]);

const FLOAT_MATH_PROPS = new Set<string>([
  "PI",
  "E",
  "SQRT2",
  "SQRT1_2",
  "LN2",
  "LN10",
  "LOG2E",
  "LOG10E",
]);

const PRESERVING_MATH_METHODS = new Set<string>(["abs", "min", "max", "sign"]);

const ATOMIC_INT_METHODS = new Set<string>([
  "load",
  "add",
  "sub",
  "swap",
  "fetchAdd",
  "fetchSub",
  "and",
  "or",
  "xor",
]);

export function migrateWholeNumbers(
  path: string,
  src: string,
): { text: string; count: usize; guided: usize } {
  let res = migrateProjectWholeNumbers([{ path, text: src }]);
  if (res.length === 0) return { text: src, count: 0, guided: 0 };
  const first = res.shift()!;
  return { text: first.text, count: first.count, guided: first.guided };
}

export function migrateProjectWholeNumbers(
  files: Ref<NumberFile[]>,
): NumberFileResult[] {
  let parsed: ParsedFile[] = [];
  let pathToIndex = new Map<string, usize>();
  let ids: { last: usize } = { last: 0 };

  for (let i: usize = 0; i < files.length; i++) {
    const f: Ref<NumberFile> = files[i]!;
    const abs = resolve(f.path);
    pathToIndex.set(abs, i);
    let program: Stmt[] = [];
    let ok = true;
    try {
      program = parse(f.text, ids);
    } catch (_e) {
      ok = false;
    }
    parsed.push({
      path: f.path,
      resolved: abs,
      text: f.text,
      program,
      parsed: ok,
    });
  }

  let st: AnalysisState = {
    slots: [],
    edges: [],
    inlineObjects: [],
    typeDefs: [],
    funcSigs: [],
    visibleTypes: [],
    visibleFuncs: [],
    visibleVars: [],
    funcSigByNode: [],
    typeDefByNode: [],
  };

  let directTypeExports: Map<string, usize>[] = [];
  let directFuncExports: Map<string, usize>[] = [];
  let directVarExports: Map<string, TypeShape>[] = [];

  for (let i: usize = 0; i < parsed.length; i++) {
    st.visibleTypes.push(new Map<string, usize>());
    st.visibleFuncs.push(new Map<string, usize>());
    st.visibleVars.push(new Map<string, TypeShape>());
    st.funcSigByNode.push(new Map<usize, usize>());
    st.typeDefByNode.push(new Map<usize, usize>());
    directTypeExports.push(new Map<string, usize>());
    directFuncExports.push(new Map<string, usize>());
    directVarExports.push(new Map<string, TypeShape>());
  }

  // Pass 1: collect type definitions, function signatures, and top-level variable shapes.
  for (let i: usize = 0; i < parsed.length; i++) {
    const pf: Ref<ParsedFile> = parsed[i]!;
    if (!pf.parsed) continue;
    let reExports = new Map<string, string[]>();
    for (const stmt of pf.program) {
      if (stmt.kind === "exportNamed" && stmt.module === undefined) {
        for (const spec of stmt.specifiers) {
          const exportedAs = spec.alias ?? spec.name;
          let list = reExports.get(spec.name);
          if (list === undefined) {
            reExports.set(spec.name, [exportedAs]);
          } else {
            list.push(exportedAs);
            reExports.set(spec.name, list);
          }
        }
      }
    }
    for (const stmt of pf.program) {
      collectTopDecl(
        st,
        i,
        stmt,
        reExports,
        directTypeExports[i]!,
        directFuncExports[i]!,
        directVarExports[i]!,
      );
    }
  }

  // Pass 2: resolve imports and re-exports across project files; mark external imports.
  let fileImports: ImportRef[][] = [];
  let fileNamedReExports: NamedReExportEdge[][] = [];
  let fileWildcardReExports: usize[][] = [];

  for (let i: usize = 0; i < parsed.length; i++) {
    let refs: ImportRef[] = [];
    let namedEdges: NamedReExportEdge[] = [];
    let wildcardEdges: usize[] = [];
    const pf: Ref<ParsedFile> = parsed[i]!;
    if (pf.parsed) {
      const baseDir = dirname(pf.resolved);
      for (const stmt of pf.program) {
        if (stmt.kind === "import") {
          const targetIdx = resolveImportTarget(
            baseDir,
            stmt.module,
            pathToIndex,
          );
          if (targetIdx !== undefined) {
            if (stmt.named !== undefined) {
              for (const spec of stmt.named!) {
                refs.push({
                  targetFile: targetIdx!,
                  exportName: spec.name,
                  localName: spec.alias ?? spec.name,
                });
              }
            }
          } else if (!stmt.module.startsWith("std:") && !stmt.typeOnly) {
            // Untyped external import: treat imported values as external boundaries.
            if (stmt.default !== undefined) {
              st.visibleVars[i]!.set(stmt.default!, externalShape());
            }
            if (stmt.namespace !== undefined) {
              st.visibleVars[i]!.set(stmt.namespace!, externalShape());
            }
            if (stmt.named !== undefined) {
              for (const spec of stmt.named!) {
                if (spec.typeOnly) continue;
                st.visibleVars[i]!.set(
                  spec.alias ?? spec.name,
                  externalShape(),
                );
              }
            }
          }
        } else if (stmt.kind === "exportNamed" && stmt.module !== undefined) {
          const targetIdx = resolveImportTarget(
            baseDir,
            stmt.module!,
            pathToIndex,
          );
          if (targetIdx === undefined) continue;
          for (const spec of stmt.specifiers) {
            namedEdges.push({
              targetFile: targetIdx!,
              importedName: spec.name,
              exportedName: spec.alias ?? spec.name,
            });
          }
        } else if (stmt.kind === "exportAll" && stmt.alias === undefined) {
          const targetIdx = resolveImportTarget(
            baseDir,
            stmt.module,
            pathToIndex,
          );
          if (targetIdx === undefined) continue;
          wildcardEdges.push(targetIdx!);
        }
      }
    }
    fileImports.push(refs);
    fileNamedReExports.push(namedEdges);
    fileWildcardReExports.push(wildcardEdges);
  }

  for (let i: usize = 0; i < parsed.length; i++) {
    for (const imp of fileImports[i]!) {
      let v1 = new Set<string>();
      const tid = resolveExportedId(
        imp.targetFile,
        imp.exportName,
        directTypeExports,
        fileNamedReExports,
        fileWildcardReExports,
        v1,
      );
      if (tid !== undefined) st.visibleTypes[i]!.set(imp.localName, tid!);

      let v2 = new Set<string>();
      const fid = resolveExportedId(
        imp.targetFile,
        imp.exportName,
        directFuncExports,
        fileNamedReExports,
        fileWildcardReExports,
        v2,
      );
      if (fid !== undefined) st.visibleFuncs[i]!.set(imp.localName, fid!);

      let v3 = new Set<string>();
      const vshape = resolveExportedVar(
        imp.targetFile,
        imp.exportName,
        directVarExports,
        fileNamedReExports,
        fileWildcardReExports,
        v3,
      );
      if (vshape !== undefined) st.visibleVars[i]!.set(imp.localName, vshape!);
    }
  }

  // Pass 3: link extends / implements relationships across types and classes.
  linkTypeInheritance(st);

  // Pass 4: walk all statements and expressions in all files to collect constraints.
  for (let i: usize = 0; i < parsed.length; i++) {
    const pf: Ref<ParsedFile> = parsed[i]!;
    if (!pf.parsed) continue;
    let scopes: Map<string, TypeShape>[] = [cloneShapeMap(st.visibleVars[i]!)];
    for (const stmt of pf.program) {
      walkTopStmt(st, i, stmt, scopes);
    }
  }

  // Pass 5: propagate hasInt / hasFloat across connected components in the constraint graph.
  propagateGraph(st);

  // Pass 6: emit edits (`number` -> `i64` or review comments on mixed slots) per file.
  let results: NumberFileResult[] = [];
  for (let i: usize = 0; i < parsed.length; i++) {
    const pf: Ref<ParsedFile> = parsed[i]!;
    if (!pf.parsed) {
      results.push({ path: pf.path, text: pf.text, count: 0, guided: 0 });
      continue;
    }
    let edits: Edit[] = [];
    let count: usize = 0;
    let guided: usize = 0;
    let markedLines = new Set<usize>();

    for (const slot of st.slots) {
      if (slot.fileIndex !== i || !slot.rewritable) continue;
      if (slot.hasInt && !slot.hasFloat) {
        if (pf.text.slice(slot.start as i64, slot.end as i64) === "number") {
          edits.push({ start: slot.start, end: slot.end, text: "i64" });
          count++;
        }
      } else if (slot.hasInt && slot.hasFloat) {
        const lineStart = lineStartOf(pf.text, slot.commentAt);
        if (!markedLines.has(lineStart)) {
          markedLines.add(lineStart);
          if (!hasMixedCommentAbove(pf.text, lineStart)) {
            const indent = indentOfLine(pf.text, lineStart);
            edits.push({
              start: lineStart,
              end: lineStart,
              text: `${indent}${MIXED_NUMBER_COMMENT}\n`,
            });
            guided++;
          }
        }
      }
    }

    const outText =
      edits.length === 0 ? pf.text : applied(pf.text, 0, pf.text.length, edits);
    results.push({ path: pf.path, text: outText, count, guided });
  }

  return results;
}

function emptyShape(): TypeShape {
  return {
    numSlot: -1,
    elemSlot: -1,
    keySlot: -1,
    valSlot: -1,
    typeName: "",
    elemTypeName: "",
    valTypeName: "",
    inlineId: -1,
    isExplicitInt: false,
    isExplicitFloat: false,
    isExternal: false,
  };
}

function externalShape(): TypeShape {
  let s = emptyShape();
  s.isExternal = true;
  return s;
}

function cloneShape(s: Ref<TypeShape>): TypeShape {
  return {
    numSlot: s.numSlot,
    elemSlot: s.elemSlot,
    keySlot: s.keySlot,
    valSlot: s.valSlot,
    typeName: s.typeName,
    elemTypeName: s.elemTypeName,
    valTypeName: s.valTypeName,
    inlineId: s.inlineId,
    isExplicitInt: s.isExplicitInt,
    isExplicitFloat: s.isExplicitFloat,
    isExternal: s.isExternal,
  };
}

function cloneShapeMap(m: Ref<Map<string, TypeShape>>): Map<string, TypeShape> {
  let out = new Map<string, TypeShape>();
  for (const [k, v] of m) out.set(k, cloneShape(v));
  return out;
}

function newSlot(
  st: Mut<AnalysisState>,
  fileIndex: usize,
  start: usize,
  end: usize,
  commentAt: usize,
  rewritable: boolean,
): usize {
  const id = st.slots.length;
  st.slots.push({
    fileIndex,
    start,
    end,
    commentAt,
    rewritable,
    hasInt: false,
    hasFloat: false,
  });
  st.edges.push([]);
  return id;
}

function newFlowSlot(st: Mut<AnalysisState>, fileIndex: usize): usize {
  return newSlot(st, fileIndex, 0, 0, 0, false);
}

function addEdge(st: Mut<AnalysisState>, a: i64, b: i64): void {
  if (a < 0 || b < 0 || a === b) return;
  const ua = a as usize;
  const ub = b as usize;
  st.edges[ua]!.push(ub);
  st.edges[ub]!.push(ua);
}

function markInt(st: Mut<AnalysisState>, slot: i64): void {
  if (slot >= 0) st.slots[slot as usize]!.hasInt = true;
}

function markFloat(st: Mut<AnalysisState>, slot: i64): void {
  if (slot >= 0) st.slots[slot as usize]!.hasFloat = true;
}

function buildTypeShape(
  st: Mut<AnalysisState>,
  fileIndex: usize,
  commentAt: usize,
  t: Ref<TypeNode>,
): TypeShape {
  switch (t.kind) {
    case "ref": {
      if (t.name === "number" && t.args.length === 0) {
        const sid = newSlot(st, fileIndex, t.start, t.end, commentAt, true);
        let s = emptyShape();
        s.numSlot = sid as i64;
        return s;
      }
      if (INTEGER_TYPES.has(t.name)) {
        let s = emptyShape();
        s.isExplicitInt = true;
        return s;
      }
      if (FLOAT_TYPES.has(t.name)) {
        let s = emptyShape();
        s.isExplicitFloat = true;
        return s;
      }
      if (t.name === "any" || t.name === "unknown") {
        return externalShape();
      }
      if (t.name === "Atomic" && t.args.length === 1) {
        return buildTypeShape(st, fileIndex, commentAt, t.args[0]!);
      }
      if (WRAPPER_TYPES.has(t.name) && t.args.length === 1) {
        return buildTypeShape(st, fileIndex, commentAt, t.args[0]!);
      }
      if (
        (t.name === "Array" ||
          t.name === "ReadonlyArray" ||
          t.name === "Set") &&
        t.args.length === 1
      ) {
        const inner = buildTypeShape(st, fileIndex, commentAt, t.args[0]!);
        let s = emptyShape();
        s.elemSlot = inner.numSlot;
        s.elemTypeName = inner.typeName;
        s.inlineId = inner.inlineId;
        return s;
      }
      if ((t.name === "Map" || t.name === "Record") && t.args.length === 2) {
        const k = buildTypeShape(st, fileIndex, commentAt, t.args[0]!);
        const v = buildTypeShape(st, fileIndex, commentAt, t.args[1]!);
        let s = emptyShape();
        s.keySlot = k.numSlot;
        s.valSlot = v.numSlot;
        s.valTypeName = v.typeName;
        return s;
      }
      let s = emptyShape();
      s.typeName = t.name;
      return s;
    }
    case "array": {
      const inner = buildTypeShape(st, fileIndex, commentAt, t.element);
      let s = emptyShape();
      s.elemSlot = inner.numSlot;
      s.elemTypeName = inner.typeName;
      s.inlineId = inner.inlineId;
      return s;
    }
    case "operator":
      return buildTypeShape(st, fileIndex, commentAt, t.type);
    case "union": {
      let nonNull: usize[] = [];
      for (let i: usize = 0; i < t.types.length; i++) {
        const br: Ref<TypeNode> = t.types[i]!;
        if (isNullishType(br)) continue;
        nonNull.push(i);
      }
      if (nonNull.length === 1) {
        return buildTypeShape(st, fileIndex, commentAt, t.types[nonNull[0]!]!);
      }
      return emptyShape();
    }
    case "object": {
      let fields = new Map<string, TypeShape>();
      for (const m of t.members) {
        if (
          m.kind === "property" &&
          typeof m.name === "string" &&
          m.type !== undefined
        ) {
          fields.set(m.name, buildTypeShape(st, fileIndex, m.start, m.type!));
        }
      }
      const id = st.inlineObjects.length;
      st.inlineObjects.push(fields);
      let s = emptyShape();
      s.inlineId = id as i64;
      return s;
    }
    case "intersection": {
      let fields = new Map<string, TypeShape>();
      let firstTypeName = "";
      for (const part of t.types) {
        if (part.kind === "object") {
          for (const m of part.members) {
            if (
              m.kind === "property" &&
              typeof m.name === "string" &&
              m.type !== undefined
            ) {
              fields.set(
                m.name,
                buildTypeShape(st, fileIndex, m.start, m.type!),
              );
            }
          }
        } else if (part.kind === "ref" && firstTypeName === "") {
          firstTypeName = part.name;
        }
      }
      let s = emptyShape();
      s.typeName = firstTypeName;
      if (fields.size > 0) {
        const id = st.inlineObjects.length;
        st.inlineObjects.push(fields);
        s.inlineId = id as i64;
      }
      return s;
    }
    default:
      return emptyShape();
  }
}

function isNullishType(t: Ref<TypeNode>): boolean {
  if (t.kind === "ref" && (t.name === "null" || t.name === "undefined")) {
    return true;
  }
  if (t.kind === "literal" && t.value.kind === "null") return true;
  return false;
}

function collectTopDecl(
  st: Mut<AnalysisState>,
  fileIndex: usize,
  stmt: Ref<Stmt>,
  reExports: Ref<Map<string, string[]>>,
  typeExports: Mut<Map<string, usize>>,
  funcExports: Mut<Map<string, usize>>,
  varExports: Mut<Map<string, TypeShape>>,
): void {
  const exported = stmt.kind === "export";
  const inner: Ref<Stmt> =
    stmt.kind === "export"
      ? stmt.body
      : stmt.kind === "exportDefault" && stmt.declaration !== undefined
        ? stmt.declaration!
        : stmt;

  if (inner.kind === "interface") {
    let bases: string[] = [];
    for (const ext of inner.extends) {
      if (ext.kind === "ref") bases.push(ext.name);
    }
    let fields = new Map<string, TypeShape>();
    let methods = new Map<string, usize>();
    for (const m of inner.members) {
      collectTypeMember(st, fileIndex, m, fields, methods);
    }
    const tid = st.typeDefs.length;
    st.typeDefs.push({
      name: inner.name,
      fileIndex,
      bases,
      fields,
      methods,
      aliasTarget: undefined,
    });
    st.visibleTypes[fileIndex]!.set(inner.name, tid);
    st.typeDefByNode[fileIndex]!.set(inner.start, tid);
    recordExports(inner.name, exported, reExports, tid, typeExports);
    return;
  }

  if (inner.kind === "typeAlias") {
    let bases: string[] = [];
    let fields = new Map<string, TypeShape>();
    let methods = new Map<string, usize>();
    let aliasTarget: TypeShape | undefined = undefined;
    const ty: Ref<TypeNode> = inner.type;
    if (ty.kind === "object") {
      for (const m of ty.members) {
        collectTypeMember(st, fileIndex, m, fields, methods);
      }
    } else if (ty.kind === "intersection") {
      for (const part of ty.types) {
        if (part.kind === "ref") {
          bases.push(part.name);
        } else if (part.kind === "object") {
          for (const m of part.members) {
            collectTypeMember(st, fileIndex, m, fields, methods);
          }
        }
      }
    } else {
      aliasTarget = buildTypeShape(st, fileIndex, stmt.start, ty);
    }
    const tid = st.typeDefs.length;
    st.typeDefs.push({
      name: inner.name,
      fileIndex,
      bases,
      fields,
      methods,
      aliasTarget,
    });
    st.visibleTypes[fileIndex]!.set(inner.name, tid);
    st.typeDefByNode[fileIndex]!.set(inner.start, tid);
    recordExports(inner.name, exported, reExports, tid, typeExports);
    return;
  }

  if (inner.kind === "class" && inner.name !== undefined) {
    let bases: string[] = [];
    if (inner.extends !== undefined) {
      const extExpr: Ref<Expr> = inner.extends!;
      if (extExpr.kind === "ident") bases.push(extExpr.name);
    }
    for (const impl of inner.implements) {
      if (impl.kind === "ref") bases.push(impl.name);
    }
    let fields = new Map<string, TypeShape>();
    let methods = new Map<string, usize>();
    for (const m of inner.members) {
      if (m.kind === "field" && typeof m.name === "string") {
        let fshape =
          m.type !== undefined
            ? buildTypeShape(st, fileIndex, m.start, m.type!)
            : emptyShape();
        if (fshape.numSlot < 0 && m.type === undefined) {
          fshape.numSlot = newFlowSlot(st, fileIndex) as i64;
        }
        fields.set(m.name, fshape);
      } else if (m.kind === "method" && typeof m.name === "string") {
        const fid = buildFuncSig(
          st,
          fileIndex,
          m.start,
          m.params,
          m.returnType,
        );
        methods.set(m.name, fid);
        st.funcSigByNode[fileIndex]!.set(m.start, fid);
      } else if (m.kind === "constructor") {
        const fid = buildFuncSig(st, fileIndex, m.start, m.params, undefined);
        methods.set("constructor", fid);
        st.funcSigByNode[fileIndex]!.set(m.start, fid);
      } else if (m.kind === "get" && typeof m.name === "string") {
        const fid = buildFuncSig(
          st,
          fileIndex,
          m.start,
          m.params,
          m.returnType,
        );
        methods.set(m.name, fid);
        st.funcSigByNode[fileIndex]!.set(m.start, fid);
        fields.set(m.name, cloneShape(st.funcSigs[fid]!.returnType));
      } else if (m.kind === "set" && typeof m.name === "string") {
        const fid = buildFuncSig(st, fileIndex, m.start, m.params, undefined);
        methods.set(m.name, fid);
        st.funcSigByNode[fileIndex]!.set(m.start, fid);
      }
    }
    const tid = st.typeDefs.length;
    st.typeDefs.push({
      name: inner.name!,
      fileIndex,
      bases,
      fields,
      methods,
      aliasTarget: undefined,
    });
    st.visibleTypes[fileIndex]!.set(inner.name!, tid);
    st.typeDefByNode[fileIndex]!.set(inner.start, tid);
    recordExports(inner.name!, exported, reExports, tid, typeExports);
    return;
  }

  if (inner.kind === "function" && inner.name !== "") {
    const fid = buildFuncSig(
      st,
      fileIndex,
      stmt.start,
      inner.params,
      inner.returnType,
    );
    st.visibleFuncs[fileIndex]!.set(inner.name, fid);
    st.funcSigByNode[fileIndex]!.set(inner.start, fid);
    recordExports(inner.name, exported, reExports, fid, funcExports);
    return;
  }

  if (inner.kind === "let") {
    for (const d of inner.declarations) {
      if (d.target.kind !== "ident") continue;
      const name = d.target.name;
      if (d.init !== undefined) {
        const fnInit: Ref<Expr> = d.init!;
        if (fnInit.kind === "arrow" || fnInit.kind === "function") {
          const fid = buildFuncSig(
            st,
            fileIndex,
            stmt.start,
            fnInit.params,
            fnInit.returnType,
          );
          st.visibleFuncs[fileIndex]!.set(name, fid);
          st.funcSigByNode[fileIndex]!.set(fnInit.start, fid);
          recordExports(name, exported, reExports, fid, funcExports);
          continue;
        }
      }
      let vshape =
        d.type !== undefined
          ? buildTypeShape(st, fileIndex, stmt.start, d.type!)
          : inferStaticInitShape(st, fileIndex, stmt.start, d.init);
      if (
        vshape.numSlot < 0 &&
        !vshape.isExplicitInt &&
        !vshape.isExplicitFloat &&
        !vshape.isExternal &&
        vshape.typeName === ""
      ) {
        vshape.numSlot = newFlowSlot(st, fileIndex) as i64;
      }
      st.visibleVars[fileIndex]!.set(name, cloneShape(vshape));
      recordVarExports(name, exported, reExports, vshape, varExports);
    }
  }
}

function collectTypeMember(
  st: Mut<AnalysisState>,
  fileIndex: usize,
  m: Ref<TypeMember>,
  fields: Mut<Map<string, TypeShape>>,
  methods: Mut<Map<string, usize>>,
): void {
  if (
    m.kind === "property" &&
    typeof m.name === "string" &&
    m.type !== undefined
  ) {
    fields.set(m.name, buildTypeShape(st, fileIndex, m.start, m.type!));
  } else if (m.kind === "method" && typeof m.name === "string") {
    const fid = buildFuncSig(st, fileIndex, m.start, m.params, m.returns);
    methods.set(m.name, fid);
  }
}

function buildFuncSig(
  st: Mut<AnalysisState>,
  fileIndex: usize,
  commentAt: usize,
  params: Ref<Param[]>,
  returnType: Ref<TypeNode | undefined>,
): usize {
  let paramShapes: TypeShape[] = [];
  for (const p of params) {
    if (p.pattern.kind === "ident" && p.pattern.name === "this") continue;
    let ps =
      p.type !== undefined
        ? buildTypeShape(st, fileIndex, commentAt, p.type!)
        : emptyShape();
    if (
      ps.numSlot < 0 &&
      p.type === undefined &&
      !ps.isExplicitInt &&
      !ps.isExplicitFloat
    ) {
      ps.numSlot = newFlowSlot(st, fileIndex) as i64;
    }
    paramShapes.push(ps);
  }
  const ret =
    returnType !== undefined
      ? buildTypeShape(st, fileIndex, commentAt, returnType!)
      : emptyShape();
  const fid = st.funcSigs.length;
  st.funcSigs.push({ fileIndex, params: paramShapes, returnType: ret });
  return fid;
}

function inferStaticInitShape(
  st: Mut<AnalysisState>,
  fileIndex: usize,
  commentAt: usize,
  init: Ref<Expr | undefined>,
): TypeShape {
  if (init === undefined) return emptyShape();
  const e: Ref<Expr> = init!;
  if (e.kind === "new" && e.callee.kind === "ident") {
    const cname = e.callee.name;
    if (cname === "Atomic") {
      if (e.typeArgs.length === 1) {
        return buildTypeShape(st, fileIndex, commentAt, e.typeArgs[0]!);
      }
      let s = emptyShape();
      s.isExplicitInt = true;
      return s;
    }
    if (cname === "Lock" || cname === "RwLock" || cname === "Cell") {
      if (e.typeArgs.length === 1) {
        return buildTypeShape(st, fileIndex, commentAt, e.typeArgs[0]!);
      }
      if (e.args !== undefined && e.args!.length >= 1) {
        return inferStaticInitShape(st, fileIndex, commentAt, e.args![0]!);
      }
      return emptyShape();
    }
    if (cname === "Map" && e.typeArgs.length === 2) {
      const k = buildTypeShape(st, fileIndex, commentAt, e.typeArgs[0]!);
      const v = buildTypeShape(st, fileIndex, commentAt, e.typeArgs[1]!);
      let s = emptyShape();
      s.keySlot = k.numSlot;
      s.valSlot = v.numSlot;
      s.valTypeName = v.typeName;
      return s;
    }
    if (cname === "Set" && e.typeArgs.length === 1) {
      const inner = buildTypeShape(st, fileIndex, commentAt, e.typeArgs[0]!);
      let s = emptyShape();
      s.elemSlot = inner.numSlot;
      s.elemTypeName = inner.typeName;
      return s;
    }
    let s = emptyShape();
    s.typeName = cname;
    return s;
  }
  return emptyShape();
}

function recordExports(
  name: string,
  exported: boolean,
  reExports: Ref<Map<string, string[]>>,
  id: usize,
  out: Mut<Map<string, usize>>,
): void {
  if (exported) out.set(name, id);
  const extra = reExports.get(name);
  if (extra !== undefined) {
    for (const en of extra) out.set(en, id);
  }
}

function recordVarExports(
  name: string,
  exported: boolean,
  reExports: Ref<Map<string, string[]>>,
  shape: Ref<TypeShape>,
  out: Mut<Map<string, TypeShape>>,
): void {
  if (exported) out.set(name, cloneShape(shape));
  const extra = reExports.get(name);
  if (extra !== undefined) {
    for (const en of extra) out.set(en, cloneShape(shape));
  }
}

function resolveImportTarget(
  baseDir: string,
  spec: string,
  pathToIndex: Ref<Map<string, usize>>,
): usize | undefined {
  if (!spec.startsWith(".")) return undefined;
  const direct = resolve(baseDir, spec);
  const hit = pathToIndex.get(direct);
  if (hit !== undefined) return hit!;
  const stripped = spec.replace(/\.(tsx|mts|ts|jsx|mjs|js|fsh)$/, "");
  const asFsh = resolve(baseDir, `${stripped}.fsh`);
  const hit2 = pathToIndex.get(asFsh);
  if (hit2 !== undefined) return hit2!;
  const asIndex = resolve(baseDir, stripped, "index.fsh");
  const hit3 = pathToIndex.get(asIndex);
  if (hit3 !== undefined) return hit3!;
  return undefined;
}

function resolveExportedId(
  fileIdx: usize,
  exportName: string,
  directExports: Ref<Map<string, usize>[]>,
  namedReExports: Ref<NamedReExportEdge[][]>,
  wildcardReExports: Ref<usize[][]>,
  visited: Mut<Set<string>>,
): usize | undefined {
  const key = `${fileIdx}:${exportName}`;
  if (visited.has(key)) return undefined;
  visited.add(key);

  const direct = directExports[fileIdx]!.get(exportName);
  if (direct !== undefined) return direct!;

  for (const edge of namedReExports[fileIdx]!) {
    if (edge.exportedName !== exportName) continue;
    const hit = resolveExportedId(
      edge.targetFile,
      edge.importedName,
      directExports,
      namedReExports,
      wildcardReExports,
      visited,
    );
    if (hit !== undefined) return hit!;
  }

  for (const targetFile of wildcardReExports[fileIdx]!) {
    const hit = resolveExportedId(
      targetFile,
      exportName,
      directExports,
      namedReExports,
      wildcardReExports,
      visited,
    );
    if (hit !== undefined) return hit!;
  }

  return undefined;
}

function resolveExportedVar(
  fileIdx: usize,
  exportName: string,
  directExports: Ref<Map<string, TypeShape>[]>,
  namedReExports: Ref<NamedReExportEdge[][]>,
  wildcardReExports: Ref<usize[][]>,
  visited: Mut<Set<string>>,
): TypeShape | undefined {
  const key = `${fileIdx}:${exportName}`;
  if (visited.has(key)) return undefined;
  visited.add(key);

  const direct = directExports[fileIdx]!.get(exportName);
  if (direct !== undefined) return cloneShape(direct!);

  for (const edge of namedReExports[fileIdx]!) {
    if (edge.exportedName !== exportName) continue;
    const hit = resolveExportedVar(
      edge.targetFile,
      edge.importedName,
      directExports,
      namedReExports,
      wildcardReExports,
      visited,
    );
    if (hit !== undefined) return hit!;
  }

  for (const targetFile of wildcardReExports[fileIdx]!) {
    const hit = resolveExportedVar(
      targetFile,
      exportName,
      directExports,
      namedReExports,
      wildcardReExports,
      visited,
    );
    if (hit !== undefined) return hit!;
  }

  return undefined;
}

function linkTypeInheritance(st: Mut<AnalysisState>): void {
  for (let tid: usize = 0; tid < st.typeDefs.length; tid++) {
    const fidx = st.typeDefs[tid]!.fileIndex;
    let bases: string[] = [];
    for (const b of st.typeDefs[tid]!.bases) bases.push(b);
    for (const baseName of bases) {
      const btid = st.visibleTypes[fidx]!.get(baseName);
      if (btid === undefined || btid! === tid) continue;
      // Link matching field slots
      let fieldNames: string[] = [];
      for (const [fn, _] of st.typeDefs[tid]!.fields) fieldNames.push(fn);
      for (const fn of fieldNames) {
        const bf = lookupTypeField(st, btid!, fn, new Set<usize>());
        if (bf === undefined) continue;
        const cf = cloneShape(st.typeDefs[tid]!.fields.get(fn)!);
        linkTypeShapes(st, cf, bf!);
      }
      // Link matching method signatures
      let methodNames: string[] = [];
      for (const [mn, _] of st.typeDefs[tid]!.methods) methodNames.push(mn);
      for (const mn of methodNames) {
        const bfid = lookupTypeMethod(st, btid!, mn, new Set<usize>());
        if (bfid === undefined) continue;
        const cfid = st.typeDefs[tid]!.methods.get(mn)!;
        const cParams = st.funcSigs[cfid]!.params.length;
        const bParams = st.funcSigs[bfid!]!.params.length;
        const n = cParams < bParams ? cParams : bParams;
        for (let pi: usize = 0; pi < n; pi++) {
          const cp = cloneShape(st.funcSigs[cfid]!.params[pi]!);
          const bp = cloneShape(st.funcSigs[bfid!]!.params[pi]!);
          linkTypeShapes(st, cp, bp);
        }
        const cr = cloneShape(st.funcSigs[cfid]!.returnType);
        const br = cloneShape(st.funcSigs[bfid!]!.returnType);
        linkTypeShapes(st, cr, br);
      }
    }
  }
}

function lookupTypeField(
  st: Ref<AnalysisState>,
  tid: usize,
  fieldName: string,
  visited: Mut<Set<usize>>,
): TypeShape | undefined {
  if (visited.has(tid)) return undefined;
  visited.add(tid);
  const td: Ref<TypeDef> = st.typeDefs[tid]!;
  const direct = td.fields.get(fieldName);
  if (direct !== undefined) return cloneShape(direct!);
  for (const baseName of td.bases) {
    const btid = st.visibleTypes[td.fileIndex]!.get(baseName);
    if (btid === undefined) continue;
    const hit = lookupTypeField(st, btid!, fieldName, visited);
    if (hit !== undefined) return hit!;
  }
  return undefined;
}

function lookupTypeMethod(
  st: Ref<AnalysisState>,
  tid: usize,
  methodName: string,
  visited: Mut<Set<usize>>,
): usize | undefined {
  if (visited.has(tid)) return undefined;
  visited.add(tid);
  const td: Ref<TypeDef> = st.typeDefs[tid]!;
  const direct = td.methods.get(methodName);
  if (direct !== undefined) return direct!;
  for (const baseName of td.bases) {
    const btid = st.visibleTypes[td.fileIndex]!.get(baseName);
    if (btid === undefined) continue;
    const hit = lookupTypeMethod(st, btid!, methodName, visited);
    if (hit !== undefined) return hit!;
  }
  return undefined;
}

function resolveTypeShape(
  st: Ref<AnalysisState>,
  fileIndex: usize,
  s: Ref<TypeShape>,
): TypeShape {
  if (s.typeName !== "" && s.numSlot < 0 && s.inlineId < 0) {
    const tid = st.visibleTypes[fileIndex]!.get(s.typeName);
    if (tid !== undefined) {
      const td: Ref<TypeDef> = st.typeDefs[tid!]!;
      if (td.aliasTarget !== undefined) return cloneShape(td.aliasTarget!);
    }
  }
  return cloneShape(s);
}

function linkTypeShapes(
  st: Mut<AnalysisState>,
  a: Ref<TypeShape>,
  b: Ref<TypeShape>,
): void {
  addEdge(st, a.numSlot, b.numSlot);
  addEdge(st, a.elemSlot, b.elemSlot);
  addEdge(st, a.keySlot, b.keySlot);
  addEdge(st, a.valSlot, b.valSlot);
  if (a.isExplicitInt) markInt(st, b.numSlot);
  if (b.isExplicitInt) markInt(st, a.numSlot);
  if (a.isExplicitFloat || a.isExternal) markFloat(st, b.numSlot);
  if (b.isExplicitFloat || b.isExternal) markFloat(st, a.numSlot);
}

function taintTypeDefFields(
  st: Mut<AnalysisState>,
  tid: usize,
  visited: Mut<Set<usize>>,
): void {
  if (visited.has(tid)) return;
  visited.add(tid);
  let fieldShapes: TypeShape[] = [];
  for (const [_, fs] of st.typeDefs[tid]!.fields) {
    fieldShapes.push(cloneShape(fs));
  }
  let bases: string[] = [];
  for (const b of st.typeDefs[tid]!.bases) bases.push(b);
  const fidx = st.typeDefs[tid]!.fileIndex;
  for (const fs of fieldShapes) {
    markFloat(st, fs.numSlot);
    markFloat(st, fs.elemSlot);
    markFloat(st, fs.keySlot);
    markFloat(st, fs.valSlot);
  }
  for (const baseName of bases) {
    const btid = st.visibleTypes[fidx]!.get(baseName);
    if (btid !== undefined) taintTypeDefFields(st, btid!, visited);
  }
}

function linkExprToShape(
  st: Mut<AnalysisState>,
  fileIndex: usize,
  info: Ref<ExprInfo>,
  rawTarget: Ref<TypeShape>,
): void {
  const target = resolveTypeShape(st, fileIndex, rawTarget);
  if (target.numSlot >= 0) {
    if (info.slot >= 0) addEdge(st, info.slot, target.numSlot);
    if (info.hasInt || info.shape.isExplicitInt) markInt(st, target.numSlot);
    if (info.hasFloat || info.shape.isExplicitFloat || info.shape.isExternal) {
      markFloat(st, target.numSlot);
    }
  }
  if (info.slot >= 0) {
    if (target.isExplicitInt) markInt(st, info.slot);
    if (target.isExplicitFloat || target.isExternal) markFloat(st, info.slot);
  }
  if (target.elemSlot >= 0) {
    if (info.shape.elemSlot >= 0) {
      addEdge(st, info.shape.elemSlot, target.elemSlot);
    }
    if (info.shape.isExternal) markFloat(st, target.elemSlot);
  }
  if (target.keySlot >= 0 && info.shape.keySlot >= 0) {
    addEdge(st, info.shape.keySlot, target.keySlot);
  }
  if (target.valSlot >= 0) {
    if (info.shape.valSlot >= 0) {
      addEdge(st, info.shape.valSlot, target.valSlot);
    }
    if (info.shape.isExternal) markFloat(st, target.valSlot);
  }
  // If an external/JSON value flows into a struct/interface type, taint all its numeric fields.
  if (info.shape.isExternal) {
    if (target.typeName !== "") {
      const tid = st.visibleTypes[fileIndex]!.get(target.typeName);
      if (tid !== undefined) taintTypeDefFields(st, tid!, new Set<usize>());
    }
    if (target.inlineId >= 0) {
      let fieldShapes: TypeShape[] = [];
      for (const [_, fs] of st.inlineObjects[target.inlineId as usize]!) {
        fieldShapes.push(cloneShape(fs));
      }
      for (const fs of fieldShapes) {
        markFloat(st, fs.numSlot);
        markFloat(st, fs.elemSlot);
      }
    }
  }
}

function lookupScopeVar(
  scopes: Ref<Map<string, TypeShape>[]>,
  name: string,
): TypeShape | undefined {
  let i: i64 = (scopes.length as i64) - 1;
  while (i >= 0) {
    const hit = scopes[i as usize]!.get(name);
    if (hit !== undefined) return cloneShape(hit!);
    i--;
  }
  return undefined;
}

function walkTopStmt(
  st: Mut<AnalysisState>,
  fileIndex: usize,
  stmt: Ref<Stmt>,
  scopes: Mut<Map<string, TypeShape>[]>,
): void {
  const inner: Ref<Stmt> =
    stmt.kind === "export"
      ? stmt.body
      : stmt.kind === "exportDefault" && stmt.declaration !== undefined
        ? stmt.declaration!
        : stmt;

  if (inner.kind === "function") {
    if (inner.body === undefined) return;
    const fid = st.funcSigByNode[fileIndex]!.get(inner.start);
    walkFunctionBody(st, fileIndex, inner.params, inner.body!, fid, -1, scopes);
    return;
  }

  if (inner.kind === "class") {
    const tid = st.typeDefByNode[fileIndex]!.get(inner.start);
    const classId: i64 = tid === undefined ? -1 : (tid! as i64);
    for (const m of inner.members) {
      if (m.kind === "field" && m.init !== undefined) {
        let expected = emptyShape();
        if (classId >= 0 && typeof m.name === "string") {
          const fs = st.typeDefs[classId as usize]!.fields.get(m.name);
          if (fs !== undefined) expected = cloneShape(fs!);
        }
        const info = evalExpr(
          st,
          fileIndex,
          m.init!,
          scopes,
          undefined,
          classId,
          expected,
        );
        linkExprToShape(st, fileIndex, info, expected);
      } else if (
        (m.kind === "method" ||
          m.kind === "constructor" ||
          m.kind === "get" ||
          m.kind === "set") &&
        m.body !== undefined
      ) {
        const fid = st.funcSigByNode[fileIndex]!.get(m.start);
        walkFunctionBody(
          st,
          fileIndex,
          m.params,
          m.body!,
          fid,
          classId,
          scopes,
        );
      }
    }
    return;
  }

  if (inner.kind === "let") {
    for (const d of inner.declarations) {
      if (d.target.kind === "ident") {
        const name = d.target.name;
        if (d.init !== undefined) {
          const fnInit: Ref<Expr> = d.init!;
          if (fnInit.kind === "arrow" || fnInit.kind === "function") {
            const fid = st.funcSigByNode[fileIndex]!.get(fnInit.start);
            if (fnInit.kind === "arrow") {
              walkArrowBody(st, fileIndex, fnInit, fid, -1, scopes);
            } else if (fnInit.kind === "function") {
              walkFunctionBody(
                st,
                fileIndex,
                fnInit.params,
                fnInit.body,
                fid,
                -1,
                scopes,
              );
            }
            continue;
          }
        }
        if (d.init !== undefined) {
          const existing =
            lookupScopeVar(scopes, name) ??
            (d.type !== undefined
              ? buildTypeShape(st, fileIndex, stmt.start, d.type!)
              : emptyShape());
          const info = evalExpr(
            st,
            fileIndex,
            d.init!,
            scopes,
            undefined,
            -1,
            existing,
          );
          linkExprToShape(st, fileIndex, info, existing);
          if (d.type === undefined) {
            const merged = mergeInferredShape(existing, info);
            scopes[scopes.length - 1]!.set(name, merged);
          }
        }
      } else if (d.init !== undefined) {
        const info = evalExpr(
          st,
          fileIndex,
          d.init!,
          scopes,
          undefined,
          -1,
          undefined,
        );
        bindPattern(st, fileIndex, d.target, info.shape, scopes);
      }
    }
    return;
  }

  walkStmt(st, fileIndex, inner, scopes, undefined, -1);
}

function walkFunctionBody(
  st: Mut<AnalysisState>,
  fileIndex: usize,
  params: Ref<Param[]>,
  body: Ref<Stmt[]>,
  fid: usize | undefined,
  classId: i64,
  scopes: Mut<Map<string, TypeShape>[]>,
): void {
  let local = new Map<string, TypeShape>();
  let pi: usize = 0;
  for (const p of params) {
    if (p.pattern.kind === "ident" && p.pattern.name === "this") continue;
    let ps = emptyShape();
    if (fid !== undefined && pi < st.funcSigs[fid!]!.params.length) {
      ps = cloneShape(st.funcSigs[fid!]!.params[pi]!);
    } else if (p.type !== undefined) {
      ps = buildTypeShape(st, fileIndex, p.start, p.type!);
    } else {
      ps.numSlot = newFlowSlot(st, fileIndex) as i64;
    }
    if (p.default !== undefined) {
      const defInfo = evalExpr(
        st,
        fileIndex,
        p.default!,
        scopes,
        undefined,
        classId,
        ps,
      );
      linkExprToShape(st, fileIndex, defInfo, ps);
    }
    bindPatternInto(st, fileIndex, p.pattern, ps, local);
    pi++;
  }
  scopes.push(local);
  const ret =
    fid !== undefined ? cloneShape(st.funcSigs[fid!]!.returnType) : undefined;
  walkBlock(st, fileIndex, body, scopes, ret, classId);
  scopes.pop();
}

function walkArrowBody(
  st: Mut<AnalysisState>,
  fileIndex: usize,
  arrow: Ref<Expr>,
  fid: usize | undefined,
  classId: i64,
  scopes: Mut<Map<string, TypeShape>[]>,
): void {
  if (arrow.kind !== "arrow") return;
  let local = new Map<string, TypeShape>();
  let pi: usize = 0;
  for (const p of arrow.params) {
    if (p.pattern.kind === "ident" && p.pattern.name === "this") continue;
    let ps = emptyShape();
    if (fid !== undefined && pi < st.funcSigs[fid!]!.params.length) {
      ps = cloneShape(st.funcSigs[fid!]!.params[pi]!);
    } else if (p.type !== undefined) {
      ps = buildTypeShape(st, fileIndex, p.start, p.type!);
    } else {
      ps.numSlot = newFlowSlot(st, fileIndex) as i64;
    }
    bindPatternInto(st, fileIndex, p.pattern, ps, local);
    pi++;
  }
  scopes.push(local);
  const ret =
    fid !== undefined ? cloneShape(st.funcSigs[fid!]!.returnType) : undefined;
  if (Array.isArray(arrow.body)) {
    walkBlock(st, fileIndex, arrow.body, scopes, ret, classId);
  } else {
    const info = evalExpr(st, fileIndex, arrow.body, scopes, ret, classId, ret);
    if (ret !== undefined) linkExprToShape(st, fileIndex, info, ret!);
  }
  scopes.pop();
}

function walkBlock(
  st: Mut<AnalysisState>,
  fileIndex: usize,
  stmts: Ref<Stmt[]>,
  scopes: Mut<Map<string, TypeShape>[]>,
  ret: Ref<TypeShape | undefined>,
  classId: i64,
): void {
  scopes.push(new Map<string, TypeShape>());
  for (const s of stmts) {
    walkStmt(st, fileIndex, s, scopes, ret, classId);
  }
  scopes.pop();
}

function walkStmt(
  st: Mut<AnalysisState>,
  fileIndex: usize,
  stmt: Ref<Stmt>,
  scopes: Mut<Map<string, TypeShape>[]>,
  ret: Ref<TypeShape | undefined>,
  classId: i64,
): void {
  switch (stmt.kind) {
    case "expr":
      evalExpr(st, fileIndex, stmt.expr, scopes, ret, classId, undefined);
      return;
    case "let": {
      for (const d of stmt.declarations) {
        let declShape =
          d.type !== undefined
            ? buildTypeShape(st, fileIndex, stmt.start, d.type!)
            : emptyShape();
        if (d.init !== undefined) {
          const expected =
            d.type !== undefined ? cloneShape(declShape) : undefined;
          const info = evalExpr(
            st,
            fileIndex,
            d.init!,
            scopes,
            ret,
            classId,
            expected,
          );
          if (d.type !== undefined) {
            linkExprToShape(st, fileIndex, info, declShape);
          } else {
            let slotId: i64 = info.slot;
            if (
              slotId < 0 &&
              (info.hasInt ||
                info.hasFloat ||
                info.shape.isExplicitInt ||
                info.shape.isExplicitFloat)
            ) {
              slotId = newFlowSlot(st, fileIndex) as i64;
              if (info.hasInt || info.shape.isExplicitInt) markInt(st, slotId);
              if (
                info.hasFloat ||
                info.shape.isExplicitFloat ||
                info.shape.isExternal
              ) {
                markFloat(st, slotId);
              }
            }
            declShape = mergeInferredShape(info.shape, {
              slot: slotId,
              hasInt: info.hasInt,
              hasFloat: info.hasFloat,
              shape: cloneShape(info.shape),
            });
          }
        } else if (d.type === undefined) {
          declShape.numSlot = newFlowSlot(st, fileIndex) as i64;
        }
        bindPattern(st, fileIndex, d.target, declShape, scopes);
      }
      return;
    }
    case "return": {
      if (stmt.value !== undefined) {
        const info = evalExpr(
          st,
          fileIndex,
          stmt.value!,
          scopes,
          ret,
          classId,
          ret,
        );
        if (ret !== undefined) linkExprToShape(st, fileIndex, info, ret!);
      }
      return;
    }
    case "if":
      evalExpr(st, fileIndex, stmt.cond, scopes, ret, classId, undefined);
      walkBlock(st, fileIndex, stmt.then, scopes, ret, classId);
      if (stmt.else !== undefined) {
        walkBlock(st, fileIndex, stmt.else!, scopes, ret, classId);
      }
      return;
    case "while":
      evalExpr(st, fileIndex, stmt.cond, scopes, ret, classId, undefined);
      walkBlock(st, fileIndex, stmt.body, scopes, ret, classId);
      return;
    case "doWhile":
      walkBlock(st, fileIndex, stmt.body, scopes, ret, classId);
      evalExpr(st, fileIndex, stmt.cond, scopes, ret, classId, undefined);
      return;
    case "for": {
      scopes.push(new Map<string, TypeShape>());
      if (stmt.init !== undefined) {
        walkStmt(st, fileIndex, stmt.init!, scopes, ret, classId);
      }
      if (stmt.test !== undefined) {
        evalExpr(st, fileIndex, stmt.test!, scopes, ret, classId, undefined);
      }
      if (stmt.update !== undefined) {
        evalExpr(st, fileIndex, stmt.update!, scopes, ret, classId, undefined);
      }
      walkBlock(st, fileIndex, stmt.body, scopes, ret, classId);
      scopes.pop();
      return;
    }
    case "forOf":
    case "forIn": {
      const rightInfo = evalExpr(
        st,
        fileIndex,
        stmt.right,
        scopes,
        ret,
        classId,
        undefined,
      );
      let elemShape = emptyShape();
      if (stmt.kind === "forOf") {
        elemShape.numSlot = rightInfo.shape.elemSlot;
        elemShape.typeName = rightInfo.shape.elemTypeName;
        elemShape.inlineId = rightInfo.shape.inlineId;
        elemShape.isExternal = rightInfo.shape.isExternal;
      }
      scopes.push(new Map<string, TypeShape>());
      if (stmt.left.kind === "let") {
        for (const d of stmt.left.declarations) {
          if (d.type !== undefined) {
            const explicit = buildTypeShape(st, fileIndex, stmt.start, d.type!);
            linkTypeShapes(st, elemShape, explicit);
            bindPattern(st, fileIndex, d.target, explicit, scopes);
          } else {
            bindPattern(st, fileIndex, d.target, elemShape, scopes);
          }
        }
      }
      walkBlock(st, fileIndex, stmt.body, scopes, ret, classId);
      scopes.pop();
      return;
    }
    case "switch":
      evalExpr(
        st,
        fileIndex,
        stmt.discriminant,
        scopes,
        ret,
        classId,
        undefined,
      );
      for (const c of stmt.cases) {
        if (c.test !== undefined) {
          evalExpr(st, fileIndex, c.test!, scopes, ret, classId, undefined);
        }
        walkBlock(st, fileIndex, c.body, scopes, ret, classId);
      }
      return;
    case "try":
      walkBlock(st, fileIndex, stmt.block, scopes, ret, classId);
      if (stmt.handler !== undefined) {
        walkBlock(st, fileIndex, stmt.handler!, scopes, ret, classId);
      }
      if (stmt.finalizer !== undefined) {
        walkBlock(st, fileIndex, stmt.finalizer!, scopes, ret, classId);
      }
      return;
    case "block":
      walkBlock(st, fileIndex, stmt.body, scopes, ret, classId);
      return;
    case "throw":
      evalExpr(st, fileIndex, stmt.value, scopes, ret, classId, undefined);
      return;
    case "labeled":
      walkStmt(st, fileIndex, stmt.body, scopes, ret, classId);
      return;
    case "function": {
      if (stmt.body === undefined) return;
      const fid = buildFuncSig(
        st,
        fileIndex,
        stmt.start,
        stmt.params,
        stmt.returnType,
      );
      if (stmt.name !== "") st.visibleFuncs[fileIndex]!.set(stmt.name, fid);
      walkFunctionBody(
        st,
        fileIndex,
        stmt.params,
        stmt.body!,
        fid,
        classId,
        scopes,
      );
      return;
    }
    default:
      return;
  }
}

function mergeInferredShape(
  base: Ref<TypeShape>,
  info: Ref<ExprInfo>,
): TypeShape {
  let out = cloneShape(base);
  if (out.numSlot < 0 && info.slot >= 0) out.numSlot = info.slot;
  if (out.elemSlot < 0 && info.shape.elemSlot >= 0) {
    out.elemSlot = info.shape.elemSlot;
  }
  if (out.keySlot < 0 && info.shape.keySlot >= 0) {
    out.keySlot = info.shape.keySlot;
  }
  if (out.valSlot < 0 && info.shape.valSlot >= 0) {
    out.valSlot = info.shape.valSlot;
  }
  if (out.typeName === "" && info.shape.typeName !== "") {
    out.typeName = info.shape.typeName;
  }
  if (out.elemTypeName === "" && info.shape.elemTypeName !== "") {
    out.elemTypeName = info.shape.elemTypeName;
  }
  if (out.valTypeName === "" && info.shape.valTypeName !== "") {
    out.valTypeName = info.shape.valTypeName;
  }
  if (out.inlineId < 0 && info.shape.inlineId >= 0) {
    out.inlineId = info.shape.inlineId;
  }
  if (info.shape.isExplicitInt) out.isExplicitInt = true;
  if (info.shape.isExplicitFloat) out.isExplicitFloat = true;
  if (info.shape.isExternal) out.isExternal = true;
  return out;
}

function bindPattern(
  st: Mut<AnalysisState>,
  fileIndex: usize,
  pat: Ref<Pattern>,
  shape: Ref<TypeShape>,
  scopes: Mut<Map<string, TypeShape>[]>,
): void {
  bindPatternInto(st, fileIndex, pat, shape, scopes[scopes.length - 1]!);
}

function bindPatternInto(
  st: Mut<AnalysisState>,
  fileIndex: usize,
  pat: Ref<Pattern>,
  shape: Ref<TypeShape>,
  scope: Mut<Map<string, TypeShape>>,
): void {
  switch (pat.kind) {
    case "ident":
      scope.set(pat.name, cloneShape(shape));
      return;
    case "default":
      bindPatternInto(st, fileIndex, pat.target, shape, scope);
      return;
    case "object": {
      for (const prop of pat.props) {
        if (typeof prop.key !== "string") continue;
        let fshape = emptyShape();
        if (shape.isExternal) {
          fshape = externalShape();
        } else if (shape.typeName !== "") {
          const tid = st.visibleTypes[fileIndex]!.get(shape.typeName);
          if (tid !== undefined) {
            const hit = lookupTypeField(st, tid!, prop.key, new Set<usize>());
            if (hit !== undefined) fshape = hit!;
          }
        } else if (shape.inlineId >= 0) {
          const hit = st.inlineObjects[shape.inlineId as usize]!.get(prop.key);
          if (hit !== undefined) fshape = cloneShape(hit!);
        }
        bindPatternInto(st, fileIndex, prop.value, fshape, scope);
      }
      return;
    }
    case "array": {
      let elem = emptyShape();
      elem.numSlot = shape.elemSlot;
      elem.typeName = shape.elemTypeName;
      elem.isExternal = shape.isExternal;
      for (const el of pat.elements) {
        if (el !== undefined) bindPatternInto(st, fileIndex, el!, elem, scope);
      }
      return;
    }
    default:
      return;
  }
}

function emptyInfo(): ExprInfo {
  return { slot: -1, hasInt: false, hasFloat: false, shape: emptyShape() };
}

function intInfo(): ExprInfo {
  return { slot: -1, hasInt: true, hasFloat: false, shape: emptyShape() };
}

function floatInfo(): ExprInfo {
  return { slot: -1, hasInt: false, hasFloat: true, shape: emptyShape() };
}

function externalInfo(): ExprInfo {
  return { slot: -1, hasInt: false, hasFloat: true, shape: externalShape() };
}

function infoFromShape(s: Ref<TypeShape>): ExprInfo {
  return {
    slot: s.numSlot,
    hasInt: s.isExplicitInt,
    hasFloat: s.isExplicitFloat || s.isExternal,
    shape: cloneShape(s),
  };
}

function evalExpr(
  st: Mut<AnalysisState>,
  fileIndex: usize,
  e: Ref<Expr>,
  scopes: Mut<Map<string, TypeShape>[]>,
  ret: Ref<TypeShape | undefined>,
  classId: i64,
  expected: Ref<TypeShape | undefined>,
): ExprInfo {
  switch (e.kind) {
    case "int":
    case "bigint":
      return intInfo();
    case "float":
      return floatInfo();
    case "ident": {
      if (e.name === "envConfig" || e.name === "process") {
        return externalInfo();
      }
      const vs = lookupScopeVar(scopes, e.name);
      if (vs !== undefined) return infoFromShape(vs!);
      return emptyInfo();
    }
    case "this": {
      if (classId >= 0) {
        let s = emptyShape();
        s.typeName = st.typeDefs[classId as usize]!.name;
        return infoFromShape(s);
      }
      return emptyInfo();
    }
    case "unary": {
      const inner = evalExpr(
        st,
        fileIndex,
        e.operand,
        scopes,
        ret,
        classId,
        e.op === "await" ? expected : undefined,
      );
      if (e.op === "await") return inner;
      if (e.op === "-" || e.op === "+") return inner;
      if (e.op === "~") return intInfo();
      return emptyInfo();
    }
    case "update": {
      const inner = evalExpr(
        st,
        fileIndex,
        e.operand,
        scopes,
        ret,
        classId,
        undefined,
      );
      if (inner.slot >= 0) markInt(st, inner.slot);
      return {
        slot: inner.slot,
        hasInt: true,
        hasFloat: inner.hasFloat,
        shape: inner.shape,
      };
    }
    case "nonNull":
      return evalExpr(st, fileIndex, e.expr, scopes, ret, classId, expected);
    case "as":
    case "satisfies": {
      const targetShape = buildTypeShape(st, fileIndex, e.start, e.type);
      const inner = evalExpr(
        st,
        fileIndex,
        e.expr,
        scopes,
        ret,
        classId,
        targetShape,
      );
      linkExprToShape(st, fileIndex, inner, targetShape);
      return {
        slot: targetShape.numSlot >= 0 ? targetShape.numSlot : inner.slot,
        hasInt: inner.hasInt || targetShape.isExplicitInt,
        hasFloat:
          inner.hasFloat ||
          targetShape.isExplicitFloat ||
          targetShape.isExternal,
        shape: targetShape,
      };
    }
    case "member": {
      if (e.name === "length" || e.name === "size") {
        evalExpr(st, fileIndex, e.object, scopes, ret, classId, undefined);
        return intInfo();
      }
      if (e.object.kind === "ident" && e.object.name === "Math") {
        if (FLOAT_MATH_PROPS.has(e.name)) return floatInfo();
        return emptyInfo();
      }
      if (
        e.object.kind === "ident" &&
        e.object.name === "process" &&
        e.name === "env"
      ) {
        return externalInfo();
      }
      const obj = evalExpr(
        st,
        fileIndex,
        e.object,
        scopes,
        ret,
        classId,
        undefined,
      );
      if (obj.shape.isExternal) return externalInfo();
      if (obj.shape.typeName !== "") {
        const tid = st.visibleTypes[fileIndex]!.get(obj.shape.typeName);
        if (tid !== undefined) {
          const fs = lookupTypeField(st, tid!, e.name, new Set<usize>());
          if (fs !== undefined) return infoFromShape(fs!);
        }
      }
      if (obj.shape.inlineId >= 0) {
        const fs = st.inlineObjects[obj.shape.inlineId as usize]!.get(e.name);
        if (fs !== undefined) return infoFromShape(fs!);
      }
      return emptyInfo();
    }
    case "index": {
      const obj = evalExpr(
        st,
        fileIndex,
        e.object,
        scopes,
        ret,
        classId,
        undefined,
      );
      const idx = evalExpr(
        st,
        fileIndex,
        e.index,
        scopes,
        ret,
        classId,
        undefined,
      );
      if (obj.shape.isExternal) return externalInfo();
      if (obj.shape.keySlot >= 0) {
        let keyShape = emptyShape();
        keyShape.numSlot = obj.shape.keySlot;
        linkExprToShape(st, fileIndex, idx, keyShape);
      }
      if (obj.shape.elemSlot >= 0 || obj.shape.elemTypeName !== "") {
        let s = emptyShape();
        s.numSlot = obj.shape.elemSlot;
        s.typeName = obj.shape.elemTypeName;
        s.inlineId = obj.shape.inlineId;
        return infoFromShape(s);
      }
      if (obj.shape.valSlot >= 0 || obj.shape.valTypeName !== "") {
        let s = emptyShape();
        s.numSlot = obj.shape.valSlot;
        s.typeName = obj.shape.valTypeName;
        return infoFromShape(s);
      }
      return emptyInfo();
    }
    case "assign": {
      const target = evalExpr(
        st,
        fileIndex,
        e.target,
        scopes,
        ret,
        classId,
        undefined,
      );
      const val = evalExpr(
        st,
        fileIndex,
        e.value,
        scopes,
        ret,
        classId,
        target.shape,
      );
      if (e.op === "/=") {
        markFloat(st, target.slot);
        markFloat(st, val.slot);
        return floatInfo();
      }
      linkExprToShape(st, fileIndex, val, target.shape);
      if (target.slot >= 0) {
        if (val.slot >= 0) addEdge(st, target.slot, val.slot);
        if (val.hasInt) markInt(st, target.slot);
        if (val.hasFloat) markFloat(st, target.slot);
      }
      return {
        slot: target.slot >= 0 ? target.slot : val.slot,
        hasInt: target.hasInt || val.hasInt,
        hasFloat: target.hasFloat || val.hasFloat,
        shape: target.shape,
      };
    }
    case "binary": {
      const left = evalExpr(
        st,
        fileIndex,
        e.left,
        scopes,
        ret,
        classId,
        undefined,
      );
      const right = evalExpr(
        st,
        fileIndex,
        e.right,
        scopes,
        ret,
        classId,
        undefined,
      );
      if (e.op === "/") {
        markFloat(st, left.slot);
        markFloat(st, right.slot);
        return floatInfo();
      }
      if (
        e.op === "|" ||
        e.op === "&" ||
        e.op === "^" ||
        e.op === "<<" ||
        e.op === ">>" ||
        e.op === ">>>"
      ) {
        return intInfo();
      }
      if (e.op === "-" || e.op === "*" || e.op === "%" || e.op === "**") {
        return combineNumericPair(st, fileIndex, left, right);
      }
      if (e.op === "+") {
        if (
          e.left.kind === "string" ||
          e.right.kind === "string" ||
          e.left.kind === "template" ||
          e.right.kind === "template"
        ) {
          return emptyInfo();
        }
        return combineNumericPair(st, fileIndex, left, right);
      }
      if (
        e.op === "===" ||
        e.op === "!==" ||
        e.op === "==" ||
        e.op === "!=" ||
        e.op === "<" ||
        e.op === "<=" ||
        e.op === ">" ||
        e.op === ">="
      ) {
        if (
          !isNonNumericLiteral(e.left) &&
          !isNonNumericLiteral(e.right) &&
          (isNumericInfo(left) || isNumericInfo(right))
        ) {
          combineNumericPair(st, fileIndex, left, right);
        }
        return emptyInfo();
      }
      if (e.op === "??" || e.op === "||") {
        if (isNumericInfo(left) || isNumericInfo(right)) {
          return combineNumericPair(st, fileIndex, left, right);
        }
        return left;
      }
      return emptyInfo();
    }
    case "conditional": {
      evalExpr(st, fileIndex, e.cond, scopes, ret, classId, undefined);
      const t = evalExpr(st, fileIndex, e.then, scopes, ret, classId, expected);
      const f = evalExpr(st, fileIndex, e.else, scopes, ret, classId, expected);
      if (isNumericInfo(t) || isNumericInfo(f)) {
        return combineNumericPair(st, fileIndex, t, f);
      }
      return t;
    }
    case "object": {
      let expTypeId: i64 = -1;
      let expInlineId: i64 = -1;
      if (expected !== undefined) {
        if (expected!.typeName !== "") {
          const tid = st.visibleTypes[fileIndex]!.get(expected!.typeName);
          if (tid !== undefined) expTypeId = tid! as i64;
        }
        if (expected!.inlineId >= 0) expInlineId = expected!.inlineId;
      }
      let inferredFields = new Map<string, TypeShape>();
      for (const prop of e.props) {
        if (prop.kind === "property" && typeof prop.key === "string") {
          let fieldExp: TypeShape | undefined = undefined;
          if (expTypeId >= 0) {
            fieldExp = lookupTypeField(
              st,
              expTypeId as usize,
              prop.key,
              new Set<usize>(),
            );
          } else if (expInlineId >= 0) {
            const hit = st.inlineObjects[expInlineId as usize]!.get(prop.key);
            if (hit !== undefined) fieldExp = cloneShape(hit!);
          }
          const val = evalExpr(
            st,
            fileIndex,
            prop.value,
            scopes,
            ret,
            classId,
            fieldExp,
          );
          if (fieldExp !== undefined) {
            linkExprToShape(st, fileIndex, val, fieldExp!);
          }
          inferredFields.set(prop.key, shapeFromExprInfo(st, fileIndex, val));
        } else if (prop.kind === "shorthand") {
          let fieldExp: TypeShape | undefined = undefined;
          if (expTypeId >= 0) {
            fieldExp = lookupTypeField(
              st,
              expTypeId as usize,
              prop.name,
              new Set<usize>(),
            );
          } else if (expInlineId >= 0) {
            const hit = st.inlineObjects[expInlineId as usize]!.get(prop.name);
            if (hit !== undefined) fieldExp = cloneShape(hit!);
          }
          const vs = lookupScopeVar(scopes, prop.name);
          const val = vs !== undefined ? infoFromShape(vs!) : emptyInfo();
          if (fieldExp !== undefined) {
            linkExprToShape(st, fileIndex, val, fieldExp!);
          }
          inferredFields.set(prop.name, shapeFromExprInfo(st, fileIndex, val));
        } else if (prop.kind === "spread") {
          const sp = evalExpr(
            st,
            fileIndex,
            prop.value,
            scopes,
            ret,
            classId,
            expected,
          );
          if (expected !== undefined) {
            linkExprToShape(st, fileIndex, sp, expected!);
          }
        }
      }
      let s = emptyShape();
      if (expected !== undefined && expected!.typeName !== "") {
        s.typeName = expected!.typeName;
      }
      if (inferredFields.size > 0) {
        const id = st.inlineObjects.length;
        st.inlineObjects.push(inferredFields);
        s.inlineId = id as i64;
      }
      return infoFromShape(s);
    }
    case "array": {
      let elemSlot: i64 =
        expected !== undefined && expected!.elemSlot >= 0
          ? expected!.elemSlot
          : (newFlowSlot(st, fileIndex) as i64);
      let elemExpected: TypeShape | undefined = undefined;
      if (expected !== undefined && expected!.elemTypeName !== "") {
        let es = emptyShape();
        es.typeName = expected!.elemTypeName;
        elemExpected = es;
      } else {
        let es = emptyShape();
        es.numSlot = elemSlot;
        elemExpected = es;
      }
      for (const el of e.elements) {
        if (el === undefined) continue;
        const info = evalExpr(
          st,
          fileIndex,
          el!,
          scopes,
          ret,
          classId,
          elemExpected,
        );
        if (elemExpected !== undefined) {
          linkExprToShape(st, fileIndex, info, elemExpected!);
        }
      }
      let s = emptyShape();
      s.elemSlot = elemSlot;
      if (expected !== undefined) s.elemTypeName = expected!.elemTypeName;
      return infoFromShape(s);
    }
    case "new": {
      let cname = e.callee.kind === "ident" ? e.callee.name : "";
      if (cname === "Atomic") {
        if (e.args !== undefined) {
          for (const a of e.args!) {
            evalExpr(st, fileIndex, a, scopes, ret, classId, undefined);
          }
        }
        if (e.typeArgs.length === 1) {
          const inner = buildTypeShape(st, fileIndex, e.start, e.typeArgs[0]!);
          return infoFromShape(inner);
        }
        let s = emptyShape();
        s.isExplicitInt = true;
        return infoFromShape(s);
      }
      if (cname === "Lock" || cname === "RwLock" || cname === "Cell") {
        let innerShape =
          e.typeArgs.length === 1
            ? buildTypeShape(st, fileIndex, e.start, e.typeArgs[0]!)
            : undefined;
        let argInfo = emptyInfo();
        if (e.args !== undefined && e.args!.length >= 1) {
          argInfo = evalExpr(
            st,
            fileIndex,
            e.args![0]!,
            scopes,
            ret,
            classId,
            innerShape,
          );
          if (innerShape !== undefined) {
            linkExprToShape(st, fileIndex, argInfo, innerShape!);
          }
        }
        return innerShape !== undefined ? infoFromShape(innerShape!) : argInfo;
      }
      if (cname !== "") {
        const tid = st.visibleTypes[fileIndex]!.get(cname);
        if (tid !== undefined && e.args !== undefined) {
          const ctorId = lookupTypeMethod(
            st,
            tid!,
            "constructor",
            new Set<usize>(),
          );
          if (ctorId !== undefined) {
            evalCallArgs(st, fileIndex, e.args!, ctorId!, scopes, ret, classId);
          } else {
            for (const a of e.args!) {
              evalExpr(st, fileIndex, a, scopes, ret, classId, undefined);
            }
          }
        } else if (e.args !== undefined) {
          for (const a of e.args!) {
            evalExpr(st, fileIndex, a, scopes, ret, classId, undefined);
          }
        }
        let s = emptyShape();
        s.typeName = cname;
        return infoFromShape(s);
      }
      return emptyInfo();
    }
    case "call":
      return evalCallExpr(st, fileIndex, e, scopes, ret, classId, expected);
    case "arrow": {
      walkArrowBody(st, fileIndex, e, undefined, classId, scopes);
      return emptyInfo();
    }
    case "function": {
      walkFunctionBody(
        st,
        fileIndex,
        e.params,
        e.body,
        undefined,
        classId,
        scopes,
      );
      return emptyInfo();
    }
    case "template": {
      for (const ex of e.exprs) {
        evalExpr(st, fileIndex, ex, scopes, ret, classId, undefined);
      }
      return emptyInfo();
    }
    case "spread":
      return evalExpr(st, fileIndex, e.value, scopes, ret, classId, expected);
    default:
      return emptyInfo();
  }
}

function evalCallExpr(
  st: Mut<AnalysisState>,
  fileIndex: usize,
  e: Ref<Expr>,
  scopes: Mut<Map<string, TypeShape>[]>,
  ret: Ref<TypeShape | undefined>,
  classId: i64,
  expected: Ref<TypeShape | undefined>,
): ExprInfo {
  if (e.kind !== "call") return emptyInfo();
  const callee: Ref<Expr> = e.callee;

  // Bare builtin calls
  if (callee.kind === "ident") {
    const fn = callee.name;
    if (fn === "parseInt") {
      for (const a of e.args) {
        evalExpr(st, fileIndex, a, scopes, ret, classId, undefined);
      }
      return intInfo();
    }
    if (fn === "parseFloat" || fn === "Number") {
      for (const a of e.args) {
        evalExpr(st, fileIndex, a, scopes, ret, classId, undefined);
      }
      return floatInfo();
    }
    const fid = st.visibleFuncs[fileIndex]!.get(fn);
    if (fid !== undefined) {
      evalCallArgs(st, fileIndex, e.args, fid!, scopes, ret, classId);
      return infoFromShape(st.funcSigs[fid!]!.returnType);
    }
    const vs = lookupScopeVar(scopes, fn);
    for (const a of e.args) {
      evalExpr(st, fileIndex, a, scopes, ret, classId, undefined);
    }
    if (vs !== undefined && vs!.isExternal) return externalInfo();
    return emptyInfo();
  }

  // Member calls: Math.*, Date.*, JSON.*, Number.*, Atomic.*, Lock.update, array/Map/Set, methods
  if (callee.kind === "member") {
    const mname = callee.name;
    if (callee.object.kind === "ident") {
      const objName = callee.object.name;
      if (objName === "Math") {
        if (INT_MATH_METHODS.has(mname)) {
          for (const a of e.args) {
            evalExpr(st, fileIndex, a, scopes, ret, classId, undefined);
          }
          return intInfo();
        }
        if (FLOAT_MATH_METHODS.has(mname)) {
          for (const a of e.args) {
            evalExpr(st, fileIndex, a, scopes, ret, classId, undefined);
          }
          return floatInfo();
        }
        if (PRESERVING_MATH_METHODS.has(mname)) {
          let acc = emptyInfo();
          let hasAcc = false;
          for (const a of e.args) {
            const ai = evalExpr(
              st,
              fileIndex,
              a,
              scopes,
              ret,
              classId,
              undefined,
            );
            if (!hasAcc) {
              acc = ai;
              hasAcc = true;
            } else {
              acc = combineNumericPair(st, fileIndex, acc, ai);
            }
          }
          return acc;
        }
      }
      if (objName === "Date" && mname === "now") {
        return intInfo();
      }
      if (objName === "JSON" && mname === "parse") {
        for (const a of e.args) {
          evalExpr(st, fileIndex, a, scopes, ret, classId, undefined);
        }
        return externalInfo();
      }
      if (objName === "Number") {
        for (const a of e.args) {
          evalExpr(st, fileIndex, a, scopes, ret, classId, undefined);
        }
        if (mname === "parseInt") return intInfo();
        if (mname === "parseFloat") return floatInfo();
        return emptyInfo();
      }
    }

    // Request / response JSON boundary calls: `req.json()`, `res.json()`, `c.req.json()`
    if (mname === "json" && e.args.length === 0) {
      evalExpr(st, fileIndex, callee.object, scopes, ret, classId, undefined);
      return externalInfo();
    }

    const obj = evalExpr(
      st,
      fileIndex,
      callee.object,
      scopes,
      ret,
      classId,
      undefined,
    );

    // Atomic<i64>.load() / .add() / .sub() / .store()
    if (obj.shape.isExplicitInt && ATOMIC_INT_METHODS.has(mname)) {
      for (const a of e.args) {
        evalExpr(st, fileIndex, a, scopes, ret, classId, undefined);
      }
      return intInfo();
    }
    if (obj.shape.isExplicitInt && mname === "store") {
      for (const a of e.args) {
        const ai = evalExpr(st, fileIndex, a, scopes, ret, classId, undefined);
        if (ai.slot >= 0) markInt(st, ai.slot);
      }
      return emptyInfo();
    }

    // Lock.update((s) => ...) rewritten by port_state.fsh
    if (mname === "update" && e.args.length === 1) {
      const cb: Ref<Expr> = e.args[0]!;
      if (cb.kind === "arrow") {
        return evalCallback(
          st,
          fileIndex,
          cb,
          obj.shape,
          scopes,
          ret,
          classId,
          expected,
        );
      }
    }

    // Array / Set / Map standard methods
    if (
      (mname === "push" ||
        mname === "unshift" ||
        mname === "includes" ||
        mname === "indexOf" ||
        mname === "lastIndexOf" ||
        mname === "add") &&
      (obj.shape.elemSlot >= 0 || obj.shape.elemTypeName !== "")
    ) {
      let elemExp = emptyShape();
      elemExp.numSlot = obj.shape.elemSlot;
      elemExp.typeName = obj.shape.elemTypeName;
      for (const a of e.args) {
        const ai = evalExpr(st, fileIndex, a, scopes, ret, classId, elemExp);
        linkExprToShape(st, fileIndex, ai, elemExp);
      }
      if (mname === "indexOf" || mname === "lastIndexOf") return intInfo();
      return emptyInfo();
    }
    if (
      (mname === "pop" || mname === "shift") &&
      (obj.shape.elemSlot >= 0 || obj.shape.elemTypeName !== "")
    ) {
      let s = emptyShape();
      s.numSlot = obj.shape.elemSlot;
      s.typeName = obj.shape.elemTypeName;
      return infoFromShape(s);
    }
    if (
      (mname === "find" ||
        mname === "filter" ||
        mname === "forEach" ||
        mname === "some" ||
        mname === "every" ||
        mname === "map" ||
        mname === "findIndex") &&
      e.args.length >= 1 &&
      e.args[0]!.kind === "arrow" &&
      (obj.shape.elemSlot >= 0 || obj.shape.elemTypeName !== "")
    ) {
      let elemShape = emptyShape();
      elemShape.numSlot = obj.shape.elemSlot;
      elemShape.typeName = obj.shape.elemTypeName;
      const cbRes = evalCallback(
        st,
        fileIndex,
        e.args[0]!,
        elemShape,
        scopes,
        ret,
        classId,
        undefined,
      );
      if (mname === "find") return infoFromShape(elemShape);
      if (mname === "filter") return obj;
      if (mname === "findIndex") return intInfo();
      if (mname === "map") {
        let arrShape = emptyShape();
        arrShape.elemSlot = cbRes.slot;
        arrShape.elemTypeName = cbRes.shape.typeName;
        return infoFromShape(arrShape);
      }
      return emptyInfo();
    }
    if (
      mname === "set" &&
      e.args.length >= 2 &&
      (obj.shape.keySlot >= 0 ||
        obj.shape.valSlot >= 0 ||
        obj.shape.valTypeName !== "")
    ) {
      let kExp = emptyShape();
      kExp.numSlot = obj.shape.keySlot;
      const ki = evalExpr(
        st,
        fileIndex,
        e.args[0]!,
        scopes,
        ret,
        classId,
        kExp,
      );
      linkExprToShape(st, fileIndex, ki, kExp);
      let vExp = emptyShape();
      vExp.numSlot = obj.shape.valSlot;
      vExp.typeName = obj.shape.valTypeName;
      const vi = evalExpr(
        st,
        fileIndex,
        e.args[1]!,
        scopes,
        ret,
        classId,
        vExp,
      );
      linkExprToShape(st, fileIndex, vi, vExp);
      return emptyInfo();
    }
    if (
      (mname === "get" || mname === "has" || mname === "delete") &&
      e.args.length >= 1 &&
      (obj.shape.keySlot >= 0 ||
        obj.shape.valSlot >= 0 ||
        obj.shape.valTypeName !== "" ||
        obj.shape.elemSlot >= 0)
    ) {
      let kExp = emptyShape();
      kExp.numSlot =
        obj.shape.keySlot >= 0 ? obj.shape.keySlot : obj.shape.elemSlot;
      const ki = evalExpr(
        st,
        fileIndex,
        e.args[0]!,
        scopes,
        ret,
        classId,
        kExp,
      );
      linkExprToShape(st, fileIndex, ki, kExp);
      if (mname === "get") {
        let vShape = emptyShape();
        vShape.numSlot = obj.shape.valSlot;
        vShape.typeName = obj.shape.valTypeName;
        return infoFromShape(vShape);
      }
      return emptyInfo();
    }

    // User class/interface method call
    if (obj.shape.typeName !== "") {
      const tid = st.visibleTypes[fileIndex]!.get(obj.shape.typeName);
      if (tid !== undefined) {
        const fid = lookupTypeMethod(st, tid!, mname, new Set<usize>());
        if (fid !== undefined) {
          evalCallArgs(st, fileIndex, e.args, fid!, scopes, ret, classId);
          return infoFromShape(st.funcSigs[fid!]!.returnType);
        }
      }
    }

    for (const a of e.args) {
      evalExpr(st, fileIndex, a, scopes, ret, classId, undefined);
    }
    if (obj.shape.isExternal) return externalInfo();
    return emptyInfo();
  }

  evalExpr(st, fileIndex, callee, scopes, ret, classId, undefined);
  for (const a of e.args) {
    evalExpr(st, fileIndex, a, scopes, ret, classId, undefined);
  }
  return emptyInfo();
}

function evalCallArgs(
  st: Mut<AnalysisState>,
  fileIndex: usize,
  args: Ref<Expr[]>,
  fid: usize,
  scopes: Mut<Map<string, TypeShape>[]>,
  ret: Ref<TypeShape | undefined>,
  classId: i64,
): void {
  const paramCount = st.funcSigs[fid]!.params.length;
  for (let i: usize = 0; i < args.length; i++) {
    let pshape: TypeShape | undefined = undefined;
    if (i < paramCount) pshape = cloneShape(st.funcSigs[fid]!.params[i]!);
    const ai = evalExpr(st, fileIndex, args[i]!, scopes, ret, classId, pshape);
    if (pshape !== undefined) linkExprToShape(st, fileIndex, ai, pshape!);
  }
}

function evalCallback(
  st: Mut<AnalysisState>,
  fileIndex: usize,
  cb: Ref<Expr>,
  firstParamShape: Ref<TypeShape>,
  scopes: Mut<Map<string, TypeShape>[]>,
  ret: Ref<TypeShape | undefined>,
  classId: i64,
  expected: Ref<TypeShape | undefined>,
): ExprInfo {
  if (cb.kind !== "arrow") return emptyInfo();
  let local = new Map<string, TypeShape>();
  if (cb.params.length >= 1) {
    bindPatternInto(
      st,
      fileIndex,
      cb.params[0]!.pattern,
      firstParamShape,
      local,
    );
  }
  for (let i: usize = 1; i < cb.params.length; i++) {
    let ps = emptyShape();
    ps.numSlot = newFlowSlot(st, fileIndex) as i64;
    bindPatternInto(st, fileIndex, cb.params[i]!.pattern, ps, local);
  }
  scopes.push(local);
  let res = emptyInfo();
  if (Array.isArray(cb.body)) {
    let cbRet = emptyShape();
    cbRet.numSlot = newFlowSlot(st, fileIndex) as i64;
    walkBlock(st, fileIndex, cb.body, scopes, cbRet, classId);
    res = infoFromShape(cbRet);
  } else {
    res = evalExpr(st, fileIndex, cb.body, scopes, ret, classId, expected);
  }
  scopes.pop();
  return res;
}

function isNonNumericLiteral(e: Ref<Expr>): boolean {
  return (
    e.kind === "string" ||
    e.kind === "bool" ||
    e.kind === "null" ||
    e.kind === "template" ||
    (e.kind === "ident" && e.name === "undefined")
  );
}

function isNumericInfo(info: Ref<ExprInfo>): boolean {
  return (
    info.slot >= 0 ||
    info.hasInt ||
    info.hasFloat ||
    info.shape.isExplicitInt ||
    info.shape.isExplicitFloat
  );
}

function combineNumericPair(
  st: Mut<AnalysisState>,
  fileIndex: usize,
  left: Ref<ExprInfo>,
  right: Ref<ExprInfo>,
): ExprInfo {
  let slot: i64 = -1;
  if (left.slot >= 0 && right.slot >= 0) {
    addEdge(st, left.slot, right.slot);
    slot = left.slot;
  } else if (left.slot >= 0) {
    slot = left.slot;
  } else if (right.slot >= 0) {
    slot = right.slot;
  } else if (left.hasInt || left.hasFloat || right.hasInt || right.hasFloat) {
    slot = newFlowSlot(st, fileIndex) as i64;
  }
  const hasInt = left.hasInt || right.hasInt;
  const hasFloat = left.hasFloat || right.hasFloat;
  if (slot >= 0) {
    if (hasInt) markInt(st, slot);
    if (hasFloat) markFloat(st, slot);
  }
  let s = emptyShape();
  s.numSlot = slot;
  return { slot, hasInt, hasFloat, shape: s };
}

function shapeFromExprInfo(
  st: Mut<AnalysisState>,
  fileIndex: usize,
  info: Ref<ExprInfo>,
): TypeShape {
  let s = cloneShape(info.shape);
  if (s.numSlot < 0 && info.slot >= 0) s.numSlot = info.slot;
  if (s.numSlot < 0 && (info.hasInt || info.hasFloat)) {
    const sid = newFlowSlot(st, fileIndex);
    if (info.hasInt) st.slots[sid]!.hasInt = true;
    if (info.hasFloat) st.slots[sid]!.hasFloat = true;
    s.numSlot = sid as i64;
  }
  return s;
}

function propagateGraph(st: Mut<AnalysisState>): void {
  const n = st.slots.length;
  let visited: boolean[] = [];
  for (let i: usize = 0; i < n; i++) visited.push(false);

  for (let start: usize = 0; start < n; start++) {
    if (visited[start]!) continue;
    let queue: usize[] = [start];
    let head: usize = 0;
    visited[start] = true;
    let compHasInt = false;
    let compHasFloat = false;
    while (head < queue.length) {
      const cur = queue[head]!;
      head++;
      if (st.slots[cur]!.hasInt) compHasInt = true;
      if (st.slots[cur]!.hasFloat) compHasFloat = true;
      for (const next of st.edges[cur]!) {
        if (!visited[next]!) {
          visited[next] = true;
          queue.push(next);
        }
      }
    }
    for (const id of queue) {
      st.slots[id]!.hasInt = compHasInt;
      st.slots[id]!.hasFloat = compHasFloat;
    }
  }
}

function lineStartOf(src: string, offset: usize): usize {
  if (offset === 0) return 0;
  const nl = src.lastIndexOf("\n", (offset - 1) as i64);
  return nl < 0 ? 0 : ((nl + 1) as usize);
}

function indentOfLine(src: string, lineStart: usize): string {
  let at = lineStart;
  while (at < src.length) {
    const ch = src.slice(at as i64, (at + 1) as i64);
    if (ch !== " " && ch !== "\t") break;
    at++;
  }
  return src.slice(lineStart as i64, at as i64);
}

function hasMixedCommentAbove(src: string, lineStart: usize): boolean {
  if (lineStart === 0) return false;
  const prevEnd = lineStart - 1;
  const prevStart = lineStartOf(src, prevEnd);
  return src
    .slice(prevStart as i64, prevEnd as i64)
    .includes(MIXED_NUMBER_COMMENT);
}
