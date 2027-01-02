import { readFileSync } from "std:fs";
import { join } from "std:path";
import {
  astIdOf,
  childRangeOf,
  childrenOf,
  decodeFlatAst,
  encodeFlatAst,
  FLAT_NONE,
  FlatAst,
  flatAstStats,
  flattenProgram,
  inflateProgram,
  kindOf,
  NK_EXPR_BIGINT,
  NK_EXPR_BINARY,
  NK_EXPR_FLOAT,
  NK_EXPR_INT,
  NK_EXPR_STRING,
  NK_MAX,
  NK_PROGRAM,
  NK_STMT_EXPR,
  NK_STMT_FOR,
  NK_STMT_FUNCTION,
  NK_STMT_LET,
  NK_STMT_RETURN,
  NK_STMT_WHILE,
  spanOf,
  walkFlatAst,
  type FlatNodeId,
} from "../../src/flat_ast.fsh";
import {
  parse,
  type ClassMember,
  type ClassNode,
  type Declarator,
  type EnumMember,
  type Expr,
  type Func,
  type Interface,
  type JsName,
  type MatchArm,
  type ObjectProp,
  type Param,
  type Pattern,
  type PatternProp,
  type PropertyName,
  type Specifier,
  type Stmt,
  type SwitchCase,
  type TupleElement,
  type TypeAlias,
  type TypeMember,
  type TypeNode,
  type TypeParam,
} from "../../src/parser.fsh";

// Canonical structural serializer covering every AST field: kind, start, end,
// id, operators, literals (including bigint and f64 bits), flags, optional
// fields, and child order.
function f64Tag(v: f64): string {
  let view = new DataView(new ArrayBuffer(8));
  view.setFloat64(0, v, true);
  let hex = "";
  for (let i: i64 = 0; i < 8; i++) {
    hex += String(view.getUint8(i)) + ",";
  }
  return hex;
}

function optStr(s: string | undefined): string {
  return s === undefined ? "NONE" : JSON.stringify(s);
}

function optBool(b: boolean | undefined): string {
  return b === undefined ? "NONE" : b ? "true" : "false";
}

function strList(xs: Ref<string[]>): string {
  return "[" + xs.map((s) => JSON.stringify(s)).join(",") + "]";
}

function optStrList(xs: Ref<string[] | undefined>): string {
  return xs === undefined ? "NONE" : strList(xs);
}

function propNameSig(k: Ref<PropertyName>): string {
  if (typeof k === "string") return "S:" + JSON.stringify(k);
  return "E:" + exprSig(k);
}

function stmtListSig(xs: Ref<Stmt[]>): string {
  return "[" + xs.map((s) => stmtSig(s)).join(",") + "]";
}

function optStmtListSig(xs: Ref<Stmt[] | undefined>): string {
  return xs === undefined ? "NONE" : stmtListSig(xs);
}

function exprListSig(xs: Ref<Expr[]>): string {
  return "[" + xs.map((e) => exprSig(e)).join(",") + "]";
}

function optExprListSig(xs: Ref<Expr[] | undefined>): string {
  return xs === undefined ? "NONE" : exprListSig(xs);
}

function typeListSig(xs: Ref<TypeNode[]>): string {
  return "[" + xs.map((t) => typeSig(t)).join(",") + "]";
}

function typeParamListSig(xs: Ref<TypeParam[]>): string {
  return "[" + xs.map((tp) => typeParamSig(tp)).join(",") + "]";
}

function paramListSig(xs: Ref<Param[]>): string {
  return "[" + xs.map((p) => paramSig(p)).join(",") + "]";
}

function patternListSig(xs: Ref<Pattern[]>): string {
  return "[" + xs.map((p) => patternSig(p)).join(",") + "]";
}

function headerSig(kind: string, start: usize, end: usize, id: usize): string {
  return `${kind}@${start}:${end}#${id}`;
}

function jsNameSig(js: Ref<JsName | undefined>): string {
  if (js === undefined) return "NONE";
  const ov =
    js.overloads === undefined
      ? "NONE"
      : "[" + js.overloads.map((f) => funcSig(f)).join(",") + "]";
  return `JS(${JSON.stringify(js.module)},${js.package},${JSON.stringify(js.name)},${optBool(js.const)},${ov},${optStr(js.declared)})`;
}

function typeParamSig(tp: Ref<TypeParam>): string {
  const c = tp.constraint === undefined ? "NONE" : typeSig(tp.constraint);
  const d = tp.default === undefined ? "NONE" : typeSig(tp.default);
  return `TP@${tp.start}:${tp.end}#${tp.id}(${JSON.stringify(tp.name)},${c},${d},${tp.modifiers.join("|")})`;
}

function paramSig(p: Ref<Param>): string {
  const t = p.type === undefined ? "NONE" : typeSig(p.type);
  const d = p.default === undefined ? "NONE" : exprSig(p.default);
  return `P@${p.start}:${p.end}#${p.id}(${patternSig(p.pattern)},${t},${p.optional},${p.rest},${d},${p.modifiers.join("|")},${exprListSig(p.decorators)},${p.comptime})`;
}

function declaratorSig(d: Ref<Declarator>): string {
  const t = d.type === undefined ? "NONE" : typeSig(d.type);
  const i = d.init === undefined ? "NONE" : exprSig(d.init);
  return `D@${d.start}:${d.end}#${d.id}(${patternSig(d.target)},${t},${i})`;
}

function switchCaseSig(sc: Ref<SwitchCase>): string {
  const t = sc.test === undefined ? "NONE" : exprSig(sc.test);
  return `SC@${sc.start}:${sc.end}#${sc.id}(${t},${stmtListSig(sc.body)})`;
}

function specifierSig(sp: Ref<Specifier>): string {
  return `SP@${sp.start}:${sp.end}#${sp.id}(${JSON.stringify(sp.name)},${optStr(sp.alias)},${sp.typeOnly})`;
}

function enumMemberSig(em: Ref<EnumMember>): string {
  const i = em.init === undefined ? "NONE" : exprSig(em.init);
  const pl = em.payload === undefined ? "NONE" : typeListSig(em.payload);
  return `EM@${em.start}:${em.end}#${em.id}(${JSON.stringify(em.name)},${i},${pl},${optStr(em.doc)})`;
}

function tupleElementSig(te: Ref<TupleElement>): string {
  return `TE@${te.start}:${te.end}#${te.id}(${optStr(te.name)},${te.optional},${te.rest},${typeSig(te.type)})`;
}

function patternPropSig(pp: Ref<PatternProp>): string {
  return `PP@${pp.start}:${pp.end}#${pp.id}(${propNameSig(pp.key)},${patternSig(pp.value)})`;
}

function matchArmSig(arm: Ref<MatchArm>): string {
  const g = arm.guard === undefined ? "NONE" : exprSig(arm.guard);
  const b =
    arm.body.kind === "block"
      ? "BLK:" + stmtSig(arm.body)
      : "EXP:" + exprSig(arm.body);
  return `MA@${arm.start}:${arm.end}#${arm.id}(${patternSig(arm.pattern)},${g},${b})`;
}

function objectPropSig(p: Ref<ObjectProp>): string {
  const h = headerSig("OP." + p.kind, p.start, p.end, p.id);
  switch (p.kind) {
    case "property":
      return `${h}(${propNameSig(p.key)},${exprSig(p.value)})`;
    case "shorthand":
      return `${h}(${JSON.stringify(p.name)},${p.default === undefined ? "NONE" : exprSig(p.default)})`;
    case "spread":
      return `${h}(${exprSig(p.value)})`;
    case "method":
      return `${h}(${propNameSig(p.key)},${p.async},${p.generator},${typeParamListSig(p.typeParams)},${paramListSig(p.params)},${p.returnType === undefined ? "NONE" : typeSig(p.returnType)},${stmtListSig(p.body)})`;
    case "get":
    case "set":
      return `${h}(${propNameSig(p.key)},${paramListSig(p.params)},${p.returnType === undefined ? "NONE" : typeSig(p.returnType)},${stmtListSig(p.body)})`;
  }
}

function typeMemberSig(m: Ref<TypeMember>): string {
  const h = headerSig("TM." + m.kind, m.start, m.end, m.id);
  switch (m.kind) {
    case "property":
      return `${h}(${propNameSig(m.name)},${m.optional},${m.readonly},${m.type === undefined ? "NONE" : typeSig(m.type)},${optStr(m.doc)})`;
    case "method":
      return `${h}(${propNameSig(m.name)},${m.optional},${typeParamListSig(m.typeParams)},${paramListSig(m.params)},${m.returns === undefined ? "NONE" : typeSig(m.returns)},${m.throws === undefined ? "NONE" : typeSig(m.throws)},${optStr(m.doc)},${optBool(m.static)})`;
    case "call":
    case "construct":
      return `${h}(${typeParamListSig(m.typeParams)},${paramListSig(m.params)},${m.returns === undefined ? "NONE" : typeSig(m.returns)})`;
    case "index":
      return `${h}(${m.readonly},${paramListSig(m.params)},${typeSig(m.type)})`;
    case "get":
    case "set":
      return `${h}(${propNameSig(m.name)},${paramListSig(m.params)},${m.returns === undefined ? "NONE" : typeSig(m.returns)})`;
  }
}

function classMemberSig(m: Ref<ClassMember>): string {
  const base = `${headerSig("CM." + m.kind, m.start, m.end, m.id)}[${m.modifiers.join("|")},${exprListSig(m.decorators)},${optStr(m.doc)},${optExprListSig(m.marks)}]`;
  switch (m.kind) {
    case "field":
      return `${base}(${propNameSig(m.name)},${m.optional},${m.definite},${m.type === undefined ? "NONE" : typeSig(m.type)},${m.init === undefined ? "NONE" : exprSig(m.init)})`;
    case "method":
      return `${base}(${propNameSig(m.name)},${m.optional},${m.generator},${typeParamListSig(m.typeParams)},${paramListSig(m.params)},${m.returnType === undefined ? "NONE" : typeSig(m.returnType)},${m.throws === undefined ? "NONE" : typeSig(m.throws)},${optStmtListSig(m.body)},${optStrList(m.overloadNames)},${optBool(m.signature)})`;
    case "constructor":
      return `${base}(${paramListSig(m.params)},${m.throws === undefined ? "NONE" : typeSig(m.throws)},${optStmtListSig(m.body)})`;
    case "get":
    case "set":
      return `${base}(${propNameSig(m.name)},${paramListSig(m.params)},${m.returnType === undefined ? "NONE" : typeSig(m.returnType)},${m.throws === undefined ? "NONE" : typeSig(m.throws)},${optStmtListSig(m.body)})`;
    case "index":
      return `${base}(${paramListSig(m.params)},${typeSig(m.type)})`;
    case "staticBlock":
      return `${base}(${stmtListSig(m.body)})`;
  }
}

function classNodeSig(tag: string, c: Ref<ClassNode>): string {
  return `${headerSig(tag, c.start, c.end, c.id)}(${optStr(c.name)},${c.abstract},${exprListSig(c.decorators)},${typeParamListSig(c.typeParams)},${c.extends === undefined ? "NONE" : exprSig(c.extends)},${typeListSig(c.implements)},[${c.members.map((m) => classMemberSig(m)).join(",")}],${optStrList(c.derives)},${optStr(c.doc)},${optExprListSig(c.marks)})`;
}

function funcSig(f: Ref<Func>): string {
  return `${headerSig("S.function", f.start, f.end, f.id)}(${JSON.stringify(f.name)},${f.async},${f.generator},${f.macro},${optBool(f.lint)},${typeParamListSig(f.typeParams)},${paramListSig(f.params)},${f.returnType === undefined ? "NONE" : typeSig(f.returnType)},${f.throws === undefined ? "NONE" : typeSig(f.throws)},${optStmtListSig(f.body)},${optExprListSig(f.decorators)},${jsNameSig(f.js)},${optStrList(f.overloadNames)},${optBool(f.signature)},${optBool(f.blocking)},${optBool(f.noPanic)},${optStrList(f.hints)},${optBool(f.probe)},${optBool(f.weak)},${optBool(f.init)},${optBool(f.tailcall)},${optStr(f.doc)},${optExprListSig(f.marks)})`;
}

function exprSig(e: Ref<Expr>): string {
  const h = headerSig("E." + e.kind, e.start, e.end, e.id);
  switch (e.kind) {
    case "int":
      return `${h}(${e.value.toString()})`;
    case "float":
      return `${h}(${f64Tag(e.value)})`;
    case "bigint":
      return `${h}(${e.value.toString()}n)`;
    case "null":
    case "this":
    case "super":
    case "topic":
      return h;
    case "regex":
      return `${h}(${JSON.stringify(e.pattern)},${JSON.stringify(e.flags)})`;
    case "template":
      return `${h}(${strList(e.quasis)},${strList(e.raw)},${exprListSig(e.exprs)})`;
    case "tagged":
      return `${h}(${exprSig(e.tag)},${typeListSig(e.typeArgs)},${exprSig(e.template)})`;
    case "bool":
      return `${h}(${e.value})`;
    case "string":
      return `${h}(${JSON.stringify(e.value)})`;
    case "ident":
    case "privateName":
      return `${h}(${JSON.stringify(e.name)})`;
    case "spread":
    case "throw":
      return `${h}(${exprSig(e.value)})`;
    case "array":
      return `${h}([${e.elements.map((x) => (x === undefined ? "HOLE" : exprSig(x))).join(",")}])`;
    case "object":
      return `${h}([${e.props.map((p) => objectPropSig(p)).join(",")}])`;
    case "function":
      return `${h}(${optStr(e.name)},${e.async},${e.generator},${typeParamListSig(e.typeParams)},${paramListSig(e.params)},${e.returnType === undefined ? "NONE" : typeSig(e.returnType)},${stmtListSig(e.body)})`;
    case "arrow": {
      const b = Array.isArray(e.body)
        ? "STMTS:" + stmtListSig(e.body)
        : "EXPR:" + exprSig(e.body);
      return `${h}(${e.move},${e.async},${typeParamListSig(e.typeParams)},${paramListSig(e.params)},${e.returnType === undefined ? "NONE" : typeSig(e.returnType)},${e.throws === undefined ? "NONE" : typeSig(e.throws)},${b})`;
    }
    case "member":
      return `${h}(${exprSig(e.object)},${JSON.stringify(e.name)},${e.optional})`;
    case "index":
      return `${h}(${exprSig(e.object)},${exprSig(e.index)},${e.optional})`;
    case "call":
      return `${h}(${exprSig(e.callee)},${typeListSig(e.typeArgs)},${exprListSig(e.args)},${e.optional},${optBool(e.implementation)},${optStr(e.shown)})`;
    case "new":
      return `${h}(${exprSig(e.callee)},${typeListSig(e.typeArgs)},${optExprListSig(e.args)})`;
    case "instantiation":
      return `${h}(${exprSig(e.expr)},${typeListSig(e.typeArgs)})`;
    case "meta":
      return `${h}(${e.name})`;
    case "import":
      return `${h}(${exprListSig(e.args)})`;
    case "nonNull":
      return `${h}(${exprSig(e.expr)},${e.narrows === undefined ? "NONE" : typeSig(e.narrows)},${optStr(e.reason)},${optBool(e.redundant)})`;
    case "class":
      return classNodeSig("E.class", e);
    case "unary":
      return `${h}(${e.op},${exprSig(e.operand)})`;
    case "update":
      return `${h}(${e.op},${e.prefix},${exprSig(e.operand)})`;
    case "binary":
      return `${h}(${e.op},${exprSig(e.left)},${exprSig(e.right)})`;
    case "conditional":
      return `${h}(${exprSig(e.cond)},${exprSig(e.then)},${exprSig(e.else)})`;
    case "assign":
      return `${h}(${e.op},${exprSig(e.target)},${exprSig(e.value)})`;
    case "pipe":
      return `${h}(${exprSig(e.value)},${exprSig(e.body)})`;
    case "match":
      return `${h}(${exprSig(e.subject)},[${e.arms.map((a) => matchArmSig(a)).join(",")}])`;
    case "comptime":
    case "unsafe":
      return `${h}(${exprSig(e.expr)})`;
    case "destructure":
      return `${h}(${patternSig(e.pattern)},${exprSig(e.value)})`;
    case "sequence":
      return `${h}(${exprListSig(e.exprs)})`;
    case "yield":
      return `${h}(${e.value === undefined ? "NONE" : exprSig(e.value)},${e.delegate})`;
    case "as":
    case "satisfies":
    case "matches":
      return `${h}(${exprSig(e.expr)},${typeSig(e.type)})`;
    case "matchesPattern":
      return `${h}(${exprSig(e.expr)},${patternSig(e.pattern)})`;
    case "assertion":
      return `${h}(${typeSig(e.type)},${exprSig(e.expr)})`;
  }
}

function typeSig(t: Ref<TypeNode>): string {
  const h = headerSig("T." + t.kind, t.start, t.end, t.id);
  switch (t.kind) {
    case "ref":
      return `${h}(${JSON.stringify(t.name)},${typeListSig(t.args)})`;
    case "literal":
      return `${h}(${exprSig(t.value)})`;
    case "array":
      return `${h}(${typeSig(t.element)})`;
    case "tuple":
      return `${h}([${t.elements.map((e) => tupleElementSig(e)).join(",")}])`;
    case "object":
      return `${h}([${t.members.map((m) => typeMemberSig(m)).join(",")}])`;
    case "function":
      return `${h}(${typeParamListSig(t.typeParams)},${paramListSig(t.params)},${typeSig(t.returns)},${t.throws === undefined ? "NONE" : typeSig(t.throws)},${t.construct},${t.abstract})`;
    case "union":
    case "intersection":
      return `${h}(${typeListSig(t.types)})`;
    case "operator":
      return `${h}(${t.op},${typeSig(t.type)})`;
    case "indexed":
      return `${h}(${typeSig(t.object)},${typeSig(t.index)})`;
    case "query":
      return `${h}(${typeSig(t.target)})`;
    case "import":
      return `${h}(${JSON.stringify(t.module)},${optStr(t.name)},${typeListSig(t.args)})`;
    case "conditional":
      return `${h}(${typeSig(t.check)},${typeSig(t.extends)},${typeSig(t.then)},${typeSig(t.else)})`;
    case "infer":
      return `${h}(${JSON.stringify(t.name)},${t.constraint === undefined ? "NONE" : typeSig(t.constraint)})`;
    case "template":
      return `${h}(${strList(t.quasis)},${typeListSig(t.types)})`;
    case "mapped":
      return `${h}(${JSON.stringify(t.name)},${typeSig(t.constraint)},${t.as === undefined ? "NONE" : typeSig(t.as)},${t.type === undefined ? "NONE" : typeSig(t.type)},${optStr(t.readonly)},${optStr(t.optional)})`;
    case "predicate":
      return `${h}(${t.asserts},${JSON.stringify(t.name)},${t.type === undefined ? "NONE" : typeSig(t.type)})`;
  }
}

function patternSig(p: Ref<Pattern>): string {
  const h = headerSig("PT." + p.kind, p.start, p.end, p.id);
  switch (p.kind) {
    case "ident":
      return `${h}(${JSON.stringify(p.name)})`;
    case "object":
      return `${h}([${p.props.map((pp) => patternPropSig(pp)).join(",")}],${p.rest === undefined ? "NONE" : patternSig(p.rest)})`;
    case "array":
      return `${h}([${p.elements.map((e) => (e === undefined ? "HOLE" : patternSig(e))).join(",")}],${p.rest === undefined ? "NONE" : patternSig(p.rest)})`;
    case "default":
      return `${h}(${patternSig(p.target)},${exprSig(p.value)})`;
    case "expr":
      return `${h}(${exprSig(p.expr)})`;
    case "wildcard":
      return h;
    case "literal":
      return `${h}(${exprSig(p.value)})`;
    case "range":
      return `${h}(${exprSig(p.low)},${exprSig(p.high)})`;
    case "template":
      return `${h}(${strList(p.quasis)},${patternListSig(p.holes)})`;
    case "regex":
      return `${h}(${exprSig(p.value)},${patternListSig(p.holes)})`;
    case "typed":
      return `${h}(${patternSig(p.target)},${typeSig(p.type)})`;
    case "at":
      return `${h}(${patternSig(p.target)},${patternSig(p.pattern)})`;
    case "variant":
      return `${h}(${JSON.stringify(p.name)},${p.args === undefined ? "NONE" : patternListSig(p.args)})`;
    case "or":
      return `${h}(${patternListSig(p.patterns)})`;
  }
}

function stmtSig(s: Ref<Stmt>): string {
  const h = headerSig("S." + s.kind, s.start, s.end, s.id);
  switch (s.kind) {
    case "expr":
      return `${h}(${exprSig(s.expr)})`;
    case "let":
      return `${h}(${s.keyword},[${s.declarations.map((d) => declaratorSig(d)).join(",")}],${optBool(s.threadLocal)},${optStr(s.doc)})`;
    case "return":
      return `${h}(${s.value === undefined ? "NONE" : exprSig(s.value)},${optBool(s.musttail)})`;
    case "if":
      return `${h}(${exprSig(s.cond)},${stmtListSig(s.then)},${optStmtListSig(s.else)})`;
    case "while":
      return `${h}(${exprSig(s.cond)},${stmtListSig(s.body)})`;
    case "doWhile":
      return `${h}(${stmtListSig(s.body)},${exprSig(s.cond)})`;
    case "switch":
      return `${h}(${exprSig(s.discriminant)},[${s.cases.map((c) => switchCaseSig(c)).join(",")}],${optBool(s.jumpTable)})`;
    case "labeled":
      return `${h}(${JSON.stringify(s.label)},${stmtSig(s.body)})`;
    case "break":
    case "continue":
      return `${h}(${optStr(s.label)})`;
    case "throw":
      return `${h}(${exprSig(s.value)})`;
    case "try":
      return `${h}(${stmtListSig(s.block)},${s.param === undefined ? "NONE" : patternSig(s.param)},${s.paramType === undefined ? "NONE" : typeSig(s.paramType)},${optStmtListSig(s.handler)},${optStmtListSig(s.finalizer)})`;
    case "for":
      return `${h}(${s.init === undefined ? "NONE" : stmtSig(s.init)},${s.test === undefined ? "NONE" : exprSig(s.test)},${s.update === undefined ? "NONE" : exprSig(s.update)},${stmtListSig(s.body)})`;
    case "forIn":
    case "forOf": {
      let left = "";
      switch (s.left.kind) {
        case "ident":
        case "object":
        case "array":
        case "default":
        case "wildcard":
        case "literal":
        case "range":
        case "template":
        case "regex":
        case "typed":
        case "at":
        case "variant":
        case "or":
          left = "PAT:" + patternSig(s.left);
          break;
        case "expr":
          left = `PAT:${headerSig("PT.expr", s.left.start, s.left.end, s.left.id)}(${exprSig(s.left.expr)})`;
          break;
        default:
          left = "STMT:" + stmtSig(s.left);
          break;
      }
      return `${h}(${s.await},${optBool(s.mutable)},${left},${exprSig(s.right)},${stmtListSig(s.body)})`;
    }
    case "block":
    case "comptime":
    case "unsafe":
      return `${h}(${stmtListSig(s.body)})`;
    case "empty":
    case "debugger":
      return h;
    case "enum":
      return `${h}(${JSON.stringify(s.name)},${s.const},${typeParamListSig(s.typeParams)},[${s.members.map((m) => enumMemberSig(m)).join(",")}],${optExprListSig(s.decorators)},${optStrList(s.derives)},${optStr(s.doc)})`;
    case "namespace":
      return `${h}(${JSON.stringify(s.name)},${s.quoted},${s.global},${optStmtListSig(s.body)})`;
    case "declare":
    case "export":
      return `${h}(${stmtSig(s.body)})`;
    case "import":
      return `${h}(${s.typeOnly},${s.defer},${optStr(s.default)},${optStr(s.namespace)},${s.named === undefined ? "NONE" : "[" + s.named.map((sp) => specifierSig(sp)).join(",") + "]"},${JSON.stringify(s.module)},${s.attributes === undefined ? "NONE" : exprSig(s.attributes)})`;
    case "importEquals":
      return `${h}(${s.typeOnly},${JSON.stringify(s.name)},${optStr(s.require)},${optStr(s.entity)})`;
    case "exportDefault":
      return `${h}(${s.declaration === undefined ? "NONE" : stmtSig(s.declaration)},${s.value === undefined ? "NONE" : exprSig(s.value)})`;
    case "exportNamed":
      return `${h}(${s.typeOnly},[${s.specifiers.map((sp) => specifierSig(sp)).join(",")}],${optStr(s.module)})`;
    case "exportAll":
      return `${h}(${s.typeOnly},${optStr(s.alias)},${JSON.stringify(s.module)})`;
    case "exportAssign":
      return `${h}(${exprSig(s.value)})`;
    case "exportAsNamespace":
      return `${h}(${JSON.stringify(s.name)})`;
    case "typeAlias": {
      const ta: Ref<TypeAlias> = s;
      return `${h}(${JSON.stringify(ta.name)},${typeParamListSig(ta.typeParams)},${typeSig(ta.type)},${optExprListSig(ta.decorators)},${jsNameSig(ta.js)},${optStr(ta.shown)},${optStr(ta.doc)})`;
    }
    case "interface": {
      const iface: Ref<Interface> = s;
      const jc =
        iface.jsClass === undefined
          ? "NONE"
          : `JC([${iface.jsClass.constructors.map((c) => paramListSig(c)).join(",")}],[${iface.jsClass.statics.map((m) => typeMemberSig(m)).join(",")}])`;
      return `${h}(${JSON.stringify(iface.name)},${typeParamListSig(iface.typeParams)},${typeListSig(iface.extends)},[${iface.members.map((m) => typeMemberSig(m)).join(",")}],${optExprListSig(iface.decorators)},${jsNameSig(iface.js)},${jc},${iface.jsSource === undefined ? "NONE" : stmtSig(iface.jsSource)},${optStr(iface.doc)})`;
    }
    case "function":
      return funcSig(s);
    case "class":
      return classNodeSig("S.class", s);
  }
}

function assertRoundTrip(src: string, label: string): void {
  let ids: { last: usize } = { last: 0 };
  let prog: Stmt[] = [];
  try {
    prog = parse(src, ids);
  } catch (e) {
    assert(false, `${label}: parse failed: ${e.message}`);
    return;
  }
  const expected = stmtListSig(prog);
  const flat = flattenProgram(prog);
  let inflated: Stmt[] = [];
  try {
    inflated = inflateProgram(flat);
  } catch (e) {
    assert(false, `${label}: inflateProgram failed: ${e.message}`);
    return;
  }
  const actual = stmtListSig(inflated);
  assert(
    expected === actual,
    `${label}: flatten -> inflate mismatch`,
  );

  // Also test binary encode -> decode -> inflate round-trip.
  const encoded = encodeFlatAst(flat);
  let decoded = flat;
  try {
    decoded = decodeFlatAst(encoded);
  } catch (e) {
    assert(false, `${label}: decodeFlatAst failed: ${e.message}`);
    return;
  }
  let inflated2: Stmt[] = [];
  try {
    inflated2 = inflateProgram(decoded);
  } catch (e) {
    assert(false, `${label}: inflateProgram after decode failed: ${e.message}`);
    return;
  }
  assert(
    expected === stmtListSig(inflated2),
    `${label}: encode -> decode -> inflate mismatch`,
  );
}

const RICH_FISH_SOURCE = `
import def, { foo as bar, type Baz } from "./mod.fsh" with { type: "json" };
import * as ns from "./ns.fsh";
export { bar as qux } from "./mod.fsh";
export * as allNs from "./ns.fsh";

/** Generic mapped and conditional types */
export type DeepReadonly<in out T extends object = Record<string, unknown>> = {
  +readonly [K in keyof T as \`ro_\${string & K}\`]-?: T[K] extends (infer U)[] ? readonly U[] : T[K];
};

export interface Widget<T> extends BaseWidget {
  readonly id: u32;
  label?: string;
  [key: string]: unknown;
  render<R>(x: T, ...rest: [name: string, count?: i64, ...i64[]]): R throws Error;
  get title(): string;
  set title(v: string);
}

@derive(JSON)
export enum Result<T, E> {
  Ok(T),
  Err(E),
}

export const enum Flags {
  None = 0,
  Read = 1,
  Write = 2,
}

@logged
export abstract class Service<T> extends BaseService<T> implements Widget<T> {
  private readonly #secret: i64 = 42;
  public optionalField?: string;
  definiteField!: i64;

  static {
    const init = 1 + 2 * 3;
  }

  constructor(public readonly name: string, private count: i64 = 0) {
    super();
  }

  async *stream(n: i64): AsyncGenerator<i64> {
    yield n;
    yield* [1, , 3];
  }

  get value(): i64 {
    return this.count;
  }

  set value(v: i64) {
    this.count = v;
  }

  compute(x: i64): string {
    const big = 123456789012345678901234567890n;
    const negZero = -0.0;
    const pi = 3.141592653589793;
    const re = /^hello\\s+(?<who>\\w+)$/gi;
    const tpl = \`a=\${x}, b=\${pi}\`;
    const tagged = tagFn<i64>\`raw \${x}\`;
    const arr = [1, , 3, ...[4, 5]];
    const obj = {
      a: 1,
      x,
      [tpl]: 2,
      ...{ c: 3 },
      async m() { return 1; },
      get g() { return 2; },
      set g(v: i64) {},
    };
    const arrow1 = move (a: i64) => a + 1;
    const arrow2 = async (a: i64): Promise<i64> => {
      return await Promise.resolve(a);
    };
    const fnExpr = function named(a: i64) { return a; };
    const piped = x |> % + 1 |> % * 2;
    const matched = match (x) {
      case 0 => "zero",
      case 1 | 2 => "small",
      case n @ 3..=10 if n % 2 === 0 => {
        return "even";
      },
      case _ => "other",
    };
    const opt = obj?.a ?? arr?.[0] ?? fnExpr?.(1);
    const ctor1 = new Date;
    const ctor2 = new Map<string, i64>();
    const inst = fnExpr<i64>;
    const meta = import.meta;
    const casted = (x as f64) satisfies f64;
    const checked = x! + (++this.count) + (this.count--);
    const view = <div id="root" count={x + 1}><span>hello</span>{matched}</div>;
    const frag = <>piece</>;
    unsafe {
      const raw = x;
    }
    comptime {
      const c = 10;
    }
    return matched;
  }
}

export function controlFlow(items: i64[]): i64 {
  let total: i64 = 0;
  outer: for (let i: i64 = 0; i < 10; i++) {
    if (i === 5) continue outer;
    if (i === 9) break outer;
    total += i;
  }
  for (const item of mut items) {
    total += item;
  }
  for (const k in items) {
    total += 1;
  }
  while (total > 100) {
    total -= 10;
  }
  do {
    total += 1;
  } while (total < 0);
  switch (total) {
    case 0:
      return 0;
    default:
      break;
  }
  try {
    throw new Error("boom");
  } catch (e) {
    return total;
  } finally {
    total += 0;
  }
}

export default class DefaultExport {}
`;

test("lossless flattenProgram -> inflateProgram and binary round-trip on rich Fish syntax", () => {
  assertRoundTrip(RICH_FISH_SOURCE, "rich-fish-syntax");
});

test("lossless round-trip on real compiler source files (commands.fsh, numbers.fsh)", () => {
  const files = ["commands.fsh", "numbers.fsh"];
  for (const file of files) {
    let src = "";
    try {
      src = readFileSync(
        join(import.meta.dir, "..", "..", "src", file),
        "utf8",
      );
    } catch (e) {
      assert(false, `failed to read src/${file}: ${e.message}`);
      return;
    }
    assertRoundTrip(src, `src/${file}`);
  }
});

test("direct FlatAst accessors, iterative walkFlatAst, and footprint stats", () => {
  let src = "";
  try {
    src = readFileSync(
      join(import.meta.dir, "..", "..", "src", "commands.fsh"),
      "utf8",
    );
  } catch (e) {
    assert(false, `failed to read src/commands.fsh: ${e.message}`);
    return;
  }
  let ids: { last: usize } = { last: 0 };
  let prog: Stmt[] = [];
  try {
    prog = parse(src, ids);
  } catch (e) {
    assert(false, `parse failed: ${e.message}`);
    return;
  }

  const flat = flattenProgram(prog);
  assert(kindOf(flat, flat.root) === NK_PROGRAM, "root must be NK_PROGRAM");
  const topKids = childrenOf(flat, flat.root);
  assert(
    topKids.length === prog.length,
    `expected ${prog.length} top-level children, got ${topKids.length}`,
  );
  const rootRange = childRangeOf(flat, flat.root);
  assert(
    rootRange.len === (prog.length as u32),
    "childRangeOf length should match top-level stmt count",
  );

  // Verify first top-level statement's span and AST id match directly.
  const firstId = topKids[0]!;
  const firstSpan = spanOf(flat, firstId);
  assert(
    (firstSpan.start as usize) === prog[0]!.start &&
      (firstSpan.end as usize) === prog[0]!.end,
    "spanOf should match original statement span",
  );
  assert(
    (astIdOf(flat, firstId) as usize) === prog[0]!.id,
    "astIdOf should match original statement id",
  );

  // Full pre-order walk visits every node in the flat store.
  let visited: usize = 0;
  let maxDepth: usize = 0;
  let fnCount: usize = 0;
  try {
    walkFlatAst(flat, (_id, kind, depth) => {
      visited += 1;
      if (depth > maxDepth) maxDepth = depth;
      if (kind === NK_STMT_FUNCTION) fnCount += 1;
      return true;
    });
  } catch (e) {
    assert(false, `walkFlatAst failed unexpectedly: ${e.message}`);
  }
  assert(
    visited === flat.kinds.length,
    `walkFlatAst visited ${visited} nodes, expected ${flat.kinds.length}`,
  );
  assert(maxDepth >= 5, "real compiler file should have nesting depth >= 5");
  assert(fnCount >= 1, "commands.fsh should contain function statements");

  // Early skip in walkFlatAst (returning false at depth 1 skips statement bodies).
  let shallowVisited: usize = 0;
  try {
    walkFlatAst(flat, (_id, _kind, depth) => {
      shallowVisited += 1;
      return depth === 0;
    });
  } catch (e) {
    assert(false, `shallow walkFlatAst failed unexpectedly: ${e.message}`);
  }
  assert(
    shallowVisited === 1 + prog.length,
    `shallow walk should visit root + top-level stmts (${1 + prog.length}), got ${shallowVisited}`,
  );

  // Footprint stats sanity and real memory savings vs heap AST.
  const stats = flatAstStats(flat);
  assert(stats.nodeCount === flat.kinds.length, "stats.nodeCount mismatch");
  assert(stats.flatBytes > 0, "stats.flatBytes must be positive");
  assert(
    stats.bytesPerNode > 0.0 && stats.bytesPerNode < 80.0,
    `expected compact bytesPerNode < 80, got ${stats.bytesPerNode}`,
  );
  assert(
    stats.savingsRatio > 0.65,
    `expected > 65% savings vs heap AST, got ${stats.savingsRatio}`,
  );
});

function expectDecodeError(bytes: Ref<u8[]>, label: string): void {
  let threw = false;
  try {
    decodeFlatAst(bytes);
  } catch (_e) {
    threw = true;
  }
  assert(threw, `expected decodeFlatAst to reject corrupted buffer: ${label}`);
}

test("decodeFlatAst rejects corrupted, truncated, and out-of-bounds buffers", () => {
  let ids: { last: usize } = { last: 0 };
  let prog: Stmt[] = [];
  try {
    prog = parse("const x: i64 = 1 + 2; export function f() { return x; }", ids);
  } catch (e) {
    assert(false, `parse failed: ${e.message}`);
    return;
  }
  const flat = flattenProgram(prog);
  const valid = encodeFlatAst(flat);

  // 1. Empty & short header
  expectDecodeError([], "empty buffer");
  expectDecodeError([0x46, 0x41, 0x53, 0x54], "header shorter than 44 bytes");

  // 2. Bad magic
  let badMagic: u8[] = [...valid];
  badMagic[0] = 0x58;
  expectDecodeError(badMagic, "bad magic");

  // 3. Unsupported version
  let badVersion: u8[] = [...valid];
  badVersion[4] = 99;
  expectDecodeError(badVersion, "unsupported version");

  // 4. Non-zero flags
  let badFlags: u8[] = [...valid];
  badFlags[8] = 1;
  expectDecodeError(badFlags, "non-zero flags");

  // 5. Truncated payload
  let truncated: u8[] = [];
  for (let i: usize = 0; i < valid.length - 5; i++) {
    truncated.push(valid[i]!);
  }
  expectDecodeError(truncated, "truncated payload");

  // 6. Trailing garbage bytes
  let trailing: u8[] = [...valid];
  trailing.push(0xde);
  trailing.push(0xad);
  expectDecodeError(trailing, "trailing bytes");

  // 7. Invalid node kind (> NK_MAX)
  let badKind: u8[] = [...valid];
  badKind[44] = (NK_MAX + 1) as u8;
  expectDecodeError(badKind, "invalid node kind");

  // 8. Out-of-bounds root id
  let badRoot: u8[] = [...valid];
  badRoot[12] = 0xff;
  badRoot[13] = 0x7f;
  expectDecodeError(badRoot, "out-of-bounds root id");

  // 9. Huge nodeCount overflow attack
  let hugeCount: u8[] = [...valid];
  hugeCount[16] = 0xff;
  hugeCount[17] = 0xff;
  hugeCount[18] = 0xff;
  hugeCount[19] = 0x7f;
  expectDecodeError(hugeCount, "huge nodeCount overflow");

  // 10. Out-of-bounds child node id
  let badChild = flattenProgram(prog);
  if (badChild.children.length > 0) {
    badChild.children[0] = (badChild.kinds.length + 10) as u32;
    const badChildBytes = encodeFlatAst(badChild);
    expectDecodeError(badChildBytes, "out-of-bounds child node id");
  }

  // 11. Out-of-bounds child range
  let badRange = flattenProgram(prog);
  badRange.childOffsets[0] = 99999;
  badRange.childLens[0] = 10;
  const badRangeBytes = encodeFlatAst(badRange);
  expectDecodeError(badRangeBytes, "out-of-bounds child range");

  // 12. Invalid UTF-8 in string table
  let badUtf8: u8[] = [];
  // Build a minimal 1-node program with 1 string containing invalid UTF-8 [0xff, 0xfe].
  const tiny = flattenProgram([]);
  let tinyMut = tiny;
  tinyMut.strings.push("ab");
  let tinyBytes = encodeFlatAst(tinyMut);
  // Last two bytes are the string "ab" (since ints/bigints/floats are empty).
  tinyBytes[tinyBytes.length - 2] = 0xff;
  tinyBytes[tinyBytes.length - 1] = 0xfe;
  expectDecodeError(tinyBytes, "invalid UTF-8 in string table");

  // Verify FLAT_NONE constant is 0xffffffff
  assert(FLAT_NONE === 0xffffffff, "FLAT_NONE sentinel value");

  // 13. Empty binary (nodeCount=0) with non-zero root
  let emptyNonZeroRoot = new FlatAst();
  emptyNonZeroRoot.root = 1;
  expectDecodeError(
    encodeFlatAst(emptyNonZeroRoot),
    "nodeCount=0 with non-zero root",
  );
});

function expectInflateError(flat: Ref<FlatAst>, label: string): void {
  let threw = false;
  try {
    inflateProgram(flat);
  } catch (_e) {
    threw = true;
  }
  assert(threw, `expected inflateProgram to reject: ${label}`);
}

function expectWalkError(flat: Ref<FlatAst>, label: string): void {
  let threw = false;
  try {
    walkFlatAst(flat, (_id, _kind, _depth) => true);
  } catch (_e) {
    threw = true;
  }
  assert(threw, `expected walkFlatAst to reject: ${label}`);
}

test("cyclic and diamond DAG FlatAst rejected by decodeFlatAst, walkFlatAst, and inflateProgram", () => {
  // Self-loop: root (0) -> stmt (1) -> stmt (1)
  let selfLoop = new FlatAst();
  selfLoop.root = 0;
  selfLoop.kinds = [NK_PROGRAM, NK_STMT_EXPR];
  selfLoop.starts = [0, 0];
  selfLoop.ends = [0, 1];
  selfLoop.astIds = [0, 1];
  selfLoop.childOffsets = [0, 1];
  selfLoop.childLens = [1, 1];
  selfLoop.payloads = [0, 0];
  selfLoop.children = [1, 1];

  expectDecodeError(encodeFlatAst(selfLoop), "self-loop cycle");
  expectWalkError(selfLoop, "self-loop cycle");
  expectInflateError(selfLoop, "self-loop cycle");

  // Root re-entry cycle: root (0) -> stmt (1) -> root (0)
  let rootCycle = new FlatAst();
  rootCycle.root = 0;
  rootCycle.kinds = [NK_PROGRAM, NK_STMT_EXPR];
  rootCycle.starts = [0, 0];
  rootCycle.ends = [0, 1];
  rootCycle.astIds = [0, 1];
  rootCycle.childOffsets = [0, 1];
  rootCycle.childLens = [1, 1];
  rootCycle.payloads = [0, 0];
  rootCycle.children = [1, 0];

  expectDecodeError(encodeFlatAst(rootCycle), "root re-entry cycle");
  expectWalkError(rootCycle, "root re-entry cycle");
  expectInflateError(rootCycle, "root re-entry cycle");

  // Diamond DAG: root (0) -> stmt (1) -> binary (2) -> [int (3), int (3)]
  let diamond = new FlatAst();
  diamond.root = 0;
  diamond.kinds = [NK_PROGRAM, NK_STMT_EXPR, NK_EXPR_BINARY, NK_EXPR_INT];
  diamond.starts = [0, 0, 0, 0];
  diamond.ends = [0, 1, 1, 1];
  diamond.astIds = [0, 1, 2, 3];
  diamond.childOffsets = [0, 1, 2, 0];
  diamond.childLens = [1, 1, 2, 0];
  diamond.payloads = [0, 0, 19, 0];
  diamond.children = [1, 2, 3, 3];
  diamond.ints = [42];

  expectDecodeError(encodeFlatAst(diamond), "diamond DAG shared child");
  expectWalkError(diamond, "diamond DAG shared child");
  expectInflateError(diamond, "diamond DAG shared child");
});

test("inflateProgram rejects OOB tables, FLAT_NONE required child, short childLens, bad bigint, and mismatched kinds", () => {
  // 1. OOB string index
  let oobStr = new FlatAst();
  oobStr.root = 0;
  oobStr.kinds = [NK_PROGRAM, NK_STMT_EXPR, NK_EXPR_STRING];
  oobStr.starts = [0, 0, 0];
  oobStr.ends = [0, 1, 1];
  oobStr.astIds = [0, 1, 2];
  oobStr.childOffsets = [0, 1, 0];
  oobStr.childLens = [1, 1, 0];
  oobStr.payloads = [0, 0, 99];
  oobStr.children = [1, 2];
  expectInflateError(oobStr, "OOB string index");

  // 2. OOB int index
  let oobInt = new FlatAst();
  oobInt.root = 0;
  oobInt.kinds = [NK_PROGRAM, NK_STMT_EXPR, NK_EXPR_INT];
  oobInt.starts = [0, 0, 0];
  oobInt.ends = [0, 1, 1];
  oobInt.astIds = [0, 1, 2];
  oobInt.childOffsets = [0, 1, 0];
  oobInt.childLens = [1, 1, 0];
  oobInt.payloads = [0, 0, 10]; // idx=5, isBig=0
  oobInt.children = [1, 2];
  expectInflateError(oobInt, "OOB int index");

  // 3. OOB bigint index & invalid non-decimal bigint string
  let oobBig = new FlatAst();
  oobBig.root = 0;
  oobBig.kinds = [NK_PROGRAM, NK_STMT_EXPR, NK_EXPR_BIGINT];
  oobBig.starts = [0, 0, 0];
  oobBig.ends = [0, 1, 1];
  oobBig.astIds = [0, 1, 2];
  oobBig.childOffsets = [0, 1, 0];
  oobBig.childLens = [1, 1, 0];
  oobBig.payloads = [0, 0, 1]; // idx=0, isBig=1
  oobBig.children = [1, 2];
  expectInflateError(oobBig, "OOB bigint index");

  oobBig.bigints = ["12abc"];
  expectInflateError(oobBig, "non-decimal bigint string");

  oobBig.bigints = ["-"];
  expectInflateError(oobBig, "bare minus bigint string");

  // 4. OOB float index
  let oobFloat = new FlatAst();
  oobFloat.root = 0;
  oobFloat.kinds = [NK_PROGRAM, NK_STMT_EXPR, NK_EXPR_FLOAT];
  oobFloat.starts = [0, 0, 0];
  oobFloat.ends = [0, 1, 1];
  oobFloat.astIds = [0, 1, 2];
  oobFloat.childOffsets = [0, 1, 0];
  oobFloat.childLens = [1, 1, 0];
  oobFloat.payloads = [0, 0, 7];
  oobFloat.children = [1, 2];
  expectInflateError(oobFloat, "OOB float index");

  // 5. OOB extra index (NK_STMT_LET reads extra[payload])
  let oobExtra = new FlatAst();
  oobExtra.root = 0;
  oobExtra.kinds = [NK_PROGRAM, NK_STMT_LET];
  oobExtra.starts = [0, 0];
  oobExtra.ends = [0, 1];
  oobExtra.astIds = [0, 1];
  oobExtra.childOffsets = [0, 0];
  oobExtra.childLens = [1, 0];
  oobExtra.payloads = [0, 42];
  oobExtra.children = [1];
  expectInflateError(oobExtra, "OOB extra index");

  // 6. FLAT_NONE in a required child slot (binary expr with FLAT_NONE operand)
  let noneChild = new FlatAst();
  noneChild.root = 0;
  noneChild.kinds = [NK_PROGRAM, NK_STMT_EXPR, NK_EXPR_BINARY, NK_EXPR_INT];
  noneChild.starts = [0, 0, 0, 0];
  noneChild.ends = [0, 1, 1, 1];
  noneChild.astIds = [0, 1, 2, 3];
  noneChild.childOffsets = [0, 1, 2, 0];
  noneChild.childLens = [1, 1, 2, 0];
  noneChild.payloads = [0, 0, 19, 0];
  noneChild.children = [1, 2, 3, FLAT_NONE];
  noneChild.ints = [1];
  expectInflateError(noneChild, "FLAT_NONE in required binary rhs");

  // 7. Short childLens underflow attempt (NK_STMT_FOR needs >= 3, NK_STMT_WHILE needs >= 1)
  let shortFor = new FlatAst();
  shortFor.root = 0;
  shortFor.kinds = [NK_PROGRAM, NK_STMT_FOR];
  shortFor.starts = [0, 0];
  shortFor.ends = [0, 1];
  shortFor.astIds = [0, 1];
  shortFor.childOffsets = [0, 0];
  shortFor.childLens = [1, 1];
  shortFor.payloads = [0, 0];
  shortFor.children = [1];
  expectInflateError(shortFor, "NK_STMT_FOR short childLens underflow");

  let shortWhile = new FlatAst();
  shortWhile.root = 0;
  shortWhile.kinds = [NK_PROGRAM, NK_STMT_WHILE];
  shortWhile.starts = [0, 0];
  shortWhile.ends = [0, 1];
  shortWhile.astIds = [0, 1];
  shortWhile.childOffsets = [0, 0];
  shortWhile.childLens = [1, 0];
  shortWhile.payloads = [0, 0];
  shortWhile.children = [1];
  expectInflateError(shortWhile, "NK_STMT_WHILE short childLens underflow");

  // 8. Mismatched child kinds (Stmt in Expr slot, Expr in Stmt slot)
  let stmtInExpr = new FlatAst();
  stmtInExpr.root = 0;
  stmtInExpr.kinds = [NK_PROGRAM, NK_STMT_EXPR, NK_STMT_RETURN];
  stmtInExpr.starts = [0, 0, 0];
  stmtInExpr.ends = [0, 1, 1];
  stmtInExpr.astIds = [0, 1, 2];
  stmtInExpr.childOffsets = [0, 1, 2];
  stmtInExpr.childLens = [1, 1, 1];
  stmtInExpr.payloads = [0, 0, 0];
  stmtInExpr.children = [1, 2, FLAT_NONE];
  expectInflateError(stmtInExpr, "Stmt kind inside Expr slot");

  let exprInStmt = new FlatAst();
  exprInStmt.root = 0;
  exprInStmt.kinds = [NK_PROGRAM, NK_EXPR_INT];
  exprInStmt.starts = [0, 0];
  exprInStmt.ends = [0, 1];
  exprInStmt.astIds = [0, 1];
  exprInStmt.childOffsets = [0, 0];
  exprInStmt.childLens = [1, 0];
  exprInStmt.payloads = [0, 0];
  exprInStmt.children = [1];
  exprInStmt.ints = [7];
  expectInflateError(exprInStmt, "Expr kind inside Stmt slot");
});

test("direct AST round-trip for IEEE 754 edge floats and i64 boundary bigints", () => {
  const edgeFloats: f64[] = [
    -0.0,
    0.0 / 0.0, // NaN
    1.0 / 0.0, // +Infinity
    -1.0 / 0.0, // -Infinity
    5e-324, // smallest positive subnormal
  ];
  const edgeBigInts: bigint[] = [
    -9223372036854775809n, // MIN_I64 - 1 (overflow bigint table)
    -9223372036854775808n, // exact MIN_I64 (i64 table)
    9223372036854775807n, // exact MAX_I64 (i64 table)
    9223372036854775808n, // MAX_I64 + 1 (overflow bigint table)
  ];

  let prog: Stmt[] = [];
  let nextAstId: usize = 1;
  for (let i: usize = 0; i < edgeFloats.length; i++) {
    const eid = nextAstId++;
    const sid = nextAstId++;
    prog.push({
      start: i,
      end: i + 1,
      id: sid,
      kind: "expr",
      expr: {
        start: i,
        end: i + 1,
        id: eid,
        kind: "float",
        value: edgeFloats[i]!,
      },
    });
  }
  for (let i: usize = 0; i < edgeBigInts.length; i++) {
    const eid = nextAstId++;
    const sid = nextAstId++;
    prog.push({
      start: 100 + i,
      end: 101 + i,
      id: sid,
      kind: "expr",
      expr: {
        start: 100 + i,
        end: 101 + i,
        id: eid,
        kind: "bigint",
        value: edgeBigInts[i]!,
      },
    });
  }

  const expected = stmtListSig(prog);
  const flat = flattenProgram(prog);
  // 2 bigints fit in i64, 2 overflow into decimal bigint side table.
  assert(flat.ints.length === 2, `expected 2 i64 entries, got ${flat.ints.length}`);
  assert(
    flat.bigints.length === 2,
    `expected 2 overflow bigint entries, got ${flat.bigints.length}`,
  );
  assert(
    flat.floats.length === edgeFloats.length,
    "expected all edge floats stored in float table",
  );

  let inflated: Stmt[] = [];
  try {
    inflated = inflateProgram(flat);
  } catch (e) {
    assert(false, `edge round-trip inflateProgram failed: ${e.message}`);
    return;
  }
  assert(
    expected === stmtListSig(inflated),
    "edge float/bigint flatten -> inflate bit-exact mismatch",
  );

  const bytes = encodeFlatAst(flat);
  let decoded = flat;
  try {
    decoded = decodeFlatAst(bytes);
  } catch (e) {
    assert(false, `edge round-trip decodeFlatAst failed: ${e.message}`);
    return;
  }
  let inflated2: Stmt[] = [];
  try {
    inflated2 = inflateProgram(decoded);
  } catch (e) {
    assert(false, `edge round-trip inflate after decode failed: ${e.message}`);
    return;
  }
  assert(
    expected === stmtListSig(inflated2),
    "edge float/bigint binary round-trip bit-exact mismatch",
  );
});
