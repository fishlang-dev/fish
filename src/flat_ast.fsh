// Memory-compact flat-array syntax tree store, lossless lowering from and to
// the parser's AST types, direct flat-array read accessors, and bounds-checked
// binary serialization for disk caches and saved std images.

import type {
  AssignOp,
  BinaryOp,
  ClassMember,
  ClassNode,
  Declarator,
  EnumMember,
  Expr,
  Func,
  Interface,
  JsName,
  MatchArm,
  Modifier,
  ObjectProp,
  Param,
  Pattern,
  PatternProp,
  PropertyName,
  Specifier,
  Stmt,
  SwitchCase,
  TupleElement,
  TypeAlias,
  TypeMember,
  TypeNode,
  TypeParam,
  UnaryOp,
} from "./parser.fsh";

export type Program = Stmt[];
export type FlatNodeId = u32;
export type FlatSpan = { start: u32; end: u32 };
export type ChildRange = { offset: u32; len: u32 };

// Sentinel for an absent optional child, string index, or array hole.
export const FLAT_NONE: u32 = 0xffffffff;

// Compact u8 node kind tags (0..142).
export const NK_PROGRAM: u8 = 0;

// Expr kinds (1..46)
export const NK_EXPR_INT: u8 = 1;
export const NK_EXPR_FLOAT: u8 = 2;
export const NK_EXPR_BIGINT: u8 = 3;
export const NK_EXPR_NULL: u8 = 4;
export const NK_EXPR_THIS: u8 = 5;
export const NK_EXPR_SUPER: u8 = 6;
export const NK_EXPR_REGEX: u8 = 7;
export const NK_EXPR_TEMPLATE: u8 = 8;
export const NK_EXPR_TAGGED: u8 = 9;
export const NK_EXPR_BOOL: u8 = 10;
export const NK_EXPR_STRING: u8 = 11;
export const NK_EXPR_IDENT: u8 = 12;
export const NK_EXPR_SPREAD: u8 = 13;
export const NK_EXPR_ARRAY: u8 = 14;
export const NK_EXPR_OBJECT: u8 = 15;
export const NK_EXPR_FUNCTION: u8 = 16;
export const NK_EXPR_ARROW: u8 = 17;
export const NK_EXPR_MEMBER: u8 = 18;
export const NK_EXPR_INDEX: u8 = 19;
export const NK_EXPR_CALL: u8 = 20;
export const NK_EXPR_NEW: u8 = 21;
export const NK_EXPR_INSTANTIATION: u8 = 22;
export const NK_EXPR_META: u8 = 23;
export const NK_EXPR_IMPORT: u8 = 24;
export const NK_EXPR_NON_NULL: u8 = 25;
export const NK_EXPR_THROW: u8 = 26;
export const NK_EXPR_CLASS: u8 = 27;
export const NK_EXPR_PRIVATE_NAME: u8 = 28;
export const NK_EXPR_UNARY: u8 = 29;
export const NK_EXPR_UPDATE: u8 = 30;
export const NK_EXPR_BINARY: u8 = 31;
export const NK_EXPR_CONDITIONAL: u8 = 32;
export const NK_EXPR_ASSIGN: u8 = 33;
export const NK_EXPR_PIPE: u8 = 34;
export const NK_EXPR_TOPIC: u8 = 35;
export const NK_EXPR_MATCH: u8 = 36;
export const NK_EXPR_COMPTIME: u8 = 37;
export const NK_EXPR_UNSAFE: u8 = 38;
export const NK_EXPR_DESTRUCTURE: u8 = 39;
export const NK_EXPR_SEQUENCE: u8 = 40;
export const NK_EXPR_YIELD: u8 = 41;
export const NK_EXPR_AS: u8 = 42;
export const NK_EXPR_SATISFIES: u8 = 43;
export const NK_EXPR_MATCHES: u8 = 44;
export const NK_EXPR_MATCHES_PATTERN: u8 = 45;
export const NK_EXPR_ASSERTION: u8 = 46;

// TypeNode kinds (47..63)
export const NK_TYPE_REF: u8 = 47;
export const NK_TYPE_LITERAL: u8 = 48;
export const NK_TYPE_ARRAY: u8 = 49;
export const NK_TYPE_TUPLE: u8 = 50;
export const NK_TYPE_OBJECT: u8 = 51;
export const NK_TYPE_FUNCTION: u8 = 52;
export const NK_TYPE_UNION: u8 = 53;
export const NK_TYPE_INTERSECTION: u8 = 54;
export const NK_TYPE_OPERATOR: u8 = 55;
export const NK_TYPE_INDEXED: u8 = 56;
export const NK_TYPE_QUERY: u8 = 57;
export const NK_TYPE_IMPORT: u8 = 58;
export const NK_TYPE_CONDITIONAL: u8 = 59;
export const NK_TYPE_INFER: u8 = 60;
export const NK_TYPE_TEMPLATE: u8 = 61;
export const NK_TYPE_MAPPED: u8 = 62;
export const NK_TYPE_PREDICATE: u8 = 63;

// Stmt kinds (64..98)
export const NK_STMT_EXPR: u8 = 64;
export const NK_STMT_LET: u8 = 65;
export const NK_STMT_RETURN: u8 = 66;
export const NK_STMT_IF: u8 = 67;
export const NK_STMT_WHILE: u8 = 68;
export const NK_STMT_DO_WHILE: u8 = 69;
export const NK_STMT_SWITCH: u8 = 70;
export const NK_STMT_LABELED: u8 = 71;
export const NK_STMT_BREAK: u8 = 72;
export const NK_STMT_CONTINUE: u8 = 73;
export const NK_STMT_THROW: u8 = 74;
export const NK_STMT_TRY: u8 = 75;
export const NK_STMT_FOR: u8 = 76;
export const NK_STMT_FOR_IN: u8 = 77;
export const NK_STMT_FOR_OF: u8 = 78;
export const NK_STMT_BLOCK: u8 = 79;
export const NK_STMT_EMPTY: u8 = 80;
export const NK_STMT_DEBUGGER: u8 = 81;
export const NK_STMT_ENUM: u8 = 82;
export const NK_STMT_NAMESPACE: u8 = 83;
export const NK_STMT_DECLARE: u8 = 84;
export const NK_STMT_COMPTIME: u8 = 85;
export const NK_STMT_UNSAFE: u8 = 86;
export const NK_STMT_IMPORT: u8 = 87;
export const NK_STMT_IMPORT_EQUALS: u8 = 88;
export const NK_STMT_EXPORT: u8 = 89;
export const NK_STMT_EXPORT_DEFAULT: u8 = 90;
export const NK_STMT_EXPORT_NAMED: u8 = 91;
export const NK_STMT_EXPORT_ALL: u8 = 92;
export const NK_STMT_EXPORT_ASSIGN: u8 = 93;
export const NK_STMT_EXPORT_AS_NAMESPACE: u8 = 94;
export const NK_STMT_TYPE_ALIAS: u8 = 95;
export const NK_STMT_INTERFACE: u8 = 96;
export const NK_STMT_FUNCTION: u8 = 97;
export const NK_STMT_CLASS: u8 = 98;

// Pattern kinds (99..112)
export const NK_PAT_IDENT: u8 = 99;
export const NK_PAT_OBJECT: u8 = 100;
export const NK_PAT_ARRAY: u8 = 101;
export const NK_PAT_DEFAULT: u8 = 102;
export const NK_PAT_EXPR: u8 = 103;
export const NK_PAT_WILDCARD: u8 = 104;
export const NK_PAT_LITERAL: u8 = 105;
export const NK_PAT_RANGE: u8 = 106;
export const NK_PAT_TEMPLATE: u8 = 107;
export const NK_PAT_REGEX: u8 = 108;
export const NK_PAT_TYPED: u8 = 109;
export const NK_PAT_AT: u8 = 110;
export const NK_PAT_VARIANT: u8 = 111;
export const NK_PAT_OR: u8 = 112;

// Auxiliary AST node kinds (113..142)
export const NK_TUPLE_ELEMENT: u8 = 113;
export const NK_TM_PROPERTY: u8 = 114;
export const NK_TM_METHOD: u8 = 115;
export const NK_TM_CALL: u8 = 116;
export const NK_TM_CONSTRUCT: u8 = 117;
export const NK_TM_INDEX: u8 = 118;
export const NK_TM_GET: u8 = 119;
export const NK_TM_SET: u8 = 120;
export const NK_OP_PROPERTY: u8 = 121;
export const NK_OP_SHORTHAND: u8 = 122;
export const NK_OP_SPREAD: u8 = 123;
export const NK_OP_METHOD: u8 = 124;
export const NK_OP_GET: u8 = 125;
export const NK_OP_SET: u8 = 126;
export const NK_CM_FIELD: u8 = 127;
export const NK_CM_METHOD: u8 = 128;
export const NK_CM_CONSTRUCTOR: u8 = 129;
export const NK_CM_GET: u8 = 130;
export const NK_CM_SET: u8 = 131;
export const NK_CM_INDEX: u8 = 132;
export const NK_CM_STATIC_BLOCK: u8 = 133;
export const NK_PARAM: u8 = 134;
export const NK_MATCH_ARM: u8 = 135;
export const NK_PATTERN_PROP: u8 = 136;
export const NK_SPECIFIER: u8 = 137;
export const NK_ENUM_MEMBER: u8 = 138;
export const NK_SWITCH_CASE: u8 = 139;
export const NK_DECLARATOR: u8 = 140;
export const NK_TYPE_PARAM: u8 = 141;
export const NK_JS_NAME: u8 = 142;

export const NK_MAX: u8 = 142;

// Average heap AST footprint per node measured in the compiler census (bytes).
const HEAP_BYTES_PER_NODE: usize = 246;

export type FlatAstStats = {
  nodeCount: usize;
  childPoolLen: usize;
  extraPoolLen: usize;
  stringCount: usize;
  intCount: usize;
  bigintCount: usize;
  floatCount: usize;
  flatBytes: usize;
  estimatedHeapBytes: usize;
  bytesPerNode: f64;
  savingsRatio: f64;
};

// Flat-array syntax tree store: parallel per-node arrays indexed by FlatNodeId,
// a contiguous child-id pool, and typed side tables for literals and metadata.
export class FlatAst {
  kinds: u8[] = [];
  starts: u32[] = [];
  ends: u32[] = [];
  astIds: u32[] = [];
  childOffsets: u32[] = [];
  childLens: u32[] = [];
  payloads: u32[] = [];
  children: u32[] = [];
  extra: u32[] = [];
  strings: string[] = [];
  ints: i64[] = [];
  bigints: string[] = [];
  floats: f64[] = [];
  root: FlatNodeId = 0;
}

// Transient string-interning state used only while flattening.
class FlattenCtx {
  flat: FlatAst = new FlatAst();
  stringIndex: Map<string, u32> = new Map<string, u32>();
}

// Operator and keyword lookup tables.
const BINARY_OPS: BinaryOp[] = [
  "??",
  "||",
  "&&",
  "|",
  "^",
  "&",
  "===",
  "!==",
  "==",
  "!=",
  "<",
  "<=",
  ">",
  ">=",
  "instanceof",
  "in",
  "<<",
  ">>",
  ">>>",
  "+",
  "-",
  "*",
  "/",
  "%",
  "**",
];

const UNARY_OPS: UnaryOp[] = [
  "-",
  "+",
  "!",
  "~",
  "typeof",
  "void",
  "delete",
  "await",
];

const ASSIGN_OPS: AssignOp[] = [
  "=",
  "+=",
  "-=",
  "*=",
  "/=",
  "%=",
  "**=",
  "<<=",
  ">>=",
  ">>>=",
  "&=",
  "|=",
  "^=",
  "&&=",
  "||=",
  "??=",
];

const MODIFIER_LIST: Modifier[] = [
  "public",
  "private",
  "protected",
  "static",
  "readonly",
  "abstract",
  "override",
  "declare",
  "accessor",
  "async",
];

const LET_KEYWORDS: ("let" | "const" | "var" | "using" | "await using")[] = [
  "let",
  "const",
  "var",
  "using",
  "await using",
];

const TYPE_OPS: ("keyof" | "readonly" | "unique")[] = [
  "keyof",
  "readonly",
  "unique",
];

const TYPE_PARAM_MODS: ("const" | "in" | "out")[] = ["const", "in", "out"];

function encodeBinaryOp(op: BinaryOp): u32 {
  for (let i: usize = 0; i < BINARY_OPS.length; i++) {
    if (BINARY_OPS[i]! === op) return i as u32;
  }
  return 0;
}

function decodeBinaryOp(code: u32): BinaryOp {
  const idx = code as usize;
  return idx < BINARY_OPS.length ? BINARY_OPS[idx]! : "+";
}

function encodeUnaryOp(op: UnaryOp): u32 {
  for (let i: usize = 0; i < UNARY_OPS.length; i++) {
    if (UNARY_OPS[i]! === op) return i as u32;
  }
  return 0;
}

function decodeUnaryOp(code: u32): UnaryOp {
  const idx = code as usize;
  return idx < UNARY_OPS.length ? UNARY_OPS[idx]! : "-";
}

function encodeAssignOp(op: AssignOp): u32 {
  for (let i: usize = 0; i < ASSIGN_OPS.length; i++) {
    if (ASSIGN_OPS[i]! === op) return i as u32;
  }
  return 0;
}

function decodeAssignOp(code: u32): AssignOp {
  const idx = code as usize;
  return idx < ASSIGN_OPS.length ? ASSIGN_OPS[idx]! : "=";
}

function encodeModifier(m: Modifier): u32 {
  for (let i: usize = 0; i < MODIFIER_LIST.length; i++) {
    if (MODIFIER_LIST[i]! === m) return i as u32;
  }
  return 0;
}

function decodeModifier(code: u32): Modifier {
  const idx = code as usize;
  return idx < MODIFIER_LIST.length ? MODIFIER_LIST[idx]! : "public";
}

function encodeLetKeyword(
  kw: "let" | "const" | "var" | "using" | "await using",
): u32 {
  for (let i: usize = 0; i < LET_KEYWORDS.length; i++) {
    if (LET_KEYWORDS[i]! === kw) return i as u32;
  }
  return 0;
}

function decodeLetKeyword(
  code: u32,
): "let" | "const" | "var" | "using" | "await using" {
  const idx = code as usize;
  return idx < LET_KEYWORDS.length ? LET_KEYWORDS[idx]! : "let";
}

function encodeTypeOp(op: "keyof" | "readonly" | "unique"): u32 {
  for (let i: usize = 0; i < TYPE_OPS.length; i++) {
    if (TYPE_OPS[i]! === op) return i as u32;
  }
  return 0;
}

function decodeTypeOp(code: u32): "keyof" | "readonly" | "unique" {
  const idx = code as usize;
  return idx < TYPE_OPS.length ? TYPE_OPS[idx]! : "readonly";
}

function encodeTypeParamMod(m: "const" | "in" | "out"): u32 {
  for (let i: usize = 0; i < TYPE_PARAM_MODS.length; i++) {
    if (TYPE_PARAM_MODS[i]! === m) return i as u32;
  }
  return 0;
}

function decodeTypeParamMod(code: u32): "const" | "in" | "out" {
  const idx = code as usize;
  return idx < TYPE_PARAM_MODS.length ? TYPE_PARAM_MODS[idx]! : "const";
}

function encodeMappedSign(s: "+" | "-" | undefined): u32 {
  if (s === "+") return 1;
  if (s === "-") return 2;
  return 0;
}

function decodeMappedSign(code: u32): "+" | "-" | undefined {
  if (code === 1) return "+";
  if (code === 2) return "-";
  return undefined;
}

// BigInt <-> i64 / decimal string lossless helpers.
const MIN_I64_BIG: bigint = -9223372036854775808n;
const MAX_I64_BIG: bigint = 9223372036854775807n;

function bigintFitsI64(v: bigint): boolean {
  return v >= MIN_I64_BIG && v <= MAX_I64_BIG;
}

function bigintToI64(v: bigint): i64 {
  const lo = Number((v & 0xffffffffn).toString())! as i64;
  const hi = Number(((v >> 32n) & 0xffffffffn).toString())! as i64;
  return (hi << 32) | (lo & 0xffffffff);
}

/** @throws {Error} */
function parseDecimalBigInt(text: string): bigint {
  if (text.length === 0) {
    throw new Error("FlatAst invalid empty bigint string");
  }
  let neg = false;
  let start: usize = 0;
  if (text.charCodeAt(0) === 45) {
    neg = true;
    start = 1;
  }
  if (start >= text.length) {
    throw new Error(`FlatAst invalid bigint string '${text}'`);
  }
  let acc: bigint = 0n;
  for (let i: usize = start; i < text.length; i++) {
    const ch = text.charCodeAt(i);
    if (ch < 48 || ch > 57) {
      throw new Error(`FlatAst invalid decimal digit in bigint string '${text}'`);
    }
    acc = acc * 10n + BigInt(ch - 48);
  }
  return neg ? -acc : acc;
}

// Low-level flat-array allocation helpers.
function allocNode(
  ctx: Mut<FlattenCtx>,
  kind: u8,
  start: usize,
  end: usize,
  astId: usize,
): FlatNodeId {
  const id = ctx.flat.kinds.length as FlatNodeId;
  ctx.flat.kinds.push(kind);
  ctx.flat.starts.push(start as u32);
  ctx.flat.ends.push(end as u32);
  ctx.flat.astIds.push(astId as u32);
  ctx.flat.childOffsets.push(0);
  ctx.flat.childLens.push(0);
  ctx.flat.payloads.push(0);
  return id;
}

function setChildren(
  ctx: Mut<FlattenCtx>,
  id: FlatNodeId,
  ids: Ref<FlatNodeId[]>,
): void {
  const off = ctx.flat.children.length as u32;
  for (let i: usize = 0; i < ids.length; i++) {
    ctx.flat.children.push(ids[i]!);
  }
  ctx.flat.childOffsets[id as usize] = off;
  ctx.flat.childLens[id as usize] = ids.length as u32;
}

function setChildren1(
  ctx: Mut<FlattenCtx>,
  id: FlatNodeId,
  c0: FlatNodeId,
): void {
  const off = ctx.flat.children.length as u32;
  ctx.flat.children.push(c0);
  ctx.flat.childOffsets[id as usize] = off;
  ctx.flat.childLens[id as usize] = 1;
}

function setChildren2(
  ctx: Mut<FlattenCtx>,
  id: FlatNodeId,
  c0: FlatNodeId,
  c1: FlatNodeId,
): void {
  const off = ctx.flat.children.length as u32;
  ctx.flat.children.push(c0);
  ctx.flat.children.push(c1);
  ctx.flat.childOffsets[id as usize] = off;
  ctx.flat.childLens[id as usize] = 2;
}

function setChildren3(
  ctx: Mut<FlattenCtx>,
  id: FlatNodeId,
  c0: FlatNodeId,
  c1: FlatNodeId,
  c2: FlatNodeId,
): void {
  const off = ctx.flat.children.length as u32;
  ctx.flat.children.push(c0);
  ctx.flat.children.push(c1);
  ctx.flat.children.push(c2);
  ctx.flat.childOffsets[id as usize] = off;
  ctx.flat.childLens[id as usize] = 3;
}

function internString(ctx: Mut<FlattenCtx>, s: string): u32 {
  const existing = ctx.stringIndex.get(s);
  if (existing !== undefined) return existing;
  const idx = ctx.flat.strings.length as u32;
  ctx.flat.strings.push(s);
  ctx.stringIndex.set(s, idx);
  return idx;
}

function internOptString(ctx: Mut<FlattenCtx>, s: string | undefined): u32 {
  return s === undefined ? FLAT_NONE : internString(ctx, s);
}

function pushBigIntPayload(ctx: Mut<FlattenCtx>, v: bigint): u32 {
  if (bigintFitsI64(v)) {
    const idx = ctx.flat.ints.length as u32;
    ctx.flat.ints.push(bigintToI64(v));
    return idx << 1;
  }
  const idx = ctx.flat.bigints.length as u32;
  ctx.flat.bigints.push(v.toString());
  return (idx << 1) | 1;
}

function pushFloat(ctx: Mut<FlattenCtx>, v: f64): u32 {
  const idx = ctx.flat.floats.length as u32;
  ctx.flat.floats.push(v);
  return idx;
}

function pushExtra(ctx: Mut<FlattenCtx>, vals: Ref<u32[]>): u32 {
  const off = ctx.flat.extra.length as u32;
  for (let i: usize = 0; i < vals.length; i++) {
    ctx.flat.extra.push(vals[i]!);
  }
  return off;
}

function pushStringList(
  ctx: Mut<FlattenCtx>,
  out: Mut<u32[]>,
  list: Ref<string[]>,
): void {
  out.push(list.length as u32);
  for (let i: usize = 0; i < list.length; i++) {
    out.push(internString(ctx, list[i]!));
  }
}

function pushOptStringList(
  ctx: Mut<FlattenCtx>,
  out: Mut<u32[]>,
  list: Ref<string[] | undefined>,
): void {
  if (list === undefined) {
    out.push(FLAT_NONE);
    return;
  }
  pushStringList(ctx, out, list);
}

function pushModifierList(out: Mut<u32[]>, mods: Ref<Modifier[]>): void {
  out.push(mods.length as u32);
  for (let i: usize = 0; i < mods.length; i++) {
    out.push(encodeModifier(mods[i]!));
  }
}

function pushPropertyName(
  ctx: Mut<FlattenCtx>,
  key: Ref<PropertyName>,
  kids: Mut<FlatNodeId[]>,
): u32 {
  if (typeof key === "string") {
    return internString(ctx, key);
  }
  kids.push(flattenExpr(ctx, key));
  return FLAT_NONE;
}

// ============================================================================
// Flattening: AST -> FlatAst
// ============================================================================

export function flattenProgram(prog: Ref<Program>): FlatAst {
  let ctx = new FlattenCtx();
  const root = allocNode(ctx, NK_PROGRAM, 0, 0, 0);
  let kids: FlatNodeId[] = [];
  for (let i: usize = 0; i < prog.length; i++) {
    kids.push(flattenStmt(ctx, prog[i]!));
  }
  setChildren(ctx, root, kids);
  ctx.flat.root = root;
  return ctx.flat;
}

function flattenExprList(
  ctx: Mut<FlattenCtx>,
  xs: Ref<Expr[]>,
  kids: Mut<FlatNodeId[]>,
): u32 {
  for (let i: usize = 0; i < xs.length; i++) {
    kids.push(flattenExpr(ctx, xs[i]!));
  }
  return xs.length as u32;
}

function flattenStmtList(
  ctx: Mut<FlattenCtx>,
  xs: Ref<Stmt[]>,
  kids: Mut<FlatNodeId[]>,
): u32 {
  for (let i: usize = 0; i < xs.length; i++) {
    kids.push(flattenStmt(ctx, xs[i]!));
  }
  return xs.length as u32;
}

function flattenTypeList(
  ctx: Mut<FlattenCtx>,
  xs: Ref<TypeNode[]>,
  kids: Mut<FlatNodeId[]>,
): u32 {
  for (let i: usize = 0; i < xs.length; i++) {
    kids.push(flattenTypeNode(ctx, xs[i]!));
  }
  return xs.length as u32;
}

function flattenTypeParamList(
  ctx: Mut<FlattenCtx>,
  xs: Ref<TypeParam[]>,
  kids: Mut<FlatNodeId[]>,
): u32 {
  for (let i: usize = 0; i < xs.length; i++) {
    kids.push(flattenTypeParam(ctx, xs[i]!));
  }
  return xs.length as u32;
}

function flattenParamList(
  ctx: Mut<FlattenCtx>,
  xs: Ref<Param[]>,
  kids: Mut<FlatNodeId[]>,
): u32 {
  for (let i: usize = 0; i < xs.length; i++) {
    kids.push(flattenParam(ctx, xs[i]!));
  }
  return xs.length as u32;
}

function flattenPatternList(
  ctx: Mut<FlattenCtx>,
  xs: Ref<Pattern[]>,
  kids: Mut<FlatNodeId[]>,
): u32 {
  for (let i: usize = 0; i < xs.length; i++) {
    kids.push(flattenPattern(ctx, xs[i]!));
  }
  return xs.length as u32;
}

function flattenClassCommon(
  ctx: Mut<FlattenCtx>,
  kind: u8,
  c: Ref<ClassNode>,
): FlatNodeId {
  const id = allocNode(ctx, kind, c.start, c.end, c.id);
  let kids: FlatNodeId[] = [];
  const decCount = flattenExprList(ctx, c.decorators, kids);
  const tpCount = flattenTypeParamList(ctx, c.typeParams, kids);
  const extId = c.extends !== undefined ? flattenExpr(ctx, c.extends) : FLAT_NONE;
  kids.push(extId);
  const implCount = flattenTypeList(ctx, c.implements, kids);
  for (let i: usize = 0; i < c.members.length; i++) {
    kids.push(flattenClassMember(ctx, c.members[i]!));
  }
  const memCount = c.members.length as u32;
  let marksCount: u32 = FLAT_NONE;
  if (c.marks !== undefined) {
    marksCount = flattenExprList(ctx, c.marks, kids);
  }
  setChildren(ctx, id, kids);

  let ex: u32[] = [
    internOptString(ctx, c.name),
    c.abstract ? 1 : 0,
    internOptString(ctx, c.doc),
    decCount,
    tpCount,
    implCount,
    memCount,
    marksCount,
  ];
  pushOptStringList(ctx, ex, c.derives);
  ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
  return id;
}

function flattenExpr(ctx: Mut<FlattenCtx>, e: Ref<Expr>): FlatNodeId {
  switch (e.kind) {
    case "int": {
      const id = allocNode(ctx, NK_EXPR_INT, e.start, e.end, e.id);
      ctx.flat.payloads[id as usize] = pushBigIntPayload(ctx, e.value);
      return id;
    }
    case "float": {
      const id = allocNode(ctx, NK_EXPR_FLOAT, e.start, e.end, e.id);
      ctx.flat.payloads[id as usize] = pushFloat(ctx, e.value);
      return id;
    }
    case "bigint": {
      const id = allocNode(ctx, NK_EXPR_BIGINT, e.start, e.end, e.id);
      ctx.flat.payloads[id as usize] = pushBigIntPayload(ctx, e.value);
      return id;
    }
    case "null":
      return allocNode(ctx, NK_EXPR_NULL, e.start, e.end, e.id);
    case "this":
      return allocNode(ctx, NK_EXPR_THIS, e.start, e.end, e.id);
    case "super":
      return allocNode(ctx, NK_EXPR_SUPER, e.start, e.end, e.id);
    case "regex": {
      const id = allocNode(ctx, NK_EXPR_REGEX, e.start, e.end, e.id);
      const ex: u32[] = [
        internString(ctx, e.pattern),
        internString(ctx, e.flags),
      ];
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
    case "template": {
      const id = allocNode(ctx, NK_EXPR_TEMPLATE, e.start, e.end, e.id);
      let kids: FlatNodeId[] = [];
      flattenExprList(ctx, e.exprs, kids);
      setChildren(ctx, id, kids);
      let ex: u32[] = [];
      pushStringList(ctx, ex, e.quasis);
      pushStringList(ctx, ex, e.raw);
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
    case "tagged": {
      const id = allocNode(ctx, NK_EXPR_TAGGED, e.start, e.end, e.id);
      let kids: FlatNodeId[] = [flattenExpr(ctx, e.tag)];
      const taCount = flattenTypeList(ctx, e.typeArgs, kids);
      kids.push(flattenExpr(ctx, e.template));
      setChildren(ctx, id, kids);
      ctx.flat.payloads[id as usize] = taCount;
      return id;
    }
    case "bool": {
      const id = allocNode(ctx, NK_EXPR_BOOL, e.start, e.end, e.id);
      ctx.flat.payloads[id as usize] = e.value ? 1 : 0;
      return id;
    }
    case "string": {
      const id = allocNode(ctx, NK_EXPR_STRING, e.start, e.end, e.id);
      ctx.flat.payloads[id as usize] = internString(ctx, e.value);
      return id;
    }
    case "ident": {
      const id = allocNode(ctx, NK_EXPR_IDENT, e.start, e.end, e.id);
      ctx.flat.payloads[id as usize] = internString(ctx, e.name);
      return id;
    }
    case "spread": {
      const id = allocNode(ctx, NK_EXPR_SPREAD, e.start, e.end, e.id);
      const c0 = flattenExpr(ctx, e.value);
      setChildren1(ctx, id, c0);
      return id;
    }
    case "array": {
      const id = allocNode(ctx, NK_EXPR_ARRAY, e.start, e.end, e.id);
      let kids: FlatNodeId[] = [];
      for (let i: usize = 0; i < e.elements.length; i++) {
        const el: Ref<Expr | undefined> = e.elements[i];
        kids.push(el !== undefined ? flattenExpr(ctx, el) : FLAT_NONE);
      }
      setChildren(ctx, id, kids);
      return id;
    }
    case "object": {
      const id = allocNode(ctx, NK_EXPR_OBJECT, e.start, e.end, e.id);
      let kids: FlatNodeId[] = [];
      for (let i: usize = 0; i < e.props.length; i++) {
        kids.push(flattenObjectProp(ctx, e.props[i]!));
      }
      setChildren(ctx, id, kids);
      return id;
    }
    case "function": {
      const id = allocNode(ctx, NK_EXPR_FUNCTION, e.start, e.end, e.id);
      let kids: FlatNodeId[] = [];
      const tpCount = flattenTypeParamList(ctx, e.typeParams, kids);
      const pCount = flattenParamList(ctx, e.params, kids);
      kids.push(
        e.returnType !== undefined ? flattenTypeNode(ctx, e.returnType) : FLAT_NONE,
      );
      const bCount = flattenStmtList(ctx, e.body, kids);
      setChildren(ctx, id, kids);
      const flags: u32 = ((e.async ? 1 : 0) | (e.generator ? 2 : 0)) as u32;
      const ex: u32[] = [
        internOptString(ctx, e.name),
        flags,
        tpCount,
        pCount,
        bCount,
      ];
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
    case "arrow": {
      const id = allocNode(ctx, NK_EXPR_ARROW, e.start, e.end, e.id);
      let kids: FlatNodeId[] = [];
      const tpCount = flattenTypeParamList(ctx, e.typeParams, kids);
      const pCount = flattenParamList(ctx, e.params, kids);
      kids.push(
        e.returnType !== undefined ? flattenTypeNode(ctx, e.returnType) : FLAT_NONE,
      );
      kids.push(
        e.throws !== undefined ? flattenTypeNode(ctx, e.throws) : FLAT_NONE,
      );
      let bodyIsExpr = false;
      let bCount: u32 = 0;
      if (Array.isArray(e.body)) {
        bCount = flattenStmtList(ctx, e.body, kids);
      } else {
        bodyIsExpr = true;
        kids.push(flattenExpr(ctx, e.body));
        bCount = 1;
      }
      setChildren(ctx, id, kids);
      const flags: u32 =
        ((e.move ? 1 : 0) | (e.async ? 2 : 0) | (bodyIsExpr ? 4 : 0)) as u32;
      const ex: u32[] = [flags, tpCount, pCount, bCount];
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
    case "member": {
      const id = allocNode(ctx, NK_EXPR_MEMBER, e.start, e.end, e.id);
      const c0 = flattenExpr(ctx, e.object);
      setChildren1(ctx, id, c0);
      const sIdx = internString(ctx, e.name);
      ctx.flat.payloads[id as usize] = (sIdx << 1) | (e.optional ? 1 : 0);
      return id;
    }
    case "index": {
      const id = allocNode(ctx, NK_EXPR_INDEX, e.start, e.end, e.id);
      const c0 = flattenExpr(ctx, e.object);
      const c1 = flattenExpr(ctx, e.index);
      setChildren2(ctx, id, c0, c1);
      ctx.flat.payloads[id as usize] = e.optional ? 1 : 0;
      return id;
    }
    case "call": {
      const id = allocNode(ctx, NK_EXPR_CALL, e.start, e.end, e.id);
      let kids: FlatNodeId[] = [flattenExpr(ctx, e.callee)];
      const taCount = flattenTypeList(ctx, e.typeArgs, kids);
      const argCount = flattenExprList(ctx, e.args, kids);
      setChildren(ctx, id, kids);
      const flags: u32 =
        ((e.optional ? 1 : 0) | (e.implementation === true ? 2 : 0)) as u32;
      const ex: u32[] = [
        flags,
        taCount,
        argCount,
        internOptString(ctx, e.shown),
      ];
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
    case "new": {
      const id = allocNode(ctx, NK_EXPR_NEW, e.start, e.end, e.id);
      let kids: FlatNodeId[] = [flattenExpr(ctx, e.callee)];
      const taCount = flattenTypeList(ctx, e.typeArgs, kids);
      let argCount: u32 = FLAT_NONE;
      if (e.args !== undefined) {
        argCount = flattenExprList(ctx, e.args, kids);
      }
      setChildren(ctx, id, kids);
      const ex: u32[] = [taCount, argCount];
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
    case "instantiation": {
      const id = allocNode(ctx, NK_EXPR_INSTANTIATION, e.start, e.end, e.id);
      let kids: FlatNodeId[] = [flattenExpr(ctx, e.expr)];
      flattenTypeList(ctx, e.typeArgs, kids);
      setChildren(ctx, id, kids);
      return id;
    }
    case "meta": {
      const id = allocNode(ctx, NK_EXPR_META, e.start, e.end, e.id);
      ctx.flat.payloads[id as usize] = e.name === "import.meta" ? 0 : 1;
      return id;
    }
    case "import": {
      const id = allocNode(ctx, NK_EXPR_IMPORT, e.start, e.end, e.id);
      let kids: FlatNodeId[] = [];
      flattenExprList(ctx, e.args, kids);
      setChildren(ctx, id, kids);
      return id;
    }
    case "nonNull": {
      const id = allocNode(ctx, NK_EXPR_NON_NULL, e.start, e.end, e.id);
      const exprId = flattenExpr(ctx, e.expr);
      const narrowsId =
        e.narrows !== undefined ? flattenTypeNode(ctx, e.narrows) : FLAT_NONE;
      setChildren2(ctx, id, exprId, narrowsId);
      const redCode: u32 =
        e.redundant === undefined ? 0 : e.redundant ? 2 : 1;
      const ex: u32[] = [redCode, internOptString(ctx, e.reason)];
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
    case "throw": {
      const id = allocNode(ctx, NK_EXPR_THROW, e.start, e.end, e.id);
      const c0 = flattenExpr(ctx, e.value);
      setChildren1(ctx, id, c0);
      return id;
    }
    case "class":
      return flattenClassCommon(ctx, NK_EXPR_CLASS, e);
    case "privateName": {
      const id = allocNode(ctx, NK_EXPR_PRIVATE_NAME, e.start, e.end, e.id);
      ctx.flat.payloads[id as usize] = internString(ctx, e.name);
      return id;
    }
    case "unary": {
      const id = allocNode(ctx, NK_EXPR_UNARY, e.start, e.end, e.id);
      const c0 = flattenExpr(ctx, e.operand);
      setChildren1(ctx, id, c0);
      ctx.flat.payloads[id as usize] = encodeUnaryOp(e.op);
      return id;
    }
    case "update": {
      const id = allocNode(ctx, NK_EXPR_UPDATE, e.start, e.end, e.id);
      const c0 = flattenExpr(ctx, e.operand);
      setChildren1(ctx, id, c0);
      const opBit: u32 = e.op === "++" ? 0 : 2;
      ctx.flat.payloads[id as usize] = opBit | (e.prefix ? 1 : 0);
      return id;
    }
    case "binary": {
      const id = allocNode(ctx, NK_EXPR_BINARY, e.start, e.end, e.id);
      const c0 = flattenExpr(ctx, e.left);
      const c1 = flattenExpr(ctx, e.right);
      setChildren2(ctx, id, c0, c1);
      ctx.flat.payloads[id as usize] = encodeBinaryOp(e.op);
      return id;
    }
    case "conditional": {
      const id = allocNode(ctx, NK_EXPR_CONDITIONAL, e.start, e.end, e.id);
      const c0 = flattenExpr(ctx, e.cond);
      const c1 = flattenExpr(ctx, e.then);
      const c2 = flattenExpr(ctx, e.else);
      setChildren3(ctx, id, c0, c1, c2);
      return id;
    }
    case "assign": {
      const id = allocNode(ctx, NK_EXPR_ASSIGN, e.start, e.end, e.id);
      const c0 = flattenExpr(ctx, e.target);
      const c1 = flattenExpr(ctx, e.value);
      setChildren2(ctx, id, c0, c1);
      ctx.flat.payloads[id as usize] = encodeAssignOp(e.op);
      return id;
    }
    case "pipe": {
      const id = allocNode(ctx, NK_EXPR_PIPE, e.start, e.end, e.id);
      const c0 = flattenExpr(ctx, e.value);
      const c1 = flattenExpr(ctx, e.body);
      setChildren2(ctx, id, c0, c1);
      return id;
    }
    case "topic":
      return allocNode(ctx, NK_EXPR_TOPIC, e.start, e.end, e.id);
    case "match": {
      const id = allocNode(ctx, NK_EXPR_MATCH, e.start, e.end, e.id);
      let kids: FlatNodeId[] = [flattenExpr(ctx, e.subject)];
      for (let i: usize = 0; i < e.arms.length; i++) {
        kids.push(flattenMatchArm(ctx, e.arms[i]!));
      }
      setChildren(ctx, id, kids);
      return id;
    }
    case "comptime": {
      const id = allocNode(ctx, NK_EXPR_COMPTIME, e.start, e.end, e.id);
      const c0 = flattenExpr(ctx, e.expr);
      setChildren1(ctx, id, c0);
      return id;
    }
    case "unsafe": {
      const id = allocNode(ctx, NK_EXPR_UNSAFE, e.start, e.end, e.id);
      const c0 = flattenExpr(ctx, e.expr);
      setChildren1(ctx, id, c0);
      return id;
    }
    case "destructure": {
      const id = allocNode(ctx, NK_EXPR_DESTRUCTURE, e.start, e.end, e.id);
      const c0 = flattenPattern(ctx, e.pattern);
      const c1 = flattenExpr(ctx, e.value);
      setChildren2(ctx, id, c0, c1);
      return id;
    }
    case "sequence": {
      const id = allocNode(ctx, NK_EXPR_SEQUENCE, e.start, e.end, e.id);
      let kids: FlatNodeId[] = [];
      flattenExprList(ctx, e.exprs, kids);
      setChildren(ctx, id, kids);
      return id;
    }
    case "yield": {
      const id = allocNode(ctx, NK_EXPR_YIELD, e.start, e.end, e.id);
      const valId =
        e.value !== undefined ? flattenExpr(ctx, e.value) : FLAT_NONE;
      setChildren1(ctx, id, valId);
      ctx.flat.payloads[id as usize] = e.delegate ? 1 : 0;
      return id;
    }
    case "as": {
      const id = allocNode(ctx, NK_EXPR_AS, e.start, e.end, e.id);
      const c0 = flattenExpr(ctx, e.expr);
      const c1 = flattenTypeNode(ctx, e.type);
      setChildren2(ctx, id, c0, c1);
      return id;
    }
    case "satisfies": {
      const id = allocNode(ctx, NK_EXPR_SATISFIES, e.start, e.end, e.id);
      const c0 = flattenExpr(ctx, e.expr);
      const c1 = flattenTypeNode(ctx, e.type);
      setChildren2(ctx, id, c0, c1);
      return id;
    }
    case "matches": {
      const id = allocNode(ctx, NK_EXPR_MATCHES, e.start, e.end, e.id);
      const c0 = flattenExpr(ctx, e.expr);
      const c1 = flattenTypeNode(ctx, e.type);
      setChildren2(ctx, id, c0, c1);
      return id;
    }
    case "matchesPattern": {
      const id = allocNode(ctx, NK_EXPR_MATCHES_PATTERN, e.start, e.end, e.id);
      const c0 = flattenExpr(ctx, e.expr);
      const c1 = flattenPattern(ctx, e.pattern);
      setChildren2(ctx, id, c0, c1);
      return id;
    }
    case "assertion": {
      const id = allocNode(ctx, NK_EXPR_ASSERTION, e.start, e.end, e.id);
      const c0 = flattenTypeNode(ctx, e.type);
      const c1 = flattenExpr(ctx, e.expr);
      setChildren2(ctx, id, c0, c1);
      return id;
    }
  }
}

function flattenTypeNode(ctx: Mut<FlattenCtx>, t: Ref<TypeNode>): FlatNodeId {
  switch (t.kind) {
    case "ref": {
      const id = allocNode(ctx, NK_TYPE_REF, t.start, t.end, t.id);
      let kids: FlatNodeId[] = [];
      flattenTypeList(ctx, t.args, kids);
      setChildren(ctx, id, kids);
      ctx.flat.payloads[id as usize] = internString(ctx, t.name);
      return id;
    }
    case "literal": {
      const id = allocNode(ctx, NK_TYPE_LITERAL, t.start, t.end, t.id);
      const c0 = flattenExpr(ctx, t.value);
      setChildren1(ctx, id, c0);
      return id;
    }
    case "array": {
      const id = allocNode(ctx, NK_TYPE_ARRAY, t.start, t.end, t.id);
      const c0 = flattenTypeNode(ctx, t.element);
      setChildren1(ctx, id, c0);
      return id;
    }
    case "tuple": {
      const id = allocNode(ctx, NK_TYPE_TUPLE, t.start, t.end, t.id);
      let kids: FlatNodeId[] = [];
      for (let i: usize = 0; i < t.elements.length; i++) {
        kids.push(flattenTupleElement(ctx, t.elements[i]!));
      }
      setChildren(ctx, id, kids);
      return id;
    }
    case "object": {
      const id = allocNode(ctx, NK_TYPE_OBJECT, t.start, t.end, t.id);
      let kids: FlatNodeId[] = [];
      for (let i: usize = 0; i < t.members.length; i++) {
        kids.push(flattenTypeMember(ctx, t.members[i]!));
      }
      setChildren(ctx, id, kids);
      return id;
    }
    case "function": {
      const id = allocNode(ctx, NK_TYPE_FUNCTION, t.start, t.end, t.id);
      let kids: FlatNodeId[] = [];
      const tpCount = flattenTypeParamList(ctx, t.typeParams, kids);
      const pCount = flattenParamList(ctx, t.params, kids);
      kids.push(flattenTypeNode(ctx, t.returns));
      kids.push(
        t.throws !== undefined ? flattenTypeNode(ctx, t.throws) : FLAT_NONE,
      );
      setChildren(ctx, id, kids);
      const flags: u32 = ((t.construct ? 1 : 0) | (t.abstract ? 2 : 0)) as u32;
      const ex: u32[] = [flags, tpCount, pCount];
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
    case "union": {
      const id = allocNode(ctx, NK_TYPE_UNION, t.start, t.end, t.id);
      let kids: FlatNodeId[] = [];
      flattenTypeList(ctx, t.types, kids);
      setChildren(ctx, id, kids);
      return id;
    }
    case "intersection": {
      const id = allocNode(ctx, NK_TYPE_INTERSECTION, t.start, t.end, t.id);
      let kids: FlatNodeId[] = [];
      flattenTypeList(ctx, t.types, kids);
      setChildren(ctx, id, kids);
      return id;
    }
    case "operator": {
      const id = allocNode(ctx, NK_TYPE_OPERATOR, t.start, t.end, t.id);
      const c0 = flattenTypeNode(ctx, t.type);
      setChildren1(ctx, id, c0);
      ctx.flat.payloads[id as usize] = encodeTypeOp(t.op);
      return id;
    }
    case "indexed": {
      const id = allocNode(ctx, NK_TYPE_INDEXED, t.start, t.end, t.id);
      const c0 = flattenTypeNode(ctx, t.object);
      const c1 = flattenTypeNode(ctx, t.index);
      setChildren2(ctx, id, c0, c1);
      return id;
    }
    case "query": {
      const id = allocNode(ctx, NK_TYPE_QUERY, t.start, t.end, t.id);
      const c0 = flattenTypeNode(ctx, t.target);
      setChildren1(ctx, id, c0);
      return id;
    }
    case "import": {
      const id = allocNode(ctx, NK_TYPE_IMPORT, t.start, t.end, t.id);
      let kids: FlatNodeId[] = [];
      flattenTypeList(ctx, t.args, kids);
      setChildren(ctx, id, kids);
      const ex: u32[] = [
        internString(ctx, t.module),
        internOptString(ctx, t.name),
      ];
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
    case "conditional": {
      const id = allocNode(ctx, NK_TYPE_CONDITIONAL, t.start, t.end, t.id);
      const kids: FlatNodeId[] = [
        flattenTypeNode(ctx, t.check),
        flattenTypeNode(ctx, t.extends),
        flattenTypeNode(ctx, t.then),
        flattenTypeNode(ctx, t.else),
      ];
      setChildren(ctx, id, kids);
      return id;
    }
    case "infer": {
      const id = allocNode(ctx, NK_TYPE_INFER, t.start, t.end, t.id);
      const cId =
        t.constraint !== undefined
          ? flattenTypeNode(ctx, t.constraint)
          : FLAT_NONE;
      setChildren1(ctx, id, cId);
      ctx.flat.payloads[id as usize] = internString(ctx, t.name);
      return id;
    }
    case "template": {
      const id = allocNode(ctx, NK_TYPE_TEMPLATE, t.start, t.end, t.id);
      let kids: FlatNodeId[] = [];
      flattenTypeList(ctx, t.types, kids);
      setChildren(ctx, id, kids);
      let ex: u32[] = [];
      pushStringList(ctx, ex, t.quasis);
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
    case "mapped": {
      const id = allocNode(ctx, NK_TYPE_MAPPED, t.start, t.end, t.id);
      const c0 = flattenTypeNode(ctx, t.constraint);
      const c1 = t.as !== undefined ? flattenTypeNode(ctx, t.as) : FLAT_NONE;
      const c2 = t.type !== undefined ? flattenTypeNode(ctx, t.type) : FLAT_NONE;
      setChildren3(ctx, id, c0, c1, c2);
      const flags: u32 =
        encodeMappedSign(t.readonly) | (encodeMappedSign(t.optional) << 2);
      const ex: u32[] = [internString(ctx, t.name), flags];
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
    case "predicate": {
      const id = allocNode(ctx, NK_TYPE_PREDICATE, t.start, t.end, t.id);
      const c0 = t.type !== undefined ? flattenTypeNode(ctx, t.type) : FLAT_NONE;
      setChildren1(ctx, id, c0);
      const sIdx = internString(ctx, t.name);
      ctx.flat.payloads[id as usize] = (sIdx << 1) | (t.asserts ? 1 : 0);
      return id;
    }
  }
}

function flattenFunc(ctx: Mut<FlattenCtx>, f: Ref<Func>): FlatNodeId {
  const id = allocNode(ctx, NK_STMT_FUNCTION, f.start, f.end, f.id);
  let kids: FlatNodeId[] = [];
  const tpCount = flattenTypeParamList(ctx, f.typeParams, kids);
  const pCount = flattenParamList(ctx, f.params, kids);
  kids.push(
    f.returnType !== undefined ? flattenTypeNode(ctx, f.returnType) : FLAT_NONE,
  );
  kids.push(
    f.throws !== undefined ? flattenTypeNode(ctx, f.throws) : FLAT_NONE,
  );
  let bodyCount: u32 = FLAT_NONE;
  if (f.body !== undefined) {
    bodyCount = flattenStmtList(ctx, f.body, kids);
  }
  let decCount: u32 = FLAT_NONE;
  if (f.decorators !== undefined) {
    decCount = flattenExprList(ctx, f.decorators, kids);
  }
  kids.push(f.js !== undefined ? flattenJsName(ctx, f.js) : FLAT_NONE);
  let marksCount: u32 = FLAT_NONE;
  if (f.marks !== undefined) {
    marksCount = flattenExprList(ctx, f.marks, kids);
  }
  setChildren(ctx, id, kids);

  const flags: u32 =
    ((f.async ? 1 : 0) |
      (f.generator ? 2 : 0) |
      (f.macro ? 4 : 0) |
      (f.lint === true ? 8 : 0) |
      (f.signature === true ? 16 : 0) |
      (f.blocking === true ? 32 : 0) |
      (f.noPanic === true ? 64 : 0) |
      (f.probe === true ? 128 : 0) |
      (f.weak === true ? 256 : 0) |
      (f.init === true ? 512 : 0) |
      (f.tailcall === true ? 1024 : 0)) as u32;

  let ex: u32[] = [
    internString(ctx, f.name),
    flags,
    internOptString(ctx, f.doc),
    tpCount,
    pCount,
    bodyCount,
    decCount,
    marksCount,
  ];
  pushOptStringList(ctx, ex, f.overloadNames);
  pushOptStringList(ctx, ex, f.hints);
  ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
  return id;
}

function flattenStmt(ctx: Mut<FlattenCtx>, s: Ref<Stmt>): FlatNodeId {
  switch (s.kind) {
    case "expr": {
      const id = allocNode(ctx, NK_STMT_EXPR, s.start, s.end, s.id);
      const c0 = flattenExpr(ctx, s.expr);
      setChildren1(ctx, id, c0);
      return id;
    }
    case "let": {
      const id = allocNode(ctx, NK_STMT_LET, s.start, s.end, s.id);
      let kids: FlatNodeId[] = [];
      for (let i: usize = 0; i < s.declarations.length; i++) {
        kids.push(flattenDeclarator(ctx, s.declarations[i]!));
      }
      setChildren(ctx, id, kids);
      const flags: u32 =
        encodeLetKeyword(s.keyword) | (s.threadLocal === true ? 16 : 0);
      const ex: u32[] = [flags, internOptString(ctx, s.doc)];
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
    case "return": {
      const id = allocNode(ctx, NK_STMT_RETURN, s.start, s.end, s.id);
      const c0 = s.value !== undefined ? flattenExpr(ctx, s.value) : FLAT_NONE;
      setChildren1(ctx, id, c0);
      ctx.flat.payloads[id as usize] = s.musttail === true ? 1 : 0;
      return id;
    }
    case "if": {
      const id = allocNode(ctx, NK_STMT_IF, s.start, s.end, s.id);
      let kids: FlatNodeId[] = [flattenExpr(ctx, s.cond)];
      const thenCount = flattenStmtList(ctx, s.then, kids);
      let elseCount: u32 = FLAT_NONE;
      if (s.else !== undefined) {
        elseCount = flattenStmtList(ctx, s.else, kids);
      }
      setChildren(ctx, id, kids);
      const ex: u32[] = [thenCount, elseCount];
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
    case "while": {
      const id = allocNode(ctx, NK_STMT_WHILE, s.start, s.end, s.id);
      let kids: FlatNodeId[] = [flattenExpr(ctx, s.cond)];
      flattenStmtList(ctx, s.body, kids);
      setChildren(ctx, id, kids);
      return id;
    }
    case "doWhile": {
      const id = allocNode(ctx, NK_STMT_DO_WHILE, s.start, s.end, s.id);
      let kids: FlatNodeId[] = [flattenExpr(ctx, s.cond)];
      flattenStmtList(ctx, s.body, kids);
      setChildren(ctx, id, kids);
      return id;
    }
    case "switch": {
      const id = allocNode(ctx, NK_STMT_SWITCH, s.start, s.end, s.id);
      let kids: FlatNodeId[] = [flattenExpr(ctx, s.discriminant)];
      for (let i: usize = 0; i < s.cases.length; i++) {
        kids.push(flattenSwitchCase(ctx, s.cases[i]!));
      }
      setChildren(ctx, id, kids);
      ctx.flat.payloads[id as usize] = s.jumpTable === true ? 1 : 0;
      return id;
    }
    case "labeled": {
      const id = allocNode(ctx, NK_STMT_LABELED, s.start, s.end, s.id);
      const c0 = flattenStmt(ctx, s.body);
      setChildren1(ctx, id, c0);
      ctx.flat.payloads[id as usize] = internString(ctx, s.label);
      return id;
    }
    case "break": {
      const id = allocNode(ctx, NK_STMT_BREAK, s.start, s.end, s.id);
      ctx.flat.payloads[id as usize] = internOptString(ctx, s.label);
      return id;
    }
    case "continue": {
      const id = allocNode(ctx, NK_STMT_CONTINUE, s.start, s.end, s.id);
      ctx.flat.payloads[id as usize] = internOptString(ctx, s.label);
      return id;
    }
    case "throw": {
      const id = allocNode(ctx, NK_STMT_THROW, s.start, s.end, s.id);
      const c0 = flattenExpr(ctx, s.value);
      setChildren1(ctx, id, c0);
      return id;
    }
    case "try": {
      const id = allocNode(ctx, NK_STMT_TRY, s.start, s.end, s.id);
      let kids: FlatNodeId[] = [
        s.param !== undefined ? flattenPattern(ctx, s.param) : FLAT_NONE,
        s.paramType !== undefined ? flattenTypeNode(ctx, s.paramType) : FLAT_NONE,
      ];
      const blockCount = flattenStmtList(ctx, s.block, kids);
      let handlerCount: u32 = FLAT_NONE;
      if (s.handler !== undefined) {
        handlerCount = flattenStmtList(ctx, s.handler, kids);
      }
      let finCount: u32 = FLAT_NONE;
      if (s.finalizer !== undefined) {
        finCount = flattenStmtList(ctx, s.finalizer, kids);
      }
      setChildren(ctx, id, kids);
      const ex: u32[] = [blockCount, handlerCount, finCount];
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
    case "for": {
      const id = allocNode(ctx, NK_STMT_FOR, s.start, s.end, s.id);
      let kids: FlatNodeId[] = [
        s.init !== undefined ? flattenStmt(ctx, s.init) : FLAT_NONE,
        s.test !== undefined ? flattenExpr(ctx, s.test) : FLAT_NONE,
        s.update !== undefined ? flattenExpr(ctx, s.update) : FLAT_NONE,
      ];
      flattenStmtList(ctx, s.body, kids);
      setChildren(ctx, id, kids);
      return id;
    }
    case "forIn":
    case "forOf": {
      const kind = s.kind === "forIn" ? NK_STMT_FOR_IN : NK_STMT_FOR_OF;
      const id = allocNode(ctx, kind, s.start, s.end, s.id);
      let leftIsStmt = false;
      let leftId: FlatNodeId = 0;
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
          leftId = flattenPattern(ctx, s.left);
          break;
        case "expr": {
          const eid = allocNode(
            ctx,
            NK_PAT_EXPR,
            s.left.start,
            s.left.end,
            s.left.id,
          );
          const innerId = flattenExpr(ctx, s.left.expr);
          setChildren1(ctx, eid, innerId);
          leftId = eid;
          break;
        }
        default:
          leftIsStmt = true;
          leftId = flattenStmt(ctx, s.left);
          break;
      }
      let kids: FlatNodeId[] = [leftId, flattenExpr(ctx, s.right)];
      flattenStmtList(ctx, s.body, kids);
      setChildren(ctx, id, kids);
      const flags: u32 =
        ((s.await ? 1 : 0) |
          (s.mutable === true ? 2 : 0) |
          (leftIsStmt ? 4 : 0)) as u32;
      ctx.flat.payloads[id as usize] = flags;
      return id;
    }
    case "block": {
      const id = allocNode(ctx, NK_STMT_BLOCK, s.start, s.end, s.id);
      let kids: FlatNodeId[] = [];
      flattenStmtList(ctx, s.body, kids);
      setChildren(ctx, id, kids);
      return id;
    }
    case "empty":
      return allocNode(ctx, NK_STMT_EMPTY, s.start, s.end, s.id);
    case "debugger":
      return allocNode(ctx, NK_STMT_DEBUGGER, s.start, s.end, s.id);
    case "enum": {
      const id = allocNode(ctx, NK_STMT_ENUM, s.start, s.end, s.id);
      let kids: FlatNodeId[] = [];
      const tpCount = flattenTypeParamList(ctx, s.typeParams, kids);
      for (let i: usize = 0; i < s.members.length; i++) {
        kids.push(flattenEnumMember(ctx, s.members[i]!));
      }
      const memCount = s.members.length as u32;
      let decCount: u32 = FLAT_NONE;
      if (s.decorators !== undefined) {
        decCount = flattenExprList(ctx, s.decorators, kids);
      }
      setChildren(ctx, id, kids);
      let ex: u32[] = [
        internString(ctx, s.name),
        s.const ? 1 : 0,
        internOptString(ctx, s.doc),
        tpCount,
        memCount,
        decCount,
      ];
      pushOptStringList(ctx, ex, s.derives);
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
    case "namespace": {
      const id = allocNode(ctx, NK_STMT_NAMESPACE, s.start, s.end, s.id);
      let kids: FlatNodeId[] = [];
      let hasBody = false;
      if (s.body !== undefined) {
        hasBody = true;
        flattenStmtList(ctx, s.body, kids);
      }
      setChildren(ctx, id, kids);
      const flags: u32 =
        ((s.quoted ? 1 : 0) | (s.global ? 2 : 0) | (hasBody ? 4 : 0)) as u32;
      const ex: u32[] = [internString(ctx, s.name), flags];
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
    case "declare": {
      const id = allocNode(ctx, NK_STMT_DECLARE, s.start, s.end, s.id);
      const c0 = flattenStmt(ctx, s.body);
      setChildren1(ctx, id, c0);
      return id;
    }
    case "comptime": {
      const id = allocNode(ctx, NK_STMT_COMPTIME, s.start, s.end, s.id);
      let kids: FlatNodeId[] = [];
      flattenStmtList(ctx, s.body, kids);
      setChildren(ctx, id, kids);
      return id;
    }
    case "unsafe": {
      const id = allocNode(ctx, NK_STMT_UNSAFE, s.start, s.end, s.id);
      let kids: FlatNodeId[] = [];
      flattenStmtList(ctx, s.body, kids);
      setChildren(ctx, id, kids);
      return id;
    }
    case "import": {
      const id = allocNode(ctx, NK_STMT_IMPORT, s.start, s.end, s.id);
      let kids: FlatNodeId[] = [
        s.attributes !== undefined ? flattenExpr(ctx, s.attributes) : FLAT_NONE,
      ];
      let hasNamed = false;
      if (s.named !== undefined) {
        hasNamed = true;
        for (let i: usize = 0; i < s.named.length; i++) {
          kids.push(flattenSpecifier(ctx, s.named[i]!));
        }
      }
      setChildren(ctx, id, kids);
      const flags: u32 =
        ((s.typeOnly ? 1 : 0) | (s.defer ? 2 : 0) | (hasNamed ? 4 : 0)) as u32;
      const ex: u32[] = [
        flags,
        internOptString(ctx, s.default),
        internOptString(ctx, s.namespace),
        internString(ctx, s.module),
      ];
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
    case "importEquals": {
      const id = allocNode(ctx, NK_STMT_IMPORT_EQUALS, s.start, s.end, s.id);
      const ex: u32[] = [
        s.typeOnly ? 1 : 0,
        internString(ctx, s.name),
        internOptString(ctx, s.require),
        internOptString(ctx, s.entity),
      ];
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
    case "export": {
      const id = allocNode(ctx, NK_STMT_EXPORT, s.start, s.end, s.id);
      const c0 = flattenStmt(ctx, s.body);
      setChildren1(ctx, id, c0);
      return id;
    }
    case "exportDefault": {
      const id = allocNode(ctx, NK_STMT_EXPORT_DEFAULT, s.start, s.end, s.id);
      const c0 = s.declaration !== undefined ? flattenStmt(ctx, s.declaration) : FLAT_NONE;
      const c1 = s.value !== undefined ? flattenExpr(ctx, s.value) : FLAT_NONE;
      setChildren2(ctx, id, c0, c1);
      return id;
    }
    case "exportNamed": {
      const id = allocNode(ctx, NK_STMT_EXPORT_NAMED, s.start, s.end, s.id);
      let kids: FlatNodeId[] = [];
      for (let i: usize = 0; i < s.specifiers.length; i++) {
        kids.push(flattenSpecifier(ctx, s.specifiers[i]!));
      }
      setChildren(ctx, id, kids);
      const ex: u32[] = [s.typeOnly ? 1 : 0, internOptString(ctx, s.module)];
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
    case "exportAll": {
      const id = allocNode(ctx, NK_STMT_EXPORT_ALL, s.start, s.end, s.id);
      const ex: u32[] = [
        s.typeOnly ? 1 : 0,
        internOptString(ctx, s.alias),
        internString(ctx, s.module),
      ];
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
    case "exportAssign": {
      const id = allocNode(ctx, NK_STMT_EXPORT_ASSIGN, s.start, s.end, s.id);
      const c0 = flattenExpr(ctx, s.value);
      setChildren1(ctx, id, c0);
      return id;
    }
    case "exportAsNamespace": {
      const id = allocNode(
        ctx,
        NK_STMT_EXPORT_AS_NAMESPACE,
        s.start,
        s.end,
        s.id,
      );
      ctx.flat.payloads[id as usize] = internString(ctx, s.name);
      return id;
    }
    case "typeAlias": {
      const id = allocNode(ctx, NK_STMT_TYPE_ALIAS, s.start, s.end, s.id);
      let kids: FlatNodeId[] = [flattenTypeNode(ctx, s.type)];
      const tpCount = flattenTypeParamList(ctx, s.typeParams, kids);
      let decCount: u32 = FLAT_NONE;
      if (s.decorators !== undefined) {
        decCount = flattenExprList(ctx, s.decorators, kids);
      }
      kids.push(s.js !== undefined ? flattenJsName(ctx, s.js) : FLAT_NONE);
      setChildren(ctx, id, kids);
      const ex: u32[] = [
        internString(ctx, s.name),
        tpCount,
        decCount,
        internOptString(ctx, s.shown),
        internOptString(ctx, s.doc),
      ];
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
    case "interface": {
      const id = allocNode(ctx, NK_STMT_INTERFACE, s.start, s.end, s.id);
      let kids: FlatNodeId[] = [];
      const tpCount = flattenTypeParamList(ctx, s.typeParams, kids);
      const extCount = flattenTypeList(ctx, s.extends, kids);
      for (let i: usize = 0; i < s.members.length; i++) {
        kids.push(flattenTypeMember(ctx, s.members[i]!));
      }
      const memCount = s.members.length as u32;
      let decCount: u32 = FLAT_NONE;
      if (s.decorators !== undefined) {
        decCount = flattenExprList(ctx, s.decorators, kids);
      }
      kids.push(s.js !== undefined ? flattenJsName(ctx, s.js) : FLAT_NONE);
      kids.push(
        s.jsSource !== undefined ? flattenStmt(ctx, s.jsSource) : FLAT_NONE,
      );
      let ctorCounts: u32[] = [];
      let staticsCount: u32 = FLAT_NONE;
      let hasJsClass = false;
      if (s.jsClass !== undefined) {
        hasJsClass = true;
        for (let i: usize = 0; i < s.jsClass.constructors.length; i++) {
          ctorCounts.push(
            flattenParamList(ctx, s.jsClass.constructors[i]!, kids),
          );
        }
        for (let i: usize = 0; i < s.jsClass.statics.length; i++) {
          kids.push(flattenTypeMember(ctx, s.jsClass.statics[i]!));
        }
        staticsCount = s.jsClass.statics.length as u32;
      }
      setChildren(ctx, id, kids);
      let ex: u32[] = [
        internString(ctx, s.name),
        internOptString(ctx, s.doc),
        tpCount,
        extCount,
        memCount,
        decCount,
        hasJsClass ? (ctorCounts.length as u32) : FLAT_NONE,
        staticsCount,
      ];
      for (let i: usize = 0; i < ctorCounts.length; i++) {
        ex.push(ctorCounts[i]!);
      }
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
    case "function":
      return flattenFunc(ctx, s);
    case "class":
      return flattenClassCommon(ctx, NK_STMT_CLASS, s);
  }
}

function flattenPattern(ctx: Mut<FlattenCtx>, p: Ref<Pattern>): FlatNodeId {
  switch (p.kind) {
    case "ident": {
      const id = allocNode(ctx, NK_PAT_IDENT, p.start, p.end, p.id);
      ctx.flat.payloads[id as usize] = internString(ctx, p.name);
      return id;
    }
    case "object": {
      const id = allocNode(ctx, NK_PAT_OBJECT, p.start, p.end, p.id);
      let kids: FlatNodeId[] = [
        p.rest !== undefined ? flattenPattern(ctx, p.rest) : FLAT_NONE,
      ];
      for (let i: usize = 0; i < p.props.length; i++) {
        kids.push(flattenPatternProp(ctx, p.props[i]!));
      }
      setChildren(ctx, id, kids);
      return id;
    }
    case "array": {
      const id = allocNode(ctx, NK_PAT_ARRAY, p.start, p.end, p.id);
      let kids: FlatNodeId[] = [
        p.rest !== undefined ? flattenPattern(ctx, p.rest) : FLAT_NONE,
      ];
      for (let i: usize = 0; i < p.elements.length; i++) {
        const el: Ref<Pattern | undefined> = p.elements[i];
        kids.push(el !== undefined ? flattenPattern(ctx, el) : FLAT_NONE);
      }
      setChildren(ctx, id, kids);
      return id;
    }
    case "default": {
      const id = allocNode(ctx, NK_PAT_DEFAULT, p.start, p.end, p.id);
      const tId = flattenPattern(ctx, p.target);
      const vId = flattenExpr(ctx, p.value);
      setChildren2(ctx, id, tId, vId);
      return id;
    }
    case "expr": {
      const id = allocNode(ctx, NK_PAT_EXPR, p.start, p.end, p.id);
      const c0 = flattenExpr(ctx, p.expr);
      setChildren1(ctx, id, c0);
      return id;
    }
    case "wildcard":
      return allocNode(ctx, NK_PAT_WILDCARD, p.start, p.end, p.id);
    case "literal": {
      const id = allocNode(ctx, NK_PAT_LITERAL, p.start, p.end, p.id);
      const c0 = flattenExpr(ctx, p.value);
      setChildren1(ctx, id, c0);
      return id;
    }
    case "range": {
      const id = allocNode(ctx, NK_PAT_RANGE, p.start, p.end, p.id);
      const c0 = flattenExpr(ctx, p.low);
      const c1 = flattenExpr(ctx, p.high);
      setChildren2(ctx, id, c0, c1);
      return id;
    }
    case "template": {
      const id = allocNode(ctx, NK_PAT_TEMPLATE, p.start, p.end, p.id);
      let kids: FlatNodeId[] = [];
      flattenPatternList(ctx, p.holes, kids);
      setChildren(ctx, id, kids);
      let ex: u32[] = [];
      pushStringList(ctx, ex, p.quasis);
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
    case "regex": {
      const id = allocNode(ctx, NK_PAT_REGEX, p.start, p.end, p.id);
      let kids: FlatNodeId[] = [flattenExpr(ctx, p.value)];
      flattenPatternList(ctx, p.holes, kids);
      setChildren(ctx, id, kids);
      return id;
    }
    case "typed": {
      const id = allocNode(ctx, NK_PAT_TYPED, p.start, p.end, p.id);
      const c0 = flattenPattern(ctx, p.target);
      const c1 = flattenTypeNode(ctx, p.type);
      setChildren2(ctx, id, c0, c1);
      return id;
    }
    case "at": {
      const id = allocNode(ctx, NK_PAT_AT, p.start, p.end, p.id);
      const c0 = flattenPattern(ctx, p.target);
      const c1 = flattenPattern(ctx, p.pattern);
      setChildren2(ctx, id, c0, c1);
      return id;
    }
    case "variant": {
      const id = allocNode(ctx, NK_PAT_VARIANT, p.start, p.end, p.id);
      let kids: FlatNodeId[] = [];
      let hasArgs = false;
      if (p.args !== undefined) {
        hasArgs = true;
        flattenPatternList(ctx, p.args, kids);
      }
      setChildren(ctx, id, kids);
      const sIdx = internString(ctx, p.name);
      ctx.flat.payloads[id as usize] = (sIdx << 1) | (hasArgs ? 1 : 0);
      return id;
    }
    case "or": {
      const id = allocNode(ctx, NK_PAT_OR, p.start, p.end, p.id);
      let kids: FlatNodeId[] = [];
      flattenPatternList(ctx, p.patterns, kids);
      setChildren(ctx, id, kids);
      return id;
    }
  }
}

function flattenTupleElement(
  ctx: Mut<FlattenCtx>,
  te: Ref<TupleElement>,
): FlatNodeId {
  const id = allocNode(ctx, NK_TUPLE_ELEMENT, te.start, te.end, te.id);
  const c0 = flattenTypeNode(ctx, te.type);
  setChildren1(ctx, id, c0);
  const flags: u32 = ((te.optional ? 1 : 0) | (te.rest ? 2 : 0)) as u32;
  const ex: u32[] = [internOptString(ctx, te.name), flags];
  ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
  return id;
}

function flattenTypeMember(
  ctx: Mut<FlattenCtx>,
  m: Ref<TypeMember>,
): FlatNodeId {
  switch (m.kind) {
    case "property": {
      const id = allocNode(ctx, NK_TM_PROPERTY, m.start, m.end, m.id);
      let kids: FlatNodeId[] = [];
      const nameStr = pushPropertyName(ctx, m.name, kids);
      kids.push(
        m.type !== undefined ? flattenTypeNode(ctx, m.type) : FLAT_NONE,
      );
      setChildren(ctx, id, kids);
      const flags: u32 =
        ((m.optional ? 1 : 0) |
          (m.readonly ? 2 : 0) |
          (nameStr === FLAT_NONE ? 4 : 0)) as u32;
      const ex: u32[] = [flags, nameStr, internOptString(ctx, m.doc)];
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
    case "method": {
      const id = allocNode(ctx, NK_TM_METHOD, m.start, m.end, m.id);
      let kids: FlatNodeId[] = [];
      const nameStr = pushPropertyName(ctx, m.name, kids);
      const tpCount = flattenTypeParamList(ctx, m.typeParams, kids);
      const pCount = flattenParamList(ctx, m.params, kids);
      kids.push(
        m.returns !== undefined ? flattenTypeNode(ctx, m.returns) : FLAT_NONE,
      );
      kids.push(
        m.throws !== undefined ? flattenTypeNode(ctx, m.throws) : FLAT_NONE,
      );
      setChildren(ctx, id, kids);
      const flags: u32 =
        ((m.optional ? 1 : 0) |
          (m.static === true ? 2 : 0) |
          (nameStr === FLAT_NONE ? 4 : 0)) as u32;
      const ex: u32[] = [
        flags,
        nameStr,
        internOptString(ctx, m.doc),
        tpCount,
        pCount,
      ];
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
    case "call":
    case "construct": {
      const kind = m.kind === "call" ? NK_TM_CALL : NK_TM_CONSTRUCT;
      const id = allocNode(ctx, kind, m.start, m.end, m.id);
      let kids: FlatNodeId[] = [];
      const tpCount = flattenTypeParamList(ctx, m.typeParams, kids);
      const pCount = flattenParamList(ctx, m.params, kids);
      kids.push(
        m.returns !== undefined ? flattenTypeNode(ctx, m.returns) : FLAT_NONE,
      );
      setChildren(ctx, id, kids);
      const ex: u32[] = [tpCount, pCount];
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
    case "index": {
      const id = allocNode(ctx, NK_TM_INDEX, m.start, m.end, m.id);
      let kids: FlatNodeId[] = [flattenTypeNode(ctx, m.type)];
      flattenParamList(ctx, m.params, kids);
      setChildren(ctx, id, kids);
      ctx.flat.payloads[id as usize] = m.readonly ? 1 : 0;
      return id;
    }
    case "get":
    case "set": {
      const kind = m.kind === "get" ? NK_TM_GET : NK_TM_SET;
      const id = allocNode(ctx, kind, m.start, m.end, m.id);
      let kids: FlatNodeId[] = [];
      const nameStr = pushPropertyName(ctx, m.name, kids);
      const pCount = flattenParamList(ctx, m.params, kids);
      kids.push(
        m.returns !== undefined ? flattenTypeNode(ctx, m.returns) : FLAT_NONE,
      );
      setChildren(ctx, id, kids);
      const ex: u32[] = [nameStr === FLAT_NONE ? 1 : 0, nameStr, pCount];
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
  }
}

function flattenObjectProp(
  ctx: Mut<FlattenCtx>,
  p: Ref<ObjectProp>,
): FlatNodeId {
  switch (p.kind) {
    case "property": {
      const id = allocNode(ctx, NK_OP_PROPERTY, p.start, p.end, p.id);
      let kids: FlatNodeId[] = [];
      const keyStr = pushPropertyName(ctx, p.key, kids);
      kids.push(flattenExpr(ctx, p.value));
      setChildren(ctx, id, kids);
      ctx.flat.payloads[id as usize] = keyStr;
      return id;
    }
    case "shorthand": {
      const id = allocNode(ctx, NK_OP_SHORTHAND, p.start, p.end, p.id);
      const c0 = p.default !== undefined ? flattenExpr(ctx, p.default) : FLAT_NONE;
      setChildren1(ctx, id, c0);
      ctx.flat.payloads[id as usize] = internString(ctx, p.name);
      return id;
    }
    case "spread": {
      const id = allocNode(ctx, NK_OP_SPREAD, p.start, p.end, p.id);
      const c0 = flattenExpr(ctx, p.value);
      setChildren1(ctx, id, c0);
      return id;
    }
    case "method": {
      const id = allocNode(ctx, NK_OP_METHOD, p.start, p.end, p.id);
      let kids: FlatNodeId[] = [];
      const keyStr = pushPropertyName(ctx, p.key, kids);
      const tpCount = flattenTypeParamList(ctx, p.typeParams, kids);
      const pCount = flattenParamList(ctx, p.params, kids);
      kids.push(
        p.returnType !== undefined
          ? flattenTypeNode(ctx, p.returnType)
          : FLAT_NONE,
      );
      const bCount = flattenStmtList(ctx, p.body, kids);
      setChildren(ctx, id, kids);
      const flags: u32 =
        ((p.async ? 1 : 0) |
          (p.generator ? 2 : 0) |
          (keyStr === FLAT_NONE ? 4 : 0)) as u32;
      const ex: u32[] = [flags, keyStr, tpCount, pCount, bCount];
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
    case "get":
    case "set": {
      const kind = p.kind === "get" ? NK_OP_GET : NK_OP_SET;
      const id = allocNode(ctx, kind, p.start, p.end, p.id);
      let kids: FlatNodeId[] = [];
      const keyStr = pushPropertyName(ctx, p.key, kids);
      const pCount = flattenParamList(ctx, p.params, kids);
      kids.push(
        p.returnType !== undefined
          ? flattenTypeNode(ctx, p.returnType)
          : FLAT_NONE,
      );
      const bCount = flattenStmtList(ctx, p.body, kids);
      setChildren(ctx, id, kids);
      const ex: u32[] = [keyStr === FLAT_NONE ? 1 : 0, keyStr, pCount, bCount];
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
  }
}

function flattenClassMember(
  ctx: Mut<FlattenCtx>,
  m: Ref<ClassMember>,
): FlatNodeId {
  let kids: FlatNodeId[] = [];
  const decCount = flattenExprList(ctx, m.decorators, kids);
  let marksCount: u32 = FLAT_NONE;
  const mMarks: Ref<Expr[] | undefined> = m.marks;
  if (mMarks !== undefined) {
    marksCount = flattenExprList(ctx, mMarks, kids);
  }
  const docIdx = internOptString(ctx, m.doc);

  switch (m.kind) {
    case "field": {
      const id = allocNode(ctx, NK_CM_FIELD, m.start, m.end, m.id);
      const nameStr = pushPropertyName(ctx, m.name, kids);
      kids.push(
        m.type !== undefined ? flattenTypeNode(ctx, m.type) : FLAT_NONE,
      );
      kids.push(m.init !== undefined ? flattenExpr(ctx, m.init) : FLAT_NONE);
      setChildren(ctx, id, kids);
      const flags: u32 =
        ((m.optional ? 1 : 0) |
          (m.definite ? 2 : 0) |
          (nameStr === FLAT_NONE ? 4 : 0)) as u32;
      let ex: u32[] = [docIdx, decCount, marksCount, flags, nameStr];
      pushModifierList(ex, m.modifiers);
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
    case "method": {
      const id = allocNode(ctx, NK_CM_METHOD, m.start, m.end, m.id);
      const nameStr = pushPropertyName(ctx, m.name, kids);
      const tpCount = flattenTypeParamList(ctx, m.typeParams, kids);
      const pCount = flattenParamList(ctx, m.params, kids);
      kids.push(
        m.returnType !== undefined
          ? flattenTypeNode(ctx, m.returnType)
          : FLAT_NONE,
      );
      kids.push(
        m.throws !== undefined ? flattenTypeNode(ctx, m.throws) : FLAT_NONE,
      );
      let bCount: u32 = FLAT_NONE;
      if (m.body !== undefined) {
        bCount = flattenStmtList(ctx, m.body, kids);
      }
      setChildren(ctx, id, kids);
      const flags: u32 =
        ((m.optional ? 1 : 0) |
          (m.generator ? 2 : 0) |
          (m.signature === true ? 4 : 0) |
          (nameStr === FLAT_NONE ? 8 : 0)) as u32;
      let ex: u32[] = [
        docIdx,
        decCount,
        marksCount,
        flags,
        nameStr,
        tpCount,
        pCount,
        bCount,
      ];
      pushModifierList(ex, m.modifiers);
      pushOptStringList(ctx, ex, m.overloadNames);
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
    case "constructor": {
      const id = allocNode(ctx, NK_CM_CONSTRUCTOR, m.start, m.end, m.id);
      const pCount = flattenParamList(ctx, m.params, kids);
      kids.push(
        m.throws !== undefined ? flattenTypeNode(ctx, m.throws) : FLAT_NONE,
      );
      let bCount: u32 = FLAT_NONE;
      if (m.body !== undefined) {
        bCount = flattenStmtList(ctx, m.body, kids);
      }
      setChildren(ctx, id, kids);
      let ex: u32[] = [docIdx, decCount, marksCount, pCount, bCount];
      pushModifierList(ex, m.modifiers);
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
    case "get":
    case "set": {
      const kind = m.kind === "get" ? NK_CM_GET : NK_CM_SET;
      const id = allocNode(ctx, kind, m.start, m.end, m.id);
      const nameStr = pushPropertyName(ctx, m.name, kids);
      const pCount = flattenParamList(ctx, m.params, kids);
      kids.push(
        m.returnType !== undefined
          ? flattenTypeNode(ctx, m.returnType)
          : FLAT_NONE,
      );
      kids.push(
        m.throws !== undefined ? flattenTypeNode(ctx, m.throws) : FLAT_NONE,
      );
      let bCount: u32 = FLAT_NONE;
      if (m.body !== undefined) {
        bCount = flattenStmtList(ctx, m.body, kids);
      }
      setChildren(ctx, id, kids);
      let ex: u32[] = [
        docIdx,
        decCount,
        marksCount,
        nameStr === FLAT_NONE ? 1 : 0,
        nameStr,
        pCount,
        bCount,
      ];
      pushModifierList(ex, m.modifiers);
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
    case "index": {
      const id = allocNode(ctx, NK_CM_INDEX, m.start, m.end, m.id);
      const pCount = flattenParamList(ctx, m.params, kids);
      kids.push(flattenTypeNode(ctx, m.type));
      setChildren(ctx, id, kids);
      let ex: u32[] = [docIdx, decCount, marksCount, pCount];
      pushModifierList(ex, m.modifiers);
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
    case "staticBlock": {
      const id = allocNode(ctx, NK_CM_STATIC_BLOCK, m.start, m.end, m.id);
      const bCount = flattenStmtList(ctx, m.body, kids);
      setChildren(ctx, id, kids);
      let ex: u32[] = [docIdx, decCount, marksCount, bCount];
      pushModifierList(ex, m.modifiers);
      ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
      return id;
    }
  }
}

function flattenParam(ctx: Mut<FlattenCtx>, p: Ref<Param>): FlatNodeId {
  const id = allocNode(ctx, NK_PARAM, p.start, p.end, p.id);
  let kids: FlatNodeId[] = [
    flattenPattern(ctx, p.pattern),
    p.type !== undefined ? flattenTypeNode(ctx, p.type) : FLAT_NONE,
    p.default !== undefined ? flattenExpr(ctx, p.default) : FLAT_NONE,
  ];
  const decCount = flattenExprList(ctx, p.decorators, kids);
  setChildren(ctx, id, kids);
  const flags: u32 =
    ((p.optional ? 1 : 0) | (p.rest ? 2 : 0) | (p.comptime ? 4 : 0)) as u32;
  let ex: u32[] = [flags, decCount];
  pushModifierList(ex, p.modifiers);
  ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
  return id;
}

function flattenMatchArm(ctx: Mut<FlattenCtx>, arm: Ref<MatchArm>): FlatNodeId {
  const id = allocNode(ctx, NK_MATCH_ARM, arm.start, arm.end, arm.id);
  const patId = flattenPattern(ctx, arm.pattern);
  const guardId =
    arm.guard !== undefined ? flattenExpr(ctx, arm.guard) : FLAT_NONE;
  const isBlock = arm.body.kind === "block";
  let bodyId: FlatNodeId = 0;
  if (arm.body.kind === "block") {
    bodyId = flattenStmt(ctx, arm.body);
  } else {
    bodyId = flattenExpr(ctx, arm.body);
  }
  setChildren3(ctx, id, patId, guardId, bodyId);
  ctx.flat.payloads[id as usize] = isBlock ? 1 : 0;
  return id;
}

function flattenPatternProp(
  ctx: Mut<FlattenCtx>,
  pp: Ref<PatternProp>,
): FlatNodeId {
  const id = allocNode(ctx, NK_PATTERN_PROP, pp.start, pp.end, pp.id);
  let kids: FlatNodeId[] = [];
  const keyStr = pushPropertyName(ctx, pp.key, kids);
  kids.push(flattenPattern(ctx, pp.value));
  setChildren(ctx, id, kids);
  ctx.flat.payloads[id as usize] = keyStr;
  return id;
}

function flattenSpecifier(
  ctx: Mut<FlattenCtx>,
  sp: Ref<Specifier>,
): FlatNodeId {
  const id = allocNode(ctx, NK_SPECIFIER, sp.start, sp.end, sp.id);
  const ex: u32[] = [
    internString(ctx, sp.name),
    internOptString(ctx, sp.alias),
    sp.typeOnly ? 1 : 0,
  ];
  ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
  return id;
}

function flattenEnumMember(
  ctx: Mut<FlattenCtx>,
  em: Ref<EnumMember>,
): FlatNodeId {
  const id = allocNode(ctx, NK_ENUM_MEMBER, em.start, em.end, em.id);
  let kids: FlatNodeId[] = [
    em.init !== undefined ? flattenExpr(ctx, em.init) : FLAT_NONE,
  ];
  let hasPayload = false;
  if (em.payload !== undefined) {
    hasPayload = true;
    flattenTypeList(ctx, em.payload, kids);
  }
  setChildren(ctx, id, kids);
  const ex: u32[] = [
    internString(ctx, em.name),
    hasPayload ? 1 : 0,
    internOptString(ctx, em.doc),
  ];
  ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
  return id;
}

function flattenSwitchCase(
  ctx: Mut<FlattenCtx>,
  sc: Ref<SwitchCase>,
): FlatNodeId {
  const id = allocNode(ctx, NK_SWITCH_CASE, sc.start, sc.end, sc.id);
  let kids: FlatNodeId[] = [
    sc.test !== undefined ? flattenExpr(ctx, sc.test) : FLAT_NONE,
  ];
  flattenStmtList(ctx, sc.body, kids);
  setChildren(ctx, id, kids);
  return id;
}

function flattenDeclarator(
  ctx: Mut<FlattenCtx>,
  d: Ref<Declarator>,
): FlatNodeId {
  const id = allocNode(ctx, NK_DECLARATOR, d.start, d.end, d.id);
  const tId = flattenPattern(ctx, d.target);
  const tyId = d.type !== undefined ? flattenTypeNode(ctx, d.type) : FLAT_NONE;
  const iId = d.init !== undefined ? flattenExpr(ctx, d.init) : FLAT_NONE;
  setChildren3(ctx, id, tId, tyId, iId);
  return id;
}

function flattenTypeParam(
  ctx: Mut<FlattenCtx>,
  tp: Ref<TypeParam>,
): FlatNodeId {
  const id = allocNode(ctx, NK_TYPE_PARAM, tp.start, tp.end, tp.id);
  const cId =
    tp.constraint !== undefined ? flattenTypeNode(ctx, tp.constraint) : FLAT_NONE;
  const dId =
    tp.default !== undefined ? flattenTypeNode(ctx, tp.default) : FLAT_NONE;
  setChildren2(ctx, id, cId, dId);
  let ex: u32[] = [internString(ctx, tp.name), tp.modifiers.length as u32];
  for (let i: usize = 0; i < tp.modifiers.length; i++) {
    ex.push(encodeTypeParamMod(tp.modifiers[i]!));
  }
  ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
  return id;
}

function flattenJsName(ctx: Mut<FlattenCtx>, js: Ref<JsName>): FlatNodeId {
  const id = allocNode(ctx, NK_JS_NAME, 0, 0, 0);
  let kids: FlatNodeId[] = [];
  let hasOverloads = false;
  if (js.overloads !== undefined) {
    hasOverloads = true;
    for (let i: usize = 0; i < js.overloads.length; i++) {
      kids.push(flattenFunc(ctx, js.overloads[i]!));
    }
  }
  setChildren(ctx, id, kids);
  const flags: u32 = ((js.const === true ? 1 : 0) | (hasOverloads ? 2 : 0)) as u32;
  const ex: u32[] = [
    internString(ctx, js.module),
    js.package as u32,
    internString(ctx, js.name),
    flags,
    internOptString(ctx, js.declared),
  ];
  ctx.flat.payloads[id as usize] = pushExtra(ctx, ex);
  return id;
}

// ============================================================================
// Inflation: FlatAst -> AST
// ============================================================================

const MAX_FLAT_DEPTH: usize = 4096;

class InflateCtx {
  visited: boolean[] = [];
}

/** @throws {Error} */
function checkParallelArrays(flat: Ref<FlatAst>): void {
  const n = flat.kinds.length;
  if (
    flat.starts.length !== n ||
    flat.ends.length !== n ||
    flat.astIds.length !== n ||
    flat.childOffsets.length !== n ||
    flat.childLens.length !== n ||
    flat.payloads.length !== n
  ) {
    throw new Error("FlatAst per-node parallel arrays have mismatched lengths");
  }
}

/** @throws {Error} */
function enterNode(
  flat: Ref<FlatAst>,
  ic: Mut<InflateCtx>,
  id: FlatNodeId,
  depth: usize,
): usize {
  if (id === FLAT_NONE || (id as usize) >= flat.kinds.length) {
    throw new Error(`FlatAst node id ${id} is out of bounds`);
  }
  if (depth > MAX_FLAT_DEPTH) {
    throw new Error(`FlatAst nesting exceeds maximum depth ${MAX_FLAT_DEPTH}`);
  }
  const idx = id as usize;
  if (ic.visited[idx]!) {
    throw new Error(`FlatAst contains cycle or shared DAG node ${id}`);
  }
  ic.visited[idx] = true;
  const cOff = flat.childOffsets[idx]! as usize;
  const cLen = flat.childLens[idx]! as usize;
  if (cOff > flat.children.length || cLen > flat.children.length - cOff) {
    throw new Error(`FlatAst node ${id} has out-of-bounds child range`);
  }
  return idx;
}

/** @throws {Error} */
function checkedKind(flat: Ref<FlatAst>, idx: usize, expected: u8, what: string): void {
  const got = flat.kinds[idx]!;
  if (got !== expected) {
    throw new Error(`FlatAst expected ${what} (kind ${expected}), got kind ${got}`);
  }
}

/** @throws {Error} */
function checkedChild(
  flat: Ref<FlatAst>,
  off: usize,
  len: usize,
  rel: usize,
): FlatNodeId {
  if (rel >= len || off > flat.children.length || rel >= flat.children.length - off) {
    throw new Error("FlatAst child index is out of bounds");
  }
  return flat.children[off + rel]!;
}

/** @throws {Error} */
function checkedExtra(flat: Ref<FlatAst>, at: usize): u32 {
  if (at >= flat.extra.length) {
    throw new Error(`FlatAst extra index ${at} is out of bounds`);
  }
  return flat.extra[at]!;
}

/** @throws {Error} */
function checkedStr(flat: Ref<FlatAst>, idx: u32): string {
  if (idx === FLAT_NONE || (idx as usize) >= flat.strings.length) {
    throw new Error(`FlatAst string index ${idx} is out of bounds`);
  }
  return flat.strings[idx as usize]!;
}

/** @throws {Error} */
function checkedOptStr(flat: Ref<FlatAst>, idx: u32): string | undefined {
  if (idx === FLAT_NONE) return undefined;
  if ((idx as usize) >= flat.strings.length) {
    throw new Error(`FlatAst optional string index ${idx} is out of bounds`);
  }
  return flat.strings[idx as usize]!;
}

/** @throws {Error} */
function checkedFloat(flat: Ref<FlatAst>, idx: u32): f64 {
  if ((idx as usize) >= flat.floats.length) {
    throw new Error(`FlatAst float index ${idx} is out of bounds`);
  }
  return flat.floats[idx as usize]!;
}

/** @throws {Error} */
function checkedBigInt(flat: Ref<FlatAst>, payload: u32): bigint {
  const isBig = (payload & 1) !== 0;
  const idx = (payload >> 1) as usize;
  if (!isBig) {
    if (idx >= flat.ints.length) {
      throw new Error(`FlatAst int index ${idx} is out of bounds`);
    }
    return BigInt(flat.ints[idx]!);
  }
  if (idx >= flat.bigints.length) {
    throw new Error(`FlatAst bigint index ${idx} is out of bounds`);
  }
  return parseDecimalBigInt(flat.bigints[idx]!);
}

/** @throws {Error} */
function readExtraStringList(
  flat: Ref<FlatAst>,
  at: usize,
): { list: string[]; next: usize } {
  const len = checkedExtra(flat, at) as usize;
  if (len > flat.extra.length - (at + 1)) {
    throw new Error("FlatAst extra string list is out of bounds");
  }
  let list: string[] = [];
  for (let i: usize = 0; i < len; i++) {
    list.push(checkedStr(flat, checkedExtra(flat, at + 1 + i)));
  }
  return { list, next: at + 1 + len };
}

/** @throws {Error} */
function readExtraOptStringList(
  flat: Ref<FlatAst>,
  at: usize,
): { list: string[] | undefined; next: usize } {
  const raw = checkedExtra(flat, at);
  if (raw === FLAT_NONE) return { list: undefined, next: at + 1 };
  const len = raw as usize;
  if (len > flat.extra.length - (at + 1)) {
    throw new Error("FlatAst extra optional string list is out of bounds");
  }
  let list: string[] = [];
  for (let i: usize = 0; i < len; i++) {
    list.push(checkedStr(flat, checkedExtra(flat, at + 1 + i)));
  }
  return { list, next: at + 1 + len };
}

/** @throws {Error} */
function readExtraModifiers(
  flat: Ref<FlatAst>,
  at: usize,
): { mods: Modifier[]; next: usize } {
  const len = checkedExtra(flat, at) as usize;
  if (len > flat.extra.length - (at + 1)) {
    throw new Error("FlatAst extra modifier list is out of bounds");
  }
  let mods: Modifier[] = [];
  for (let i: usize = 0; i < len; i++) {
    mods.push(decodeModifier(checkedExtra(flat, at + 1 + i)));
  }
  return { mods, next: at + 1 + len };
}

/** @throws {Error} */
function checkedSliceCount(nodeLen: usize, startRel: usize, count: usize): void {
  if (startRel > nodeLen || count > nodeLen - startRel) {
    throw new Error("FlatAst child slice is out of bounds");
  }
}

/** @throws {Error} */
function inflateExprSlice(
  flat: Ref<FlatAst>,
  ic: Mut<InflateCtx>,
  off: usize,
  nodeLen: usize,
  startRel: usize,
  count: usize,
  depth: usize,
): Expr[] {
  checkedSliceCount(nodeLen, startRel, count);
  let out: Expr[] = [];
  for (let i: usize = 0; i < count; i++) {
    out.push(inflateExpr(flat, ic, checkedChild(flat, off, nodeLen, startRel + i), depth));
  }
  return out;
}

/** @throws {Error} */
function inflateStmtSlice(
  flat: Ref<FlatAst>,
  ic: Mut<InflateCtx>,
  off: usize,
  nodeLen: usize,
  startRel: usize,
  count: usize,
  depth: usize,
): Stmt[] {
  checkedSliceCount(nodeLen, startRel, count);
  let out: Stmt[] = [];
  for (let i: usize = 0; i < count; i++) {
    out.push(inflateStmt(flat, ic, checkedChild(flat, off, nodeLen, startRel + i), depth));
  }
  return out;
}

/** @throws {Error} */
function inflateStmtTail(
  flat: Ref<FlatAst>,
  ic: Mut<InflateCtx>,
  off: usize,
  nodeLen: usize,
  startRel: usize,
  depth: usize,
): Stmt[] {
  if (nodeLen < startRel) {
    throw new Error("FlatAst statement list has fewer children than required");
  }
  return inflateStmtSlice(flat, ic, off, nodeLen, startRel, nodeLen - startRel, depth);
}

/** @throws {Error} */
function inflateTypeSlice(
  flat: Ref<FlatAst>,
  ic: Mut<InflateCtx>,
  off: usize,
  nodeLen: usize,
  startRel: usize,
  count: usize,
  depth: usize,
): TypeNode[] {
  checkedSliceCount(nodeLen, startRel, count);
  let out: TypeNode[] = [];
  for (let i: usize = 0; i < count; i++) {
    out.push(inflateTypeNode(flat, ic, checkedChild(flat, off, nodeLen, startRel + i), depth));
  }
  return out;
}

/** @throws {Error} */
function inflateTypeTail(
  flat: Ref<FlatAst>,
  ic: Mut<InflateCtx>,
  off: usize,
  nodeLen: usize,
  startRel: usize,
  depth: usize,
): TypeNode[] {
  if (nodeLen < startRel) {
    throw new Error("FlatAst type list has fewer children than required");
  }
  return inflateTypeSlice(flat, ic, off, nodeLen, startRel, nodeLen - startRel, depth);
}

/** @throws {Error} */
function inflateTypeParamSlice(
  flat: Ref<FlatAst>,
  ic: Mut<InflateCtx>,
  off: usize,
  nodeLen: usize,
  startRel: usize,
  count: usize,
  depth: usize,
): TypeParam[] {
  checkedSliceCount(nodeLen, startRel, count);
  let out: TypeParam[] = [];
  for (let i: usize = 0; i < count; i++) {
    out.push(inflateTypeParam(flat, ic, checkedChild(flat, off, nodeLen, startRel + i), depth));
  }
  return out;
}

/** @throws {Error} */
function inflateParamSlice(
  flat: Ref<FlatAst>,
  ic: Mut<InflateCtx>,
  off: usize,
  nodeLen: usize,
  startRel: usize,
  count: usize,
  depth: usize,
): Param[] {
  checkedSliceCount(nodeLen, startRel, count);
  let out: Param[] = [];
  for (let i: usize = 0; i < count; i++) {
    out.push(inflateParam(flat, ic, checkedChild(flat, off, nodeLen, startRel + i), depth));
  }
  return out;
}

/** @throws {Error} */
function inflateParamTail(
  flat: Ref<FlatAst>,
  ic: Mut<InflateCtx>,
  off: usize,
  nodeLen: usize,
  startRel: usize,
  depth: usize,
): Param[] {
  if (nodeLen < startRel) {
    throw new Error("FlatAst parameter list has fewer children than required");
  }
  return inflateParamSlice(flat, ic, off, nodeLen, startRel, nodeLen - startRel, depth);
}

/** @throws {Error} */
function inflatePatternSlice(
  flat: Ref<FlatAst>,
  ic: Mut<InflateCtx>,
  off: usize,
  nodeLen: usize,
  startRel: usize,
  count: usize,
  depth: usize,
): Pattern[] {
  checkedSliceCount(nodeLen, startRel, count);
  let out: Pattern[] = [];
  for (let i: usize = 0; i < count; i++) {
    out.push(inflatePattern(flat, ic, checkedChild(flat, off, nodeLen, startRel + i), depth));
  }
  return out;
}

/** @throws {Error} */
function inflatePatternTail(
  flat: Ref<FlatAst>,
  ic: Mut<InflateCtx>,
  off: usize,
  nodeLen: usize,
  startRel: usize,
  depth: usize,
): Pattern[] {
  if (nodeLen < startRel) {
    throw new Error("FlatAst pattern list has fewer children than required");
  }
  return inflatePatternSlice(flat, ic, off, nodeLen, startRel, nodeLen - startRel, depth);
}

/** @throws {Error} */
export function inflateProgram(flat: Ref<FlatAst>): Program {
  checkParallelArrays(flat);
  if (flat.kinds.length === 0) {
    if (flat.root !== 0) {
      throw new Error("FlatAst empty store must have root=0");
    }
    return [];
  }
  let ic = new InflateCtx();
  for (let i: usize = 0; i < flat.kinds.length; i++) ic.visited.push(false);
  const root = enterNode(flat, ic, flat.root, 0);
  checkedKind(flat, root, NK_PROGRAM, "program");
  const off = flat.childOffsets[root]! as usize;
  const len = flat.childLens[root]! as usize;
  return inflateStmtSlice(flat, ic, off, len, 0, len, 1);
}

/** @throws {Error} */
function inflateClassBody(flat: Ref<FlatAst>, ic: Mut<InflateCtx>, idx: usize, depth: usize): ClassNode {
  const off = flat.childOffsets[idx]! as usize;
  const len = flat.childLens[idx]! as usize;
  const start = flat.starts[idx]! as usize;
  const end = flat.ends[idx]! as usize;
  const astId = flat.astIds[idx]! as usize;
  const ex = flat.payloads[idx]! as usize;
  const name = checkedOptStr(flat, checkedExtra(flat, ex));
  const isAbstract = checkedExtra(flat, ex + 1) !== 0;
  const doc = checkedOptStr(flat, checkedExtra(flat, ex + 2));
  const decCount = checkedExtra(flat, ex + 3) as usize;
  const tpCount = checkedExtra(flat, ex + 4) as usize;
  const implCount = checkedExtra(flat, ex + 5) as usize;
  const memCount = checkedExtra(flat, ex + 6) as usize;
  const marksRaw = checkedExtra(flat, ex + 7);
  const derivesRes = readExtraOptStringList(flat, ex + 8);

  let cur: usize = 0;
  const decorators = inflateExprSlice(flat, ic, off, len, cur, decCount, depth + 1);
  cur += decCount;
  const typeParams = inflateTypeParamSlice(flat, ic, off, len, cur, tpCount, depth + 1);
  cur += tpCount;
  const extCid = checkedChild(flat, off, len, cur);
  cur += 1;
  const extExpr = extCid === FLAT_NONE ? undefined : inflateExpr(flat, ic, extCid, depth + 1);
  const impls = inflateTypeSlice(flat, ic, off, len, cur, implCount, depth + 1);
  cur += implCount;
  let members: ClassMember[] = [];
  for (let i: usize = 0; i < memCount; i++) {
    members.push(inflateClassMember(flat, ic, checkedChild(flat, off, len, cur + i), depth + 1));
  }
  cur += memCount;
  let marks: Expr[] | undefined = undefined;
  if (marksRaw !== FLAT_NONE) {
    marks = inflateExprSlice(flat, ic, off, len, cur, marksRaw as usize, depth + 1);
  }

  let node: ClassNode = {
    start,
    end,
    id: astId,
    name,
    abstract: isAbstract,
    decorators,
    typeParams,
    extends: extExpr,
    implements: impls,
    members,
  };
  if (derivesRes.list !== undefined) node.derives = derivesRes.list;
  if (doc !== undefined) node.doc = doc;
  if (marks !== undefined) node.marks = marks;
  return node;
}

/** @throws {Error} */
function inflateExpr(flat: Ref<FlatAst>, ic: Mut<InflateCtx>, id: FlatNodeId, depth: usize): Expr {
  const idx = enterNode(flat, ic, id, depth);
  const kind = flat.kinds[idx]!;
  const start = flat.starts[idx]! as usize;
  const end = flat.ends[idx]! as usize;
  const astId = flat.astIds[idx]! as usize;
  const off = flat.childOffsets[idx]! as usize;
  const len = flat.childLens[idx]! as usize;
  const payload = flat.payloads[idx]!;

  switch (kind) {
    case NK_EXPR_INT:
      return {
        start,
        end,
        id: astId,
        kind: "int",
        value: checkedBigInt(flat, payload),
      };
    case NK_EXPR_FLOAT:
      return {
        start,
        end,
        id: astId,
        kind: "float",
        value: checkedFloat(flat, payload),
      };
    case NK_EXPR_BIGINT:
      return {
        start,
        end,
        id: astId,
        kind: "bigint",
        value: checkedBigInt(flat, payload),
      };
    case NK_EXPR_NULL:
      return { start, end, id: astId, kind: "null" };
    case NK_EXPR_THIS:
      return { start, end, id: astId, kind: "this" };
    case NK_EXPR_SUPER:
      return { start, end, id: astId, kind: "super" };
    case NK_EXPR_REGEX: {
      const ex = payload as usize;
      return {
        start,
        end,
        id: astId,
        kind: "regex",
        pattern: checkedStr(flat, checkedExtra(flat, ex)),
        flags: checkedStr(flat, checkedExtra(flat, ex + 1)),
      };
    }
    case NK_EXPR_TEMPLATE: {
      const q = readExtraStringList(flat, payload as usize);
      const r = readExtraStringList(flat, q.next);
      return {
        start,
        end,
        id: astId,
        kind: "template",
        quasis: q.list,
        raw: r.list,
        exprs: inflateExprSlice(flat, ic, off, len, 0, len, depth + 1),
      };
    }
    case NK_EXPR_TAGGED: {
      const taCount = payload as usize;
      const tag = inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1);
      const typeArgs = inflateTypeSlice(flat, ic, off, len, 1, taCount, depth + 1);
      const template = inflateExpr(flat, ic, checkedChild(flat, off, len, 1 + taCount), depth + 1);
      return {
        start,
        end,
        id: astId,
        kind: "tagged",
        tag,
        typeArgs,
        template,
      };
    }
    case NK_EXPR_BOOL:
      return { start, end, id: astId, kind: "bool", value: payload !== 0 };
    case NK_EXPR_STRING:
      return {
        start,
        end,
        id: astId,
        kind: "string",
        value: checkedStr(flat, payload),
      };
    case NK_EXPR_IDENT:
      return {
        start,
        end,
        id: astId,
        kind: "ident",
        name: checkedStr(flat, payload),
      };
    case NK_EXPR_SPREAD:
      return {
        start,
        end,
        id: astId,
        kind: "spread",
        value: inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
      };
    case NK_EXPR_ARRAY: {
      let elements: Extract<Expr, { kind: "array" }>["elements"] = [];
      for (let i: usize = 0; i < len; i++) {
        const cid = checkedChild(flat, off, len, i);
        if (cid === FLAT_NONE) {
          elements.push(undefined);
        } else {
          elements.push(inflateExpr(flat, ic, cid, depth + 1));
        }
      }
      return { start, end, id: astId, kind: "array", elements };
    }
    case NK_EXPR_OBJECT: {
      let props: ObjectProp[] = [];
      for (let i: usize = 0; i < len; i++) {
        props.push(inflateObjectProp(flat, ic, checkedChild(flat, off, len, i), depth + 1));
      }
      return { start, end, id: astId, kind: "object", props };
    }
    case NK_EXPR_FUNCTION: {
      const ex = payload as usize;
      const name = checkedOptStr(flat, checkedExtra(flat, ex));
      const flags = checkedExtra(flat, ex + 1);
      const tpCount = checkedExtra(flat, ex + 2) as usize;
      const pCount = checkedExtra(flat, ex + 3) as usize;
      const bCount = checkedExtra(flat, ex + 4) as usize;
      let cur: usize = 0;
      const typeParams = inflateTypeParamSlice(flat, ic, off, len, cur, tpCount, depth + 1);
      cur += tpCount;
      const params = inflateParamSlice(flat, ic, off, len, cur, pCount, depth + 1);
      cur += pCount;
      const rtCid = checkedChild(flat, off, len, cur);
      cur += 1;
      const returnType =
        rtCid === FLAT_NONE ? undefined : inflateTypeNode(flat, ic, rtCid, depth + 1);
      const body = inflateStmtSlice(flat, ic, off, len, cur, bCount, depth + 1);
      return {
        start,
        end,
        id: astId,
        kind: "function",
        name,
        async: (flags & 1) !== 0,
        generator: (flags & 2) !== 0,
        typeParams,
        params,
        returnType,
        body,
      };
    }
    case NK_EXPR_ARROW: {
      const ex = payload as usize;
      const flags = checkedExtra(flat, ex);
      const tpCount = checkedExtra(flat, ex + 1) as usize;
      const pCount = checkedExtra(flat, ex + 2) as usize;
      const bCount = checkedExtra(flat, ex + 3) as usize;
      let cur: usize = 0;
      const typeParams = inflateTypeParamSlice(flat, ic, off, len, cur, tpCount, depth + 1);
      cur += tpCount;
      const params = inflateParamSlice(flat, ic, off, len, cur, pCount, depth + 1);
      cur += pCount;
      const rtCid = checkedChild(flat, off, len, cur);
      cur += 1;
      const returnType =
        rtCid === FLAT_NONE ? undefined : inflateTypeNode(flat, ic, rtCid, depth + 1);
      const thCid = checkedChild(flat, off, len, cur);
      cur += 1;
      const throwsType =
        thCid === FLAT_NONE ? undefined : inflateTypeNode(flat, ic, thCid, depth + 1);
      const bodyIsExpr = (flags & 4) !== 0;
      const body: Expr | Stmt[] = bodyIsExpr
        ? inflateExpr(flat, ic, checkedChild(flat, off, len, cur), depth + 1)
        : inflateStmtSlice(flat, ic, off, len, cur, bCount, depth + 1);
      if (throwsType !== undefined) {
        return {
          start,
          end,
          id: astId,
          kind: "arrow",
          move: (flags & 1) !== 0,
          async: (flags & 2) !== 0,
          typeParams,
          params,
          returnType,
          throws: throwsType,
          body,
        };
      }
      return {
        start,
        end,
        id: astId,
        kind: "arrow",
        move: (flags & 1) !== 0,
        async: (flags & 2) !== 0,
        typeParams,
        params,
        returnType,
        body,
      };
    }
    case NK_EXPR_MEMBER:
      return {
        start,
        end,
        id: astId,
        kind: "member",
        object: inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
        name: checkedStr(flat, payload >> 1),
        optional: (payload & 1) !== 0,
      };
    case NK_EXPR_INDEX:
      return {
        start,
        end,
        id: astId,
        kind: "index",
        object: inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
        index: inflateExpr(flat, ic, checkedChild(flat, off, len, 1), depth + 1),
        optional: payload !== 0,
      };
    case NK_EXPR_CALL: {
      const ex = payload as usize;
      const flags = checkedExtra(flat, ex);
      const taCount = checkedExtra(flat, ex + 1) as usize;
      const argCount = checkedExtra(flat, ex + 2) as usize;
      const shown = checkedOptStr(flat, checkedExtra(flat, ex + 3));
      const callee = inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1);
      const typeArgs = inflateTypeSlice(flat, ic, off, len, 1, taCount, depth + 1);
      const args = inflateExprSlice(flat, ic, off, len, 1 + taCount, argCount, depth + 1);
      const optional = (flags & 1) !== 0;
      const isImpl = (flags & 2) !== 0;
      if (isImpl && shown !== undefined) {
        return {
          start,
          end,
          id: astId,
          kind: "call",
          callee,
          typeArgs,
          args,
          optional,
          implementation: true,
          shown,
        };
      }
      if (isImpl) {
        return {
          start,
          end,
          id: astId,
          kind: "call",
          callee,
          typeArgs,
          args,
          optional,
          implementation: true,
        };
      }
      if (shown !== undefined) {
        return {
          start,
          end,
          id: astId,
          kind: "call",
          callee,
          typeArgs,
          args,
          optional,
          shown,
        };
      }
      return {
        start,
        end,
        id: astId,
        kind: "call",
        callee,
        typeArgs,
        args,
        optional,
      };
    }
    case NK_EXPR_NEW: {
      const ex = payload as usize;
      const taCount = checkedExtra(flat, ex) as usize;
      const argRaw = checkedExtra(flat, ex + 1);
      const callee = inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1);
      const typeArgs = inflateTypeSlice(flat, ic, off, len, 1, taCount, depth + 1);
      const args =
        argRaw === FLAT_NONE
          ? undefined
          : inflateExprSlice(flat, ic, off, len, 1 + taCount, argRaw as usize, depth + 1);
      return { start, end, id: astId, kind: "new", callee, typeArgs, args };
    }
    case NK_EXPR_INSTANTIATION:
      return {
        start,
        end,
        id: astId,
        kind: "instantiation",
        expr: inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
        typeArgs: inflateTypeTail(flat, ic, off, len, 1, depth + 1),
      };
    case NK_EXPR_META:
      if (payload === 0) {
        return { start, end, id: astId, kind: "meta", name: "import.meta" };
      }
      return { start, end, id: astId, kind: "meta", name: "new.target" };
    case NK_EXPR_IMPORT:
      return {
        start,
        end,
        id: astId,
        kind: "import",
        args: inflateExprSlice(flat, ic, off, len, 0, len, depth + 1),
      };
    case NK_EXPR_NON_NULL: {
      const ex = payload as usize;
      const redCode = checkedExtra(flat, ex);
      const reason = checkedOptStr(flat, checkedExtra(flat, ex + 1));
      const expr = inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1);
      const nCid = checkedChild(flat, off, len, 1);
      const narrows =
        nCid === FLAT_NONE ? undefined : inflateTypeNode(flat, ic, nCid, depth + 1);
      const redundant: boolean | undefined =
        redCode === 0 ? undefined : redCode === 2;
      let node: Extract<Expr, { kind: "nonNull" }> = {
        start,
        end,
        id: astId,
        kind: "nonNull",
        expr,
      };
      if (narrows !== undefined) node.narrows = narrows;
      if (reason !== undefined) node.reason = reason;
      if (redundant !== undefined) node.redundant = redundant;
      return node;
    }
    case NK_EXPR_THROW:
      return {
        start,
        end,
        id: astId,
        kind: "throw",
        value: inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
      };
    case NK_EXPR_CLASS: {
      const c = inflateClassBody(flat, ic, idx, depth);
      return { ...c, kind: "class" };
    }
    case NK_EXPR_PRIVATE_NAME:
      return {
        start,
        end,
        id: astId,
        kind: "privateName",
        name: checkedStr(flat, payload),
      };
    case NK_EXPR_UNARY:
      return {
        start,
        end,
        id: astId,
        kind: "unary",
        op: decodeUnaryOp(payload),
        operand: inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
      };
    case NK_EXPR_UPDATE: {
      const operand = inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1);
      const prefix = (payload & 1) !== 0;
      if ((payload & 2) === 0) {
        return {
          start,
          end,
          id: astId,
          kind: "update",
          op: "++",
          prefix,
          operand,
        };
      }
      return {
        start,
        end,
        id: astId,
        kind: "update",
        op: "--",
        prefix,
        operand,
      };
    }
    case NK_EXPR_BINARY:
      return {
        start,
        end,
        id: astId,
        kind: "binary",
        op: decodeBinaryOp(payload),
        left: inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
        right: inflateExpr(flat, ic, checkedChild(flat, off, len, 1), depth + 1),
      };
    case NK_EXPR_CONDITIONAL:
      return {
        start,
        end,
        id: astId,
        kind: "conditional",
        cond: inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
        then: inflateExpr(flat, ic, checkedChild(flat, off, len, 1), depth + 1),
        else: inflateExpr(flat, ic, checkedChild(flat, off, len, 2), depth + 1),
      };
    case NK_EXPR_ASSIGN:
      return {
        start,
        end,
        id: astId,
        kind: "assign",
        op: decodeAssignOp(payload),
        target: inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
        value: inflateExpr(flat, ic, checkedChild(flat, off, len, 1), depth + 1),
      };
    case NK_EXPR_PIPE:
      return {
        start,
        end,
        id: astId,
        kind: "pipe",
        value: inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
        body: inflateExpr(flat, ic, checkedChild(flat, off, len, 1), depth + 1),
      };
    case NK_EXPR_TOPIC:
      return { start, end, id: astId, kind: "topic" };
    case NK_EXPR_MATCH: {
      const subject = inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1);
      let arms: MatchArm[] = [];
      for (let i: usize = 1; i < len; i++) {
        arms.push(inflateMatchArm(flat, ic, checkedChild(flat, off, len, i), depth + 1));
      }
      return { start, end, id: astId, kind: "match", subject, arms };
    }
    case NK_EXPR_COMPTIME:
      return {
        start,
        end,
        id: astId,
        kind: "comptime",
        expr: inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
      };
    case NK_EXPR_UNSAFE:
      return {
        start,
        end,
        id: astId,
        kind: "unsafe",
        expr: inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
      };
    case NK_EXPR_DESTRUCTURE:
      return {
        start,
        end,
        id: astId,
        kind: "destructure",
        pattern: inflatePattern(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
        value: inflateExpr(flat, ic, checkedChild(flat, off, len, 1), depth + 1),
      };
    case NK_EXPR_SEQUENCE:
      return {
        start,
        end,
        id: astId,
        kind: "sequence",
        exprs: inflateExprSlice(flat, ic, off, len, 0, len, depth + 1),
      };
    case NK_EXPR_YIELD: {
      const vCid = checkedChild(flat, off, len, 0);
      return {
        start,
        end,
        id: astId,
        kind: "yield",
        value: vCid === FLAT_NONE ? undefined : inflateExpr(flat, ic, vCid, depth + 1),
        delegate: payload !== 0,
      };
    }
    case NK_EXPR_AS:
      return {
        start,
        end,
        id: astId,
        kind: "as",
        expr: inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
        type: inflateTypeNode(flat, ic, checkedChild(flat, off, len, 1), depth + 1),
      };
    case NK_EXPR_SATISFIES:
      return {
        start,
        end,
        id: astId,
        kind: "satisfies",
        expr: inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
        type: inflateTypeNode(flat, ic, checkedChild(flat, off, len, 1), depth + 1),
      };
    case NK_EXPR_MATCHES:
      return {
        start,
        end,
        id: astId,
        kind: "matches",
        expr: inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
        type: inflateTypeNode(flat, ic, checkedChild(flat, off, len, 1), depth + 1),
      };
    case NK_EXPR_MATCHES_PATTERN:
      return {
        start,
        end,
        id: astId,
        kind: "matchesPattern",
        expr: inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
        pattern: inflatePattern(flat, ic, checkedChild(flat, off, len, 1), depth + 1),
      };
    case NK_EXPR_ASSERTION:
      return {
        start,
        end,
        id: astId,
        kind: "assertion",
        type: inflateTypeNode(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
        expr: inflateExpr(flat, ic, checkedChild(flat, off, len, 1), depth + 1),
      };
    default:
      throw new Error(`FlatAst unexpected Expr node kind ${kind}`);
  }
}

/** @throws {Error} */
function inflateTypeNode(flat: Ref<FlatAst>, ic: Mut<InflateCtx>, id: FlatNodeId, depth: usize): TypeNode {
  const idx = enterNode(flat, ic, id, depth);
  const kind = flat.kinds[idx]!;
  const start = flat.starts[idx]! as usize;
  const end = flat.ends[idx]! as usize;
  const astId = flat.astIds[idx]! as usize;
  const off = flat.childOffsets[idx]! as usize;
  const len = flat.childLens[idx]! as usize;
  const payload = flat.payloads[idx]!;

  switch (kind) {
    case NK_TYPE_REF:
      return {
        start,
        end,
        id: astId,
        kind: "ref",
        name: checkedStr(flat, payload),
        args: inflateTypeSlice(flat, ic, off, len, 0, len, depth + 1),
      };
    case NK_TYPE_LITERAL:
      return {
        start,
        end,
        id: astId,
        kind: "literal",
        value: inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
      };
    case NK_TYPE_ARRAY:
      return {
        start,
        end,
        id: astId,
        kind: "array",
        element: inflateTypeNode(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
      };
    case NK_TYPE_TUPLE: {
      let elements: TupleElement[] = [];
      for (let i: usize = 0; i < len; i++) {
        elements.push(inflateTupleElement(flat, ic, checkedChild(flat, off, len, i), depth + 1));
      }
      return { start, end, id: astId, kind: "tuple", elements };
    }
    case NK_TYPE_OBJECT: {
      let members: TypeMember[] = [];
      for (let i: usize = 0; i < len; i++) {
        members.push(inflateTypeMember(flat, ic, checkedChild(flat, off, len, i), depth + 1));
      }
      return { start, end, id: astId, kind: "object", members };
    }
    case NK_TYPE_FUNCTION: {
      const ex = payload as usize;
      const flags = checkedExtra(flat, ex);
      const tpCount = checkedExtra(flat, ex + 1) as usize;
      const pCount = checkedExtra(flat, ex + 2) as usize;
      let cur: usize = 0;
      const typeParams = inflateTypeParamSlice(flat, ic, off, len, cur, tpCount, depth + 1);
      cur += tpCount;
      const params = inflateParamSlice(flat, ic, off, len, cur, pCount, depth + 1);
      cur += pCount;
      const returns = inflateTypeNode(flat, ic, checkedChild(flat, off, len, cur), depth + 1);
      const thCid = checkedChild(flat, off, len, cur + 1);
      const throwsType =
        thCid === FLAT_NONE ? undefined : inflateTypeNode(flat, ic, thCid, depth + 1);
      let node: Extract<TypeNode, { kind: "function" }> = {
        start,
        end,
        id: astId,
        kind: "function",
        typeParams,
        params,
        returns,
        construct: (flags & 1) !== 0,
        abstract: (flags & 2) !== 0,
      };
      if (throwsType !== undefined) node.throws = throwsType;
      return node;
    }
    case NK_TYPE_UNION:
      return {
        start,
        end,
        id: astId,
        kind: "union",
        types: inflateTypeSlice(flat, ic, off, len, 0, len, depth + 1),
      };
    case NK_TYPE_INTERSECTION:
      return {
        start,
        end,
        id: astId,
        kind: "intersection",
        types: inflateTypeSlice(flat, ic, off, len, 0, len, depth + 1),
      };
    case NK_TYPE_OPERATOR:
      return {
        start,
        end,
        id: astId,
        kind: "operator",
        op: decodeTypeOp(payload),
        type: inflateTypeNode(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
      };
    case NK_TYPE_INDEXED:
      return {
        start,
        end,
        id: astId,
        kind: "indexed",
        object: inflateTypeNode(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
        index: inflateTypeNode(flat, ic, checkedChild(flat, off, len, 1), depth + 1),
      };
    case NK_TYPE_QUERY:
      return {
        start,
        end,
        id: astId,
        kind: "query",
        target: inflateTypeNode(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
      };
    case NK_TYPE_IMPORT: {
      const ex = payload as usize;
      return {
        start,
        end,
        id: astId,
        kind: "import",
        module: checkedStr(flat, checkedExtra(flat, ex)),
        name: checkedOptStr(flat, checkedExtra(flat, ex + 1)),
        args: inflateTypeSlice(flat, ic, off, len, 0, len, depth + 1),
      };
    }
    case NK_TYPE_CONDITIONAL:
      return {
        start,
        end,
        id: astId,
        kind: "conditional",
        check: inflateTypeNode(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
        extends: inflateTypeNode(flat, ic, checkedChild(flat, off, len, 1), depth + 1),
        then: inflateTypeNode(flat, ic, checkedChild(flat, off, len, 2), depth + 1),
        else: inflateTypeNode(flat, ic, checkedChild(flat, off, len, 3), depth + 1),
      };
    case NK_TYPE_INFER: {
      const cCid = checkedChild(flat, off, len, 0);
      return {
        start,
        end,
        id: astId,
        kind: "infer",
        name: checkedStr(flat, payload),
        constraint:
          cCid === FLAT_NONE ? undefined : inflateTypeNode(flat, ic, cCid, depth + 1),
      };
    }
    case NK_TYPE_TEMPLATE: {
      const q = readExtraStringList(flat, payload as usize);
      return {
        start,
        end,
        id: astId,
        kind: "template",
        quasis: q.list,
        types: inflateTypeSlice(flat, ic, off, len, 0, len, depth + 1),
      };
    }
    case NK_TYPE_MAPPED: {
      const ex = payload as usize;
      const name = checkedStr(flat, checkedExtra(flat, ex));
      const flags = checkedExtra(flat, ex + 1);
      const asCid = checkedChild(flat, off, len, 1);
      const tCid = checkedChild(flat, off, len, 2);
      return {
        start,
        end,
        id: astId,
        kind: "mapped",
        name,
        constraint: inflateTypeNode(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
        as: asCid === FLAT_NONE ? undefined : inflateTypeNode(flat, ic, asCid, depth + 1),
        type: tCid === FLAT_NONE ? undefined : inflateTypeNode(flat, ic, tCid, depth + 1),
        readonly: decodeMappedSign(flags & 3),
        optional: decodeMappedSign((flags >> 2) & 3),
      };
    }
    case NK_TYPE_PREDICATE: {
      const tCid = checkedChild(flat, off, len, 0);
      return {
        start,
        end,
        id: astId,
        kind: "predicate",
        asserts: (payload & 1) !== 0,
        name: checkedStr(flat, payload >> 1),
        type: tCid === FLAT_NONE ? undefined : inflateTypeNode(flat, ic, tCid, depth + 1),
      };
    }
    default:
      throw new Error(`FlatAst unexpected TypeNode kind ${kind}`);
  }
}

/** @throws {Error} */
function inflateFuncBody(flat: Ref<FlatAst>, ic: Mut<InflateCtx>, idx: usize, depth: usize): Func {
  const len = flat.childLens[idx]! as usize;
  const start = flat.starts[idx]! as usize;
  const end = flat.ends[idx]! as usize;
  const astId = flat.astIds[idx]! as usize;
  const off = flat.childOffsets[idx]! as usize;
  const ex = flat.payloads[idx]! as usize;

  const name = checkedStr(flat, checkedExtra(flat, ex));
  const flags = checkedExtra(flat, ex + 1);
  const doc = checkedOptStr(flat, checkedExtra(flat, ex + 2));
  const tpCount = checkedExtra(flat, ex + 3) as usize;
  const pCount = checkedExtra(flat, ex + 4) as usize;
  const bodyRaw = checkedExtra(flat, ex + 5);
  const decRaw = checkedExtra(flat, ex + 6);
  const marksRaw = checkedExtra(flat, ex + 7);
  const overloadRes = readExtraOptStringList(flat, ex + 8);
  const hintsRes = readExtraOptStringList(flat, overloadRes.next);

  let cur: usize = 0;
  const typeParams = inflateTypeParamSlice(flat, ic, off, len, cur, tpCount, depth + 1);
  cur += tpCount;
  const params = inflateParamSlice(flat, ic, off, len, cur, pCount, depth + 1);
  cur += pCount;
  const rtCid = checkedChild(flat, off, len, cur);
  cur += 1;
  const returnType =
    rtCid === FLAT_NONE ? undefined : inflateTypeNode(flat, ic, rtCid, depth + 1);
  const thCid = checkedChild(flat, off, len, cur);
  cur += 1;
  const throwsType =
    thCid === FLAT_NONE ? undefined : inflateTypeNode(flat, ic, thCid, depth + 1);
  let body: Stmt[] | undefined = undefined;
  if (bodyRaw !== FLAT_NONE) {
    const bCount = bodyRaw as usize;
    body = inflateStmtSlice(flat, ic, off, len, cur, bCount, depth + 1);
    cur += bCount;
  }
  let decorators: Expr[] | undefined = undefined;
  if (decRaw !== FLAT_NONE) {
    const dCount = decRaw as usize;
    decorators = inflateExprSlice(flat, ic, off, len, cur, dCount, depth + 1);
    cur += dCount;
  }
  const jsCid = checkedChild(flat, off, len, cur);
  cur += 1;
  const js = jsCid === FLAT_NONE ? undefined : inflateJsName(flat, ic, jsCid, depth + 1);
  let marks: Expr[] | undefined = undefined;
  if (marksRaw !== FLAT_NONE) {
    marks = inflateExprSlice(flat, ic, off, len, cur, marksRaw as usize, depth + 1);
  }

  let fn: Func = {
    start,
    end,
    id: astId,
    kind: "function",
    name,
    async: (flags & 1) !== 0,
    generator: (flags & 2) !== 0,
    macro: (flags & 4) !== 0,
    typeParams,
    params,
    returnType,
    body,
  };
  if ((flags & 8) !== 0) fn.lint = true;
  if (throwsType !== undefined) fn.throws = throwsType;
  if (decorators !== undefined) fn.decorators = decorators;
  if (js !== undefined) fn.js = js;
  if (overloadRes.list !== undefined) fn.overloadNames = overloadRes.list;
  if ((flags & 16) !== 0) fn.signature = true;
  if ((flags & 32) !== 0) fn.blocking = true;
  if ((flags & 64) !== 0) fn.noPanic = true;
  if (hintsRes.list !== undefined) fn.hints = hintsRes.list;
  if ((flags & 128) !== 0) fn.probe = true;
  if ((flags & 256) !== 0) fn.weak = true;
  if ((flags & 512) !== 0) fn.init = true;
  if ((flags & 1024) !== 0) fn.tailcall = true;
  if (doc !== undefined) fn.doc = doc;
  if (marks !== undefined) fn.marks = marks;
  return fn;
}

/** @throws {Error} */
function inflateStmt(flat: Ref<FlatAst>, ic: Mut<InflateCtx>, id: FlatNodeId, depth: usize): Stmt {
  const idx = enterNode(flat, ic, id, depth);
  const kind = flat.kinds[idx]!;
  const start = flat.starts[idx]! as usize;
  const end = flat.ends[idx]! as usize;
  const astId = flat.astIds[idx]! as usize;
  const off = flat.childOffsets[idx]! as usize;
  const len = flat.childLens[idx]! as usize;
  const payload = flat.payloads[idx]!;

  switch (kind) {
    case NK_STMT_EXPR:
      return {
        start,
        end,
        id: astId,
        kind: "expr",
        expr: inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
      };
    case NK_STMT_LET: {
      const ex = payload as usize;
      const flags = checkedExtra(flat, ex);
      const doc = checkedOptStr(flat, checkedExtra(flat, ex + 1));
      let declarations: Declarator[] = [];
      for (let i: usize = 0; i < len; i++) {
        declarations.push(inflateDeclarator(flat, ic, checkedChild(flat, off, len, i), depth + 1));
      }
      let node: Extract<Stmt, { kind: "let" }> = {
        start,
        end,
        id: astId,
        kind: "let",
        keyword: decodeLetKeyword(flags & 15),
        declarations,
      };
      if ((flags & 16) !== 0) node.threadLocal = true;
      if (doc !== undefined) node.doc = doc;
      return node;
    }
    case NK_STMT_RETURN: {
      const vCid = checkedChild(flat, off, len, 0);
      let node: Extract<Stmt, { kind: "return" }> = {
        start,
        end,
        id: astId,
        kind: "return",
        value: vCid === FLAT_NONE ? undefined : inflateExpr(flat, ic, vCid, depth + 1),
      };
      if (payload !== 0) node.musttail = true;
      return node;
    }
    case NK_STMT_IF: {
      const ex = payload as usize;
      const thenCount = checkedExtra(flat, ex) as usize;
      const elseRaw = checkedExtra(flat, ex + 1);
      const cond = inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1);
      const thenStmts = inflateStmtSlice(flat, ic, off, len, 1, thenCount, depth + 1);
      const elseStmts =
        elseRaw === FLAT_NONE
          ? undefined
          : inflateStmtSlice(flat, ic, off, len, 1 + thenCount, elseRaw as usize, depth + 1);
      return {
        start,
        end,
        id: astId,
        kind: "if",
        cond,
        then: thenStmts,
        else: elseStmts,
      };
    }
    case NK_STMT_WHILE:
      return {
        start,
        end,
        id: astId,
        kind: "while",
        cond: inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
        body: inflateStmtTail(flat, ic, off, len, 1, depth + 1),
      };
    case NK_STMT_DO_WHILE:
      return {
        start,
        end,
        id: astId,
        kind: "doWhile",
        body: inflateStmtTail(flat, ic, off, len, 1, depth + 1),
        cond: inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
      };
    case NK_STMT_SWITCH: {
      const discriminant = inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1);
      let cases: SwitchCase[] = [];
      for (let i: usize = 1; i < len; i++) {
        cases.push(inflateSwitchCase(flat, ic, checkedChild(flat, off, len, i), depth + 1));
      }
      let node: Extract<Stmt, { kind: "switch" }> = {
        start,
        end,
        id: astId,
        kind: "switch",
        discriminant,
        cases,
      };
      if (payload !== 0) node.jumpTable = true;
      return node;
    }
    case NK_STMT_LABELED:
      return {
        start,
        end,
        id: astId,
        kind: "labeled",
        label: checkedStr(flat, payload),
        body: inflateStmt(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
      };
    case NK_STMT_BREAK:
      return {
        start,
        end,
        id: astId,
        kind: "break",
        label: checkedOptStr(flat, payload),
      };
    case NK_STMT_CONTINUE:
      return {
        start,
        end,
        id: astId,
        kind: "continue",
        label: checkedOptStr(flat, payload),
      };
    case NK_STMT_THROW:
      return {
        start,
        end,
        id: astId,
        kind: "throw",
        value: inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
      };
    case NK_STMT_TRY: {
      const ex = payload as usize;
      const blockCount = checkedExtra(flat, ex) as usize;
      const handlerRaw = checkedExtra(flat, ex + 1);
      const finRaw = checkedExtra(flat, ex + 2);
      const pCid = checkedChild(flat, off, len, 0);
      const ptCid = checkedChild(flat, off, len, 1);
      let cur: usize = 2;
      const block = inflateStmtSlice(flat, ic, off, len, cur, blockCount, depth + 1);
      cur += blockCount;
      let handler: Stmt[] | undefined = undefined;
      if (handlerRaw !== FLAT_NONE) {
        const hCount = handlerRaw as usize;
        handler = inflateStmtSlice(flat, ic, off, len, cur, hCount, depth + 1);
        cur += hCount;
      }
      let finalizer: Stmt[] | undefined = undefined;
      if (finRaw !== FLAT_NONE) {
        finalizer = inflateStmtSlice(flat, ic, off, len, cur, finRaw as usize, depth + 1);
      }
      return {
        start,
        end,
        id: astId,
        kind: "try",
        block,
        param: pCid === FLAT_NONE ? undefined : inflatePattern(flat, ic, pCid, depth + 1),
        paramType:
          ptCid === FLAT_NONE ? undefined : inflateTypeNode(flat, ic, ptCid, depth + 1),
        handler,
        finalizer,
      };
    }
    case NK_STMT_FOR: {
      const initCid = checkedChild(flat, off, len, 0);
      const testCid = checkedChild(flat, off, len, 1);
      const updCid = checkedChild(flat, off, len, 2);
      return {
        start,
        end,
        id: astId,
        kind: "for",
        init: initCid === FLAT_NONE ? undefined : inflateStmt(flat, ic, initCid, depth + 1),
        test: testCid === FLAT_NONE ? undefined : inflateExpr(flat, ic, testCid, depth + 1),
        update: updCid === FLAT_NONE ? undefined : inflateExpr(flat, ic, updCid, depth + 1),
        body: inflateStmtTail(flat, ic, off, len, 3, depth + 1),
      };
    }
    case NK_STMT_FOR_IN:
    case NK_STMT_FOR_OF: {
      const leftIsStmt = (payload & 4) !== 0;
      const left: Stmt | Pattern = leftIsStmt
        ? inflateStmt(flat, ic, checkedChild(flat, off, len, 0), depth + 1)
        : inflatePattern(flat, ic, checkedChild(flat, off, len, 0), depth + 1);
      const right = inflateExpr(flat, ic, checkedChild(flat, off, len, 1), depth + 1);
      const body = inflateStmtTail(flat, ic, off, len, 2, depth + 1);
      const isAwait = (payload & 1) !== 0;
      const isMut = (payload & 2) !== 0;
      if (kind === NK_STMT_FOR_IN) {
        if (isMut) {
          return {
            start,
            end,
            id: astId,
            kind: "forIn",
            await: isAwait,
            mutable: true,
            left,
            right,
            body,
          };
        }
        return {
          start,
          end,
          id: astId,
          kind: "forIn",
          await: isAwait,
          left,
          right,
          body,
        };
      }
      if (isMut) {
        return {
          start,
          end,
          id: astId,
          kind: "forOf",
          await: isAwait,
          mutable: true,
          left,
          right,
          body,
        };
      }
      return {
        start,
        end,
        id: astId,
        kind: "forOf",
        await: isAwait,
        left,
        right,
        body,
      };
    }
    case NK_STMT_BLOCK:
      return {
        start,
        end,
        id: astId,
        kind: "block",
        body: inflateStmtSlice(flat, ic, off, len, 0, len, depth + 1),
      };
    case NK_STMT_EMPTY:
      return { start, end, id: astId, kind: "empty" };
    case NK_STMT_DEBUGGER:
      return { start, end, id: astId, kind: "debugger" };
    case NK_STMT_ENUM: {
      const ex = payload as usize;
      const name = checkedStr(flat, checkedExtra(flat, ex));
      const isConst = checkedExtra(flat, ex + 1) !== 0;
      const doc = checkedOptStr(flat, checkedExtra(flat, ex + 2));
      const tpCount = checkedExtra(flat, ex + 3) as usize;
      const memCount = checkedExtra(flat, ex + 4) as usize;
      const decRaw = checkedExtra(flat, ex + 5);
      const derivesRes = readExtraOptStringList(flat, ex + 6);
      let cur: usize = 0;
      const typeParams = inflateTypeParamSlice(flat, ic, off, len, cur, tpCount, depth + 1);
      cur += tpCount;
      let members: EnumMember[] = [];
      for (let i: usize = 0; i < memCount; i++) {
        members.push(inflateEnumMember(flat, ic, checkedChild(flat, off, len, cur + i), depth + 1));
      }
      cur += memCount;
      let decorators: Expr[] | undefined = undefined;
      if (decRaw !== FLAT_NONE) {
        decorators = inflateExprSlice(flat, ic, off, len, cur, decRaw as usize, depth + 1);
      }
      let node: Extract<Stmt, { kind: "enum" }> = {
        start,
        end,
        id: astId,
        kind: "enum",
        name,
        const: isConst,
        typeParams,
        members,
      };
      if (decorators !== undefined) node.decorators = decorators;
      if (derivesRes.list !== undefined) node.derives = derivesRes.list;
      if (doc !== undefined) node.doc = doc;
      return node;
    }
    case NK_STMT_NAMESPACE: {
      const ex = payload as usize;
      const name = checkedStr(flat, checkedExtra(flat, ex));
      const flags = checkedExtra(flat, ex + 1);
      const body =
        (flags & 4) !== 0 ? inflateStmtSlice(flat, ic, off, len, 0, len, depth + 1) : undefined;
      return {
        start,
        end,
        id: astId,
        kind: "namespace",
        name,
        quoted: (flags & 1) !== 0,
        global: (flags & 2) !== 0,
        body,
      };
    }
    case NK_STMT_DECLARE:
      return {
        start,
        end,
        id: astId,
        kind: "declare",
        body: inflateStmt(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
      };
    case NK_STMT_COMPTIME:
      return {
        start,
        end,
        id: astId,
        kind: "comptime",
        body: inflateStmtSlice(flat, ic, off, len, 0, len, depth + 1),
      };
    case NK_STMT_UNSAFE:
      return {
        start,
        end,
        id: astId,
        kind: "unsafe",
        body: inflateStmtSlice(flat, ic, off, len, 0, len, depth + 1),
      };
    case NK_STMT_IMPORT: {
      const ex = payload as usize;
      const flags = checkedExtra(flat, ex);
      const def = checkedOptStr(flat, checkedExtra(flat, ex + 1));
      const ns = checkedOptStr(flat, checkedExtra(flat, ex + 2));
      const mod = checkedStr(flat, checkedExtra(flat, ex + 3));
      const attrCid = checkedChild(flat, off, len, 0);
      let named: Specifier[] | undefined = undefined;
      if ((flags & 4) !== 0) {
        let specs: Specifier[] = [];
        for (let i: usize = 1; i < len; i++) {
          specs.push(inflateSpecifier(flat, ic, checkedChild(flat, off, len, i), depth + 1));
        }
        named = specs;
      }
      return {
        start,
        end,
        id: astId,
        kind: "import",
        typeOnly: (flags & 1) !== 0,
        defer: (flags & 2) !== 0,
        default: def,
        namespace: ns,
        named,
        module: mod,
        attributes: attrCid === FLAT_NONE ? undefined : inflateExpr(flat, ic, attrCid, depth + 1),
      };
    }
    case NK_STMT_IMPORT_EQUALS: {
      const ex = payload as usize;
      return {
        start,
        end,
        id: astId,
        kind: "importEquals",
        typeOnly: checkedExtra(flat, ex) !== 0,
        name: checkedStr(flat, checkedExtra(flat, ex + 1)),
        require: checkedOptStr(flat, checkedExtra(flat, ex + 2)),
        entity: checkedOptStr(flat, checkedExtra(flat, ex + 3)),
      };
    }
    case NK_STMT_EXPORT:
      return {
        start,
        end,
        id: astId,
        kind: "export",
        body: inflateStmt(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
      };
    case NK_STMT_EXPORT_DEFAULT: {
      const dCid = checkedChild(flat, off, len, 0);
      const vCid = checkedChild(flat, off, len, 1);
      return {
        start,
        end,
        id: astId,
        kind: "exportDefault",
        declaration: dCid === FLAT_NONE ? undefined : inflateStmt(flat, ic, dCid, depth + 1),
        value: vCid === FLAT_NONE ? undefined : inflateExpr(flat, ic, vCid, depth + 1),
      };
    }
    case NK_STMT_EXPORT_NAMED: {
      const ex = payload as usize;
      let specifiers: Specifier[] = [];
      for (let i: usize = 0; i < len; i++) {
        specifiers.push(inflateSpecifier(flat, ic, checkedChild(flat, off, len, i), depth + 1));
      }
      return {
        start,
        end,
        id: astId,
        kind: "exportNamed",
        typeOnly: checkedExtra(flat, ex) !== 0,
        specifiers,
        module: checkedOptStr(flat, checkedExtra(flat, ex + 1)),
      };
    }
    case NK_STMT_EXPORT_ALL: {
      const ex = payload as usize;
      return {
        start,
        end,
        id: astId,
        kind: "exportAll",
        typeOnly: checkedExtra(flat, ex) !== 0,
        alias: checkedOptStr(flat, checkedExtra(flat, ex + 1)),
        module: checkedStr(flat, checkedExtra(flat, ex + 2)),
      };
    }
    case NK_STMT_EXPORT_ASSIGN:
      return {
        start,
        end,
        id: astId,
        kind: "exportAssign",
        value: inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
      };
    case NK_STMT_EXPORT_AS_NAMESPACE:
      return {
        start,
        end,
        id: astId,
        kind: "exportAsNamespace",
        name: checkedStr(flat, payload),
      };
    case NK_STMT_TYPE_ALIAS: {
      const ex = payload as usize;
      const name = checkedStr(flat, checkedExtra(flat, ex));
      const tpCount = checkedExtra(flat, ex + 1) as usize;
      const decRaw = checkedExtra(flat, ex + 2);
      const shown = checkedOptStr(flat, checkedExtra(flat, ex + 3));
      const doc = checkedOptStr(flat, checkedExtra(flat, ex + 4));
      let cur: usize = 0;
      const type = inflateTypeNode(flat, ic, checkedChild(flat, off, len, cur), depth + 1);
      cur += 1;
      const typeParams = inflateTypeParamSlice(flat, ic, off, len, cur, tpCount, depth + 1);
      cur += tpCount;
      let decorators: Expr[] | undefined = undefined;
      if (decRaw !== FLAT_NONE) {
        const dCount = decRaw as usize;
        decorators = inflateExprSlice(flat, ic, off, len, cur, dCount, depth + 1);
        cur += dCount;
      }
      const jsCid = checkedChild(flat, off, len, cur);
      const js = jsCid === FLAT_NONE ? undefined : inflateJsName(flat, ic, jsCid, depth + 1);
      let node: TypeAlias = {
        start,
        end,
        id: astId,
        kind: "typeAlias",
        name,
        typeParams,
        type,
      };
      if (decorators !== undefined) node.decorators = decorators;
      if (js !== undefined) node.js = js;
      if (shown !== undefined) node.shown = shown;
      if (doc !== undefined) node.doc = doc;
      return node;
    }
    case NK_STMT_INTERFACE: {
      const ex = payload as usize;
      const name = checkedStr(flat, checkedExtra(flat, ex));
      const doc = checkedOptStr(flat, checkedExtra(flat, ex + 1));
      const tpCount = checkedExtra(flat, ex + 2) as usize;
      const extCount = checkedExtra(flat, ex + 3) as usize;
      const memCount = checkedExtra(flat, ex + 4) as usize;
      const decRaw = checkedExtra(flat, ex + 5);
      const ctorListRaw = checkedExtra(flat, ex + 6);
      const staticsRaw = checkedExtra(flat, ex + 7);

      let cur: usize = 0;
      const typeParams = inflateTypeParamSlice(flat, ic, off, len, cur, tpCount, depth + 1);
      cur += tpCount;
      const extTypes = inflateTypeSlice(flat, ic, off, len, cur, extCount, depth + 1);
      cur += extCount;
      let members: TypeMember[] = [];
      for (let i: usize = 0; i < memCount; i++) {
        members.push(inflateTypeMember(flat, ic, checkedChild(flat, off, len, cur + i), depth + 1));
      }
      cur += memCount;
      let decorators: Expr[] | undefined = undefined;
      if (decRaw !== FLAT_NONE) {
        const dCount = decRaw as usize;
        decorators = inflateExprSlice(flat, ic, off, len, cur, dCount, depth + 1);
        cur += dCount;
      }
      const jsCid = checkedChild(flat, off, len, cur);
      cur += 1;
      const js = jsCid === FLAT_NONE ? undefined : inflateJsName(flat, ic, jsCid, depth + 1);
      const jsSrcCid = checkedChild(flat, off, len, cur);
      cur += 1;
      const jsSource =
        jsSrcCid === FLAT_NONE ? undefined : inflateStmt(flat, ic, jsSrcCid, depth + 1);

      let jsClass: { constructors: Param[][]; statics: TypeMember[] } | undefined =
        undefined;
      if (ctorListRaw !== FLAT_NONE) {
        const ctorCount = ctorListRaw as usize;
        let constructors: Param[][] = [];
        for (let i: usize = 0; i < ctorCount; i++) {
          const pc = checkedExtra(flat, ex + 8 + i) as usize;
          constructors.push(inflateParamSlice(flat, ic, off, len, cur, pc, depth + 1));
          cur += pc;
        }
        const stCount = staticsRaw as usize;
        let statics: TypeMember[] = [];
        for (let i: usize = 0; i < stCount; i++) {
          statics.push(inflateTypeMember(flat, ic, checkedChild(flat, off, len, cur + i), depth + 1));
        }
        jsClass = { constructors, statics };
      }

      let node: Interface = {
        start,
        end,
        id: astId,
        kind: "interface",
        name,
        typeParams,
        extends: extTypes,
        members,
      };
      if (decorators !== undefined) node.decorators = decorators;
      if (js !== undefined) node.js = js;
      if (jsClass !== undefined) node.jsClass = jsClass;
      if (jsSource !== undefined) node.jsSource = jsSource;
      if (doc !== undefined) node.doc = doc;
      return node;
    }
    case NK_STMT_FUNCTION:
      return inflateFuncBody(flat, ic, idx, depth);
    case NK_STMT_CLASS: {
      const c = inflateClassBody(flat, ic, idx, depth);
      return { ...c, kind: "class" };
    }
    default:
      throw new Error(`FlatAst unexpected Stmt node kind ${kind}`);
  }
}

/** @throws {Error} */
function inflatePattern(flat: Ref<FlatAst>, ic: Mut<InflateCtx>, id: FlatNodeId, depth: usize): Pattern {
  const idx = enterNode(flat, ic, id, depth);
  const kind = flat.kinds[idx]!;
  const start = flat.starts[idx]! as usize;
  const end = flat.ends[idx]! as usize;
  const astId = flat.astIds[idx]! as usize;
  const off = flat.childOffsets[idx]! as usize;
  const len = flat.childLens[idx]! as usize;
  const payload = flat.payloads[idx]!;

  switch (kind) {
    case NK_PAT_IDENT:
      return {
        start,
        end,
        id: astId,
        kind: "ident",
        name: checkedStr(flat, payload),
      };
    case NK_PAT_OBJECT: {
      const restCid = checkedChild(flat, off, len, 0);
      let props: PatternProp[] = [];
      for (let i: usize = 1; i < len; i++) {
        props.push(inflatePatternProp(flat, ic, checkedChild(flat, off, len, i), depth + 1));
      }
      return {
        start,
        end,
        id: astId,
        kind: "object",
        props,
        rest: restCid === FLAT_NONE ? undefined : inflatePattern(flat, ic, restCid, depth + 1),
      };
    }
    case NK_PAT_ARRAY: {
      const restCid = checkedChild(flat, off, len, 0);
      let elements: Extract<Pattern, { kind: "array" }>["elements"] = [];
      for (let i: usize = 1; i < len; i++) {
        const cid = checkedChild(flat, off, len, i);
        if (cid === FLAT_NONE) {
          elements.push(undefined);
        } else {
          elements.push(inflatePattern(flat, ic, cid, depth + 1));
        }
      }
      return {
        start,
        end,
        id: astId,
        kind: "array",
        elements,
        rest: restCid === FLAT_NONE ? undefined : inflatePattern(flat, ic, restCid, depth + 1),
      };
    }
    case NK_PAT_DEFAULT:
      return {
        start,
        end,
        id: astId,
        kind: "default",
        target: inflatePattern(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
        value: inflateExpr(flat, ic, checkedChild(flat, off, len, 1), depth + 1),
      };
    case NK_PAT_EXPR:
      return {
        start,
        end,
        id: astId,
        kind: "expr",
        expr: inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
      };
    case NK_PAT_WILDCARD:
      return { start, end, id: astId, kind: "wildcard" };
    case NK_PAT_LITERAL:
      return {
        start,
        end,
        id: astId,
        kind: "literal",
        value: inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
      };
    case NK_PAT_RANGE:
      return {
        start,
        end,
        id: astId,
        kind: "range",
        low: inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
        high: inflateExpr(flat, ic, checkedChild(flat, off, len, 1), depth + 1),
      };
    case NK_PAT_TEMPLATE: {
      const q = readExtraStringList(flat, payload as usize);
      return {
        start,
        end,
        id: astId,
        kind: "template",
        quasis: q.list,
        holes: inflatePatternSlice(flat, ic, off, len, 0, len, depth + 1),
      };
    }
    case NK_PAT_REGEX:
      return {
        start,
        end,
        id: astId,
        kind: "regex",
        value: inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
        holes: inflatePatternTail(flat, ic, off, len, 1, depth + 1),
      };
    case NK_PAT_TYPED:
      return {
        start,
        end,
        id: astId,
        kind: "typed",
        target: inflatePattern(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
        type: inflateTypeNode(flat, ic, checkedChild(flat, off, len, 1), depth + 1),
      };
    case NK_PAT_AT:
      return {
        start,
        end,
        id: astId,
        kind: "at",
        target: inflatePattern(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
        pattern: inflatePattern(flat, ic, checkedChild(flat, off, len, 1), depth + 1),
      };
    case NK_PAT_VARIANT: {
      const hasArgs = (payload & 1) !== 0;
      return {
        start,
        end,
        id: astId,
        kind: "variant",
        name: checkedStr(flat, payload >> 1),
        args: hasArgs ? inflatePatternSlice(flat, ic, off, len, 0, len, depth + 1) : undefined,
      };
    }
    case NK_PAT_OR:
      return {
        start,
        end,
        id: astId,
        kind: "or",
        patterns: inflatePatternSlice(flat, ic, off, len, 0, len, depth + 1),
      };
    default:
      throw new Error(`FlatAst unexpected Pattern node kind ${kind}`);
  }
}

/** @throws {Error} */
function inflateTupleElement(
  flat: Ref<FlatAst>,
  ic: Mut<InflateCtx>,
  id: FlatNodeId,
  depth: usize,
): TupleElement {
  const idx = enterNode(flat, ic, id, depth);
  checkedKind(flat, idx, NK_TUPLE_ELEMENT, "tupleElement");
  const off = flat.childOffsets[idx]! as usize;
  const len = flat.childLens[idx]! as usize;
  const ex = flat.payloads[idx]! as usize;
  const flags = checkedExtra(flat, ex + 1);
  return {
    start: flat.starts[idx]! as usize,
    end: flat.ends[idx]! as usize,
    id: flat.astIds[idx]! as usize,
    name: checkedOptStr(flat, checkedExtra(flat, ex)),
    optional: (flags & 1) !== 0,
    rest: (flags & 2) !== 0,
    type: inflateTypeNode(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
  };
}

/** @throws {Error} */
function inflateTypeMember(flat: Ref<FlatAst>, ic: Mut<InflateCtx>, id: FlatNodeId, depth: usize): TypeMember {
  const idx = enterNode(flat, ic, id, depth);
  const kind = flat.kinds[idx]!;
  const start = flat.starts[idx]! as usize;
  const end = flat.ends[idx]! as usize;
  const astId = flat.astIds[idx]! as usize;
  const off = flat.childOffsets[idx]! as usize;
  const len = flat.childLens[idx]! as usize;
  const payload = flat.payloads[idx]!;

  switch (kind) {
    case NK_TM_PROPERTY: {
      const ex = payload as usize;
      const flags = checkedExtra(flat, ex);
      const nameStr = checkedExtra(flat, ex + 1);
      const doc = checkedOptStr(flat, checkedExtra(flat, ex + 2));
      let cur: usize = 0;
      let name: PropertyName = "";
      if ((flags & 4) !== 0) {
        name = inflateExpr(flat, ic, checkedChild(flat, off, len, cur), depth + 1);
        cur += 1;
      } else {
        name = checkedStr(flat, nameStr);
      }
      const tCid = checkedChild(flat, off, len, cur);
      let node: Extract<TypeMember, { kind: "property" }> = {
        start,
        end,
        id: astId,
        kind: "property",
        name,
        optional: (flags & 1) !== 0,
        readonly: (flags & 2) !== 0,
        type: tCid === FLAT_NONE ? undefined : inflateTypeNode(flat, ic, tCid, depth + 1),
      };
      if (doc !== undefined) node.doc = doc;
      return node;
    }
    case NK_TM_METHOD: {
      const ex = payload as usize;
      const flags = checkedExtra(flat, ex);
      const nameStr = checkedExtra(flat, ex + 1);
      const doc = checkedOptStr(flat, checkedExtra(flat, ex + 2));
      const tpCount = checkedExtra(flat, ex + 3) as usize;
      const pCount = checkedExtra(flat, ex + 4) as usize;
      let cur: usize = 0;
      let name: PropertyName = "";
      if ((flags & 4) !== 0) {
        name = inflateExpr(flat, ic, checkedChild(flat, off, len, cur), depth + 1);
        cur += 1;
      } else {
        name = checkedStr(flat, nameStr);
      }
      const typeParams = inflateTypeParamSlice(flat, ic, off, len, cur, tpCount, depth + 1);
      cur += tpCount;
      const params = inflateParamSlice(flat, ic, off, len, cur, pCount, depth + 1);
      cur += pCount;
      const rCid = checkedChild(flat, off, len, cur);
      const thCid = checkedChild(flat, off, len, cur + 1);
      const throwsType =
        thCid === FLAT_NONE ? undefined : inflateTypeNode(flat, ic, thCid, depth + 1);
      let node: Extract<TypeMember, { kind: "method" }> = {
        start,
        end,
        id: astId,
        kind: "method",
        name,
        optional: (flags & 1) !== 0,
        typeParams,
        params,
        returns: rCid === FLAT_NONE ? undefined : inflateTypeNode(flat, ic, rCid, depth + 1),
      };
      if (throwsType !== undefined) node.throws = throwsType;
      if (doc !== undefined) node.doc = doc;
      if ((flags & 2) !== 0) node.static = true;
      return node;
    }
    case NK_TM_CALL:
    case NK_TM_CONSTRUCT: {
      const ex = payload as usize;
      const tpCount = checkedExtra(flat, ex) as usize;
      const pCount = checkedExtra(flat, ex + 1) as usize;
      let cur: usize = 0;
      const typeParams = inflateTypeParamSlice(flat, ic, off, len, cur, tpCount, depth + 1);
      cur += tpCount;
      const params = inflateParamSlice(flat, ic, off, len, cur, pCount, depth + 1);
      cur += pCount;
      const rCid = checkedChild(flat, off, len, cur);
      const returns =
        rCid === FLAT_NONE ? undefined : inflateTypeNode(flat, ic, rCid, depth + 1);
      if (kind === NK_TM_CALL) {
        return {
          start,
          end,
          id: astId,
          kind: "call",
          typeParams,
          params,
          returns,
        };
      }
      return {
        start,
        end,
        id: astId,
        kind: "construct",
        typeParams,
        params,
        returns,
      };
    }
    case NK_TM_INDEX:
      return {
        start,
        end,
        id: astId,
        kind: "index",
        readonly: payload !== 0,
        params: inflateParamTail(flat, ic, off, len, 1, depth + 1),
        type: inflateTypeNode(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
      };
    case NK_TM_GET:
    case NK_TM_SET: {
      const ex = payload as usize;
      const keyIsExpr = checkedExtra(flat, ex) !== 0;
      const nameStr = checkedExtra(flat, ex + 1);
      const pCount = checkedExtra(flat, ex + 2) as usize;
      let cur: usize = 0;
      let name: PropertyName = "";
      if (keyIsExpr) {
        name = inflateExpr(flat, ic, checkedChild(flat, off, len, cur), depth + 1);
        cur += 1;
      } else {
        name = checkedStr(flat, nameStr);
      }
      const params = inflateParamSlice(flat, ic, off, len, cur, pCount, depth + 1);
      cur += pCount;
      const rCid = checkedChild(flat, off, len, cur);
      const returns =
        rCid === FLAT_NONE ? undefined : inflateTypeNode(flat, ic, rCid, depth + 1);
      if (kind === NK_TM_GET) {
        return {
          start,
          end,
          id: astId,
          kind: "get",
          name,
          params,
          returns,
        };
      }
      return {
        start,
        end,
        id: astId,
        kind: "set",
        name,
        params,
        returns,
      };
    }
    default:
      throw new Error(`FlatAst unexpected TypeMember node kind ${kind}`);
  }
}

/** @throws {Error} */
function inflateObjectProp(flat: Ref<FlatAst>, ic: Mut<InflateCtx>, id: FlatNodeId, depth: usize): ObjectProp {
  const idx = enterNode(flat, ic, id, depth);
  const kind = flat.kinds[idx]!;
  const start = flat.starts[idx]! as usize;
  const end = flat.ends[idx]! as usize;
  const astId = flat.astIds[idx]! as usize;
  const off = flat.childOffsets[idx]! as usize;
  const len = flat.childLens[idx]! as usize;
  const payload = flat.payloads[idx]!;

  switch (kind) {
    case NK_OP_PROPERTY: {
      let cur: usize = 0;
      let key: PropertyName = "";
      if (payload === FLAT_NONE) {
        key = inflateExpr(flat, ic, checkedChild(flat, off, len, cur), depth + 1);
        cur += 1;
      } else {
        key = checkedStr(flat, payload);
      }
      return {
        start,
        end,
        id: astId,
        kind: "property",
        key,
        value: inflateExpr(flat, ic, checkedChild(flat, off, len, cur), depth + 1),
      };
    }
    case NK_OP_SHORTHAND: {
      const dCid = checkedChild(flat, off, len, 0);
      return {
        start,
        end,
        id: astId,
        kind: "shorthand",
        name: checkedStr(flat, payload),
        default: dCid === FLAT_NONE ? undefined : inflateExpr(flat, ic, dCid, depth + 1),
      };
    }
    case NK_OP_SPREAD:
      return {
        start,
        end,
        id: astId,
        kind: "spread",
        value: inflateExpr(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
      };
    case NK_OP_METHOD: {
      const ex = payload as usize;
      const flags = checkedExtra(flat, ex);
      const keyStr = checkedExtra(flat, ex + 1);
      const tpCount = checkedExtra(flat, ex + 2) as usize;
      const pCount = checkedExtra(flat, ex + 3) as usize;
      const bCount = checkedExtra(flat, ex + 4) as usize;
      let cur: usize = 0;
      let key: PropertyName = "";
      if ((flags & 4) !== 0) {
        key = inflateExpr(flat, ic, checkedChild(flat, off, len, cur), depth + 1);
        cur += 1;
      } else {
        key = checkedStr(flat, keyStr);
      }
      const typeParams = inflateTypeParamSlice(flat, ic, off, len, cur, tpCount, depth + 1);
      cur += tpCount;
      const params = inflateParamSlice(flat, ic, off, len, cur, pCount, depth + 1);
      cur += pCount;
      const rtCid = checkedChild(flat, off, len, cur);
      cur += 1;
      return {
        start,
        end,
        id: astId,
        kind: "method",
        key,
        async: (flags & 1) !== 0,
        generator: (flags & 2) !== 0,
        typeParams,
        params,
        returnType:
          rtCid === FLAT_NONE ? undefined : inflateTypeNode(flat, ic, rtCid, depth + 1),
        body: inflateStmtSlice(flat, ic, off, len, cur, bCount, depth + 1),
      };
    }
    case NK_OP_GET:
    case NK_OP_SET: {
      const ex = payload as usize;
      const keyIsExpr = checkedExtra(flat, ex) !== 0;
      const keyStr = checkedExtra(flat, ex + 1);
      const pCount = checkedExtra(flat, ex + 2) as usize;
      const bCount = checkedExtra(flat, ex + 3) as usize;
      let cur: usize = 0;
      let key: PropertyName = "";
      if (keyIsExpr) {
        key = inflateExpr(flat, ic, checkedChild(flat, off, len, cur), depth + 1);
        cur += 1;
      } else {
        key = checkedStr(flat, keyStr);
      }
      const params = inflateParamSlice(flat, ic, off, len, cur, pCount, depth + 1);
      cur += pCount;
      const rtCid = checkedChild(flat, off, len, cur);
      cur += 1;
      const returnType =
        rtCid === FLAT_NONE ? undefined : inflateTypeNode(flat, ic, rtCid, depth + 1);
      const body = inflateStmtSlice(flat, ic, off, len, cur, bCount, depth + 1);
      if (kind === NK_OP_GET) {
        return {
          start,
          end,
          id: astId,
          kind: "get",
          key,
          params,
          returnType,
          body,
        };
      }
      return {
        start,
        end,
        id: astId,
        kind: "set",
        key,
        params,
        returnType,
        body,
      };
    }
    default:
      throw new Error(`FlatAst unexpected ObjectProp node kind ${kind}`);
  }
}

/** @throws {Error} */
function inflateClassMember(flat: Ref<FlatAst>, ic: Mut<InflateCtx>, id: FlatNodeId, depth: usize): ClassMember {
  const idx = enterNode(flat, ic, id, depth);
  const kind = flat.kinds[idx]!;
  const start = flat.starts[idx]! as usize;
  const end = flat.ends[idx]! as usize;
  const astId = flat.astIds[idx]! as usize;
  const off = flat.childOffsets[idx]! as usize;
  const len = flat.childLens[idx]! as usize;
  const ex = flat.payloads[idx]! as usize;

  const doc = checkedOptStr(flat, checkedExtra(flat, ex));
  const decCount = checkedExtra(flat, ex + 1) as usize;
  const marksRaw = checkedExtra(flat, ex + 2);
  let cur: usize = 0;
  const decorators = inflateExprSlice(flat, ic, off, len, cur, decCount, depth + 1);
  cur += decCount;
  let marks: Expr[] | undefined = undefined;
  if (marksRaw !== FLAT_NONE) {
    const mCount = marksRaw as usize;
    marks = inflateExprSlice(flat, ic, off, len, cur, mCount, depth + 1);
    cur += mCount;
  }

  switch (kind) {
    case NK_CM_FIELD: {
      const flags = checkedExtra(flat, ex + 3);
      const nameStr = checkedExtra(flat, ex + 4);
      const modRes = readExtraModifiers(flat, ex + 5);
      let name: PropertyName = "";
      if ((flags & 4) !== 0) {
        name = inflateExpr(flat, ic, checkedChild(flat, off, len, cur), depth + 1);
        cur += 1;
      } else {
        name = checkedStr(flat, nameStr);
      }
      const tCid = checkedChild(flat, off, len, cur);
      const iCid = checkedChild(flat, off, len, cur + 1);
      let node: Extract<ClassMember, { kind: "field" }> = {
        start,
        end,
        id: astId,
        modifiers: modRes.mods,
        decorators,
        kind: "field",
        name,
        optional: (flags & 1) !== 0,
        definite: (flags & 2) !== 0,
        type: tCid === FLAT_NONE ? undefined : inflateTypeNode(flat, ic, tCid, depth + 1),
        init: iCid === FLAT_NONE ? undefined : inflateExpr(flat, ic, iCid, depth + 1),
      };
      if (doc !== undefined) node.doc = doc;
      if (marks !== undefined) node.marks = marks;
      return node;
    }
    case NK_CM_METHOD: {
      const flags = checkedExtra(flat, ex + 3);
      const nameStr = checkedExtra(flat, ex + 4);
      const tpCount = checkedExtra(flat, ex + 5) as usize;
      const pCount = checkedExtra(flat, ex + 6) as usize;
      const bRaw = checkedExtra(flat, ex + 7);
      const modRes = readExtraModifiers(flat, ex + 8);
      const ovRes = readExtraOptStringList(flat, modRes.next);
      let name: PropertyName = "";
      if ((flags & 8) !== 0) {
        name = inflateExpr(flat, ic, checkedChild(flat, off, len, cur), depth + 1);
        cur += 1;
      } else {
        name = checkedStr(flat, nameStr);
      }
      const typeParams = inflateTypeParamSlice(flat, ic, off, len, cur, tpCount, depth + 1);
      cur += tpCount;
      const params = inflateParamSlice(flat, ic, off, len, cur, pCount, depth + 1);
      cur += pCount;
      const rtCid = checkedChild(flat, off, len, cur);
      const thCid = checkedChild(flat, off, len, cur + 1);
      cur += 2;
      const throwsType =
        thCid === FLAT_NONE ? undefined : inflateTypeNode(flat, ic, thCid, depth + 1);
      const body =
        bRaw === FLAT_NONE
          ? undefined
          : inflateStmtSlice(flat, ic, off, len, cur, bRaw as usize, depth + 1);
      let node: Extract<ClassMember, { kind: "method" }> = {
        start,
        end,
        id: astId,
        modifiers: modRes.mods,
        decorators,
        kind: "method",
        name,
        optional: (flags & 1) !== 0,
        generator: (flags & 2) !== 0,
        typeParams,
        params,
        returnType:
          rtCid === FLAT_NONE ? undefined : inflateTypeNode(flat, ic, rtCid, depth + 1),
        body,
      };
      if (throwsType !== undefined) node.throws = throwsType;
      if (ovRes.list !== undefined) node.overloadNames = ovRes.list;
      if ((flags & 4) !== 0) node.signature = true;
      if (doc !== undefined) node.doc = doc;
      if (marks !== undefined) node.marks = marks;
      return node;
    }
    case NK_CM_CONSTRUCTOR: {
      const pCount = checkedExtra(flat, ex + 3) as usize;
      const bRaw = checkedExtra(flat, ex + 4);
      const modRes = readExtraModifiers(flat, ex + 5);
      const params = inflateParamSlice(flat, ic, off, len, cur, pCount, depth + 1);
      cur += pCount;
      const thCid = checkedChild(flat, off, len, cur);
      cur += 1;
      const throwsType =
        thCid === FLAT_NONE ? undefined : inflateTypeNode(flat, ic, thCid, depth + 1);
      const body =
        bRaw === FLAT_NONE
          ? undefined
          : inflateStmtSlice(flat, ic, off, len, cur, bRaw as usize, depth + 1);
      let node: Extract<ClassMember, { kind: "constructor" }> = {
        start,
        end,
        id: astId,
        modifiers: modRes.mods,
        decorators,
        kind: "constructor",
        params,
        body,
      };
      if (throwsType !== undefined) node.throws = throwsType;
      if (doc !== undefined) node.doc = doc;
      if (marks !== undefined) node.marks = marks;
      return node;
    }
    case NK_CM_GET:
    case NK_CM_SET: {
      const keyIsExpr = checkedExtra(flat, ex + 3) !== 0;
      const nameStr = checkedExtra(flat, ex + 4);
      const pCount = checkedExtra(flat, ex + 5) as usize;
      const bRaw = checkedExtra(flat, ex + 6);
      const modRes = readExtraModifiers(flat, ex + 7);
      let name: PropertyName = "";
      if (keyIsExpr) {
        name = inflateExpr(flat, ic, checkedChild(flat, off, len, cur), depth + 1);
        cur += 1;
      } else {
        name = checkedStr(flat, nameStr);
      }
      const params = inflateParamSlice(flat, ic, off, len, cur, pCount, depth + 1);
      cur += pCount;
      const rtCid = checkedChild(flat, off, len, cur);
      const thCid = checkedChild(flat, off, len, cur + 1);
      cur += 2;
      const throwsType =
        thCid === FLAT_NONE ? undefined : inflateTypeNode(flat, ic, thCid, depth + 1);
      const body =
        bRaw === FLAT_NONE
          ? undefined
          : inflateStmtSlice(flat, ic, off, len, cur, bRaw as usize, depth + 1);
      const returnType =
        rtCid === FLAT_NONE ? undefined : inflateTypeNode(flat, ic, rtCid, depth + 1);
      let node: Extract<ClassMember, { kind: "get" | "set" }> =
        kind === NK_CM_GET
          ? {
              start,
              end,
              id: astId,
              modifiers: modRes.mods,
              decorators,
              kind: "get",
              name,
              params,
              returnType,
              body,
            }
          : {
              start,
              end,
              id: astId,
              modifiers: modRes.mods,
              decorators,
              kind: "set",
              name,
              params,
              returnType,
              body,
            };
      if (throwsType !== undefined) node.throws = throwsType;
      if (doc !== undefined) node.doc = doc;
      if (marks !== undefined) node.marks = marks;
      return node;
    }
    case NK_CM_INDEX: {
      const pCount = checkedExtra(flat, ex + 3) as usize;
      const modRes = readExtraModifiers(flat, ex + 4);
      const params = inflateParamSlice(flat, ic, off, len, cur, pCount, depth + 1);
      cur += pCount;
      const type = inflateTypeNode(flat, ic, checkedChild(flat, off, len, cur), depth + 1);
      let node: Extract<ClassMember, { kind: "index" }> = {
        start,
        end,
        id: astId,
        modifiers: modRes.mods,
        decorators,
        kind: "index",
        params,
        type,
      };
      if (doc !== undefined) node.doc = doc;
      if (marks !== undefined) node.marks = marks;
      return node;
    }
    case NK_CM_STATIC_BLOCK: {
      const bCount = checkedExtra(flat, ex + 3) as usize;
      const modRes = readExtraModifiers(flat, ex + 4);
      let node: Extract<ClassMember, { kind: "staticBlock" }> = {
        start,
        end,
        id: astId,
        modifiers: modRes.mods,
        decorators,
        kind: "staticBlock",
        body: inflateStmtSlice(flat, ic, off, len, cur, bCount, depth + 1),
      };
      if (doc !== undefined) node.doc = doc;
      if (marks !== undefined) node.marks = marks;
      return node;
    }
    default:
      throw new Error(`FlatAst unexpected ClassMember node kind ${kind}`);
  }
}

/** @throws {Error} */
function inflateParam(flat: Ref<FlatAst>, ic: Mut<InflateCtx>, id: FlatNodeId, depth: usize): Param {
  const idx = enterNode(flat, ic, id, depth);
  checkedKind(flat, idx, NK_PARAM, "param");
  const len = flat.childLens[idx]! as usize;
  const off = flat.childOffsets[idx]! as usize;
  const ex = flat.payloads[idx]! as usize;
  const flags = checkedExtra(flat, ex);
  const decCount = checkedExtra(flat, ex + 1) as usize;
  const modRes = readExtraModifiers(flat, ex + 2);
  const tCid = checkedChild(flat, off, len, 1);
  const dCid = checkedChild(flat, off, len, 2);
  return {
    start: flat.starts[idx]! as usize,
    end: flat.ends[idx]! as usize,
    id: flat.astIds[idx]! as usize,
    pattern: inflatePattern(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
    type: tCid === FLAT_NONE ? undefined : inflateTypeNode(flat, ic, tCid, depth + 1),
    optional: (flags & 1) !== 0,
    rest: (flags & 2) !== 0,
    default: dCid === FLAT_NONE ? undefined : inflateExpr(flat, ic, dCid, depth + 1),
    modifiers: modRes.mods,
    decorators: inflateExprSlice(flat, ic, off, len, 3, decCount, depth + 1),
    comptime: (flags & 4) !== 0,
  };
}

/** @throws {Error} */
function inflateMatchArm(flat: Ref<FlatAst>, ic: Mut<InflateCtx>, id: FlatNodeId, depth: usize): MatchArm {
  const idx = enterNode(flat, ic, id, depth);
  checkedKind(flat, idx, NK_MATCH_ARM, "matchArm");
  const len = flat.childLens[idx]! as usize;
  const off = flat.childOffsets[idx]! as usize;
  const isBlock = flat.payloads[idx]! !== 0;
  const gCid = checkedChild(flat, off, len, 1);
  const bCid = checkedChild(flat, off, len, 2);
  let body: Expr | Extract<Stmt, { kind: "block" }>;
  if (isBlock) {
    const bIdx = enterNode(flat, ic, bCid, depth + 1);
    checkedKind(flat, bIdx, NK_STMT_BLOCK, "block");
    const bOff = flat.childOffsets[bIdx]! as usize;
    const bLen = flat.childLens[bIdx]! as usize;
    body = {
      start: flat.starts[bIdx]! as usize,
      end: flat.ends[bIdx]! as usize,
      id: flat.astIds[bIdx]! as usize,
      kind: "block",
      body: inflateStmtSlice(flat, ic, bOff, bLen, 0, bLen, depth + 2),
    };
  } else {
    body = inflateExpr(flat, ic, bCid, depth + 1);
  }
  return {
    start: flat.starts[idx]! as usize,
    end: flat.ends[idx]! as usize,
    id: flat.astIds[idx]! as usize,
    pattern: inflatePattern(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
    guard: gCid === FLAT_NONE ? undefined : inflateExpr(flat, ic, gCid, depth + 1),
    body,
  };
}

/** @throws {Error} */
function inflatePatternProp(flat: Ref<FlatAst>, ic: Mut<InflateCtx>, id: FlatNodeId, depth: usize): PatternProp {
  const idx = enterNode(flat, ic, id, depth);
  checkedKind(flat, idx, NK_PATTERN_PROP, "patternProp");
  const len = flat.childLens[idx]! as usize;
  const off = flat.childOffsets[idx]! as usize;
  const payload = flat.payloads[idx]!;
  let cur: usize = 0;
  let key: PropertyName = "";
  if (payload === FLAT_NONE) {
    key = inflateExpr(flat, ic, checkedChild(flat, off, len, cur), depth + 1);
    cur += 1;
  } else {
    key = checkedStr(flat, payload);
  }
  return {
    start: flat.starts[idx]! as usize,
    end: flat.ends[idx]! as usize,
    id: flat.astIds[idx]! as usize,
    key,
    value: inflatePattern(flat, ic, checkedChild(flat, off, len, cur), depth + 1),
  };
}

/** @throws {Error} */
function inflateSpecifier(flat: Ref<FlatAst>, ic: Mut<InflateCtx>, id: FlatNodeId, depth: usize): Specifier {
  const idx = enterNode(flat, ic, id, depth);
  checkedKind(flat, idx, NK_SPECIFIER, "specifier");
  const ex = flat.payloads[idx]! as usize;
  return {
    start: flat.starts[idx]! as usize,
    end: flat.ends[idx]! as usize,
    id: flat.astIds[idx]! as usize,
    name: checkedStr(flat, checkedExtra(flat, ex)),
    alias: checkedOptStr(flat, checkedExtra(flat, ex + 1)),
    typeOnly: checkedExtra(flat, ex + 2) !== 0,
  };
}

/** @throws {Error} */
function inflateEnumMember(flat: Ref<FlatAst>, ic: Mut<InflateCtx>, id: FlatNodeId, depth: usize): EnumMember {
  const idx = enterNode(flat, ic, id, depth);
  checkedKind(flat, idx, NK_ENUM_MEMBER, "enumMember");
  const off = flat.childOffsets[idx]! as usize;
  const len = flat.childLens[idx]! as usize;
  const ex = flat.payloads[idx]! as usize;
  const name = checkedStr(flat, checkedExtra(flat, ex));
  const hasPayload = checkedExtra(flat, ex + 1) !== 0;
  const doc = checkedOptStr(flat, checkedExtra(flat, ex + 2));
  const iCid = checkedChild(flat, off, len, 0);
  let node: EnumMember = {
    start: flat.starts[idx]! as usize,
    end: flat.ends[idx]! as usize,
    id: flat.astIds[idx]! as usize,
    name,
    init: iCid === FLAT_NONE ? undefined : inflateExpr(flat, ic, iCid, depth + 1),
    payload: hasPayload ? inflateTypeTail(flat, ic, off, len, 1, depth + 1) : undefined,
  };
  if (doc !== undefined) node.doc = doc;
  return node;
}

/** @throws {Error} */
function inflateSwitchCase(flat: Ref<FlatAst>, ic: Mut<InflateCtx>, id: FlatNodeId, depth: usize): SwitchCase {
  const idx = enterNode(flat, ic, id, depth);
  checkedKind(flat, idx, NK_SWITCH_CASE, "switchCase");
  const off = flat.childOffsets[idx]! as usize;
  const len = flat.childLens[idx]! as usize;
  const tCid = checkedChild(flat, off, len, 0);
  return {
    start: flat.starts[idx]! as usize,
    end: flat.ends[idx]! as usize,
    id: flat.astIds[idx]! as usize,
    test: tCid === FLAT_NONE ? undefined : inflateExpr(flat, ic, tCid, depth + 1),
    body: inflateStmtTail(flat, ic, off, len, 1, depth + 1),
  };
}

/** @throws {Error} */
function inflateDeclarator(flat: Ref<FlatAst>, ic: Mut<InflateCtx>, id: FlatNodeId, depth: usize): Declarator {
  const idx = enterNode(flat, ic, id, depth);
  checkedKind(flat, idx, NK_DECLARATOR, "declarator");
  const len = flat.childLens[idx]! as usize;
  const off = flat.childOffsets[idx]! as usize;
  const tCid = checkedChild(flat, off, len, 1);
  const iCid = checkedChild(flat, off, len, 2);
  return {
    start: flat.starts[idx]! as usize,
    end: flat.ends[idx]! as usize,
    id: flat.astIds[idx]! as usize,
    target: inflatePattern(flat, ic, checkedChild(flat, off, len, 0), depth + 1),
    type: tCid === FLAT_NONE ? undefined : inflateTypeNode(flat, ic, tCid, depth + 1),
    init: iCid === FLAT_NONE ? undefined : inflateExpr(flat, ic, iCid, depth + 1),
  };
}

/** @throws {Error} */
function inflateTypeParam(flat: Ref<FlatAst>, ic: Mut<InflateCtx>, id: FlatNodeId, depth: usize): TypeParam {
  const idx = enterNode(flat, ic, id, depth);
  checkedKind(flat, idx, NK_TYPE_PARAM, "typeParam");
  const len = flat.childLens[idx]! as usize;
  const off = flat.childOffsets[idx]! as usize;
  const ex = flat.payloads[idx]! as usize;
  const name = checkedStr(flat, checkedExtra(flat, ex));
  const mLen = checkedExtra(flat, ex + 1) as usize;
  let modifiers: ("const" | "in" | "out")[] = [];
  for (let i: usize = 0; i < mLen; i++) {
    modifiers.push(decodeTypeParamMod(checkedExtra(flat, ex + 2 + i)));
  }
  const cCid = checkedChild(flat, off, len, 0);
  const dCid = checkedChild(flat, off, len, 1);
  return {
    start: flat.starts[idx]! as usize,
    end: flat.ends[idx]! as usize,
    id: flat.astIds[idx]! as usize,
    name,
    constraint: cCid === FLAT_NONE ? undefined : inflateTypeNode(flat, ic, cCid, depth + 1),
    default: dCid === FLAT_NONE ? undefined : inflateTypeNode(flat, ic, dCid, depth + 1),
    modifiers,
  };
}

/** @throws {Error} */
function inflateJsName(flat: Ref<FlatAst>, ic: Mut<InflateCtx>, id: FlatNodeId, depth: usize): JsName {
  const idx = enterNode(flat, ic, id, depth);
  checkedKind(flat, idx, NK_JS_NAME, "jsName");
  const off = flat.childOffsets[idx]! as usize;
  const len = flat.childLens[idx]! as usize;
  const ex = flat.payloads[idx]! as usize;
  const flags = checkedExtra(flat, ex + 3);
  const declared = checkedOptStr(flat, checkedExtra(flat, ex + 4));
  let node: JsName = {
    module: checkedStr(flat, checkedExtra(flat, ex)),
    package: checkedExtra(flat, ex + 1) as usize,
    name: checkedStr(flat, checkedExtra(flat, ex + 2)),
  };
  if ((flags & 1) !== 0) node.const = true;
  if ((flags & 2) !== 0) {
    let overloads: Func[] = [];
    for (let i: usize = 0; i < len; i++) {
      const oIdx = enterNode(flat, ic, checkedChild(flat, off, len, i), depth + 1);
      checkedKind(flat, oIdx, NK_STMT_FUNCTION, "function");
      overloads.push(inflateFuncBody(flat, ic, oIdx, depth + 1));
    }
    node.overloads = overloads;
  }
  if (declared !== undefined) node.declared = declared;
  return node;
}

// ============================================================================
// Direct Flat-Array Read Accessors and Footprint Statistics
// ============================================================================

export function kindOf(flat: Ref<FlatAst>, id: FlatNodeId): u8 {
  return flat.kinds[id as usize]!;
}

export function spanOf(flat: Ref<FlatAst>, id: FlatNodeId): FlatSpan {
  const idx = id as usize;
  return { start: flat.starts[idx]!, end: flat.ends[idx]! };
}

export function astIdOf(flat: Ref<FlatAst>, id: FlatNodeId): u32 {
  return flat.astIds[id as usize]!;
}

export function childRangeOf(flat: Ref<FlatAst>, id: FlatNodeId): ChildRange {
  const idx = id as usize;
  return { offset: flat.childOffsets[idx]!, len: flat.childLens[idx]! };
}

// Returns all present child node IDs of `id` in child order (omitting FLAT_NONE holes).
export function childrenOf(flat: Ref<FlatAst>, id: FlatNodeId): FlatNodeId[] {
  const idx = id as usize;
  const off = flat.childOffsets[idx]! as usize;
  const len = flat.childLens[idx]! as usize;
  let out: FlatNodeId[] = [];
  for (let i: usize = 0; i < len; i++) {
    const cid = flat.children[off + i]!;
    if (cid !== FLAT_NONE) out.push(cid);
  }
  return out;
}

// Iterative pre-order walk over the flat AST starting at `flat.root`.
// Returning `false` from `visit` skips the current node's descendants.
// Rejects cycles, shared DAG children, out-of-bounds references, and excessive depth.
/** @throws {Error} */
export function walkFlatAst(
  flat: Ref<FlatAst>,
  visit: (id: FlatNodeId, kind: u8, depth: usize) => boolean,
): void {
  checkParallelArrays(flat);
  const n = flat.kinds.length;
  if (n === 0) return;
  if ((flat.root as usize) >= n) {
    throw new Error("FlatAst root id is out of bounds");
  }
  let visited: boolean[] = [];
  for (let i: usize = 0; i < n; i++) visited.push(false);
  visited[flat.root as usize] = true;

  let stackIds: FlatNodeId[] = [flat.root];
  let stackDepths: usize[] = [0];
  while (stackIds.length > 0) {
    const id = stackIds.pop()!;
    const depth = stackDepths.pop()!;
    if (depth > MAX_FLAT_DEPTH) {
      throw new Error(`FlatAst walk exceeded maximum depth ${MAX_FLAT_DEPTH}`);
    }
    const idx = id as usize;
    const kind = flat.kinds[idx]!;
    if (!visit(id, kind, depth)) continue;
    const off = flat.childOffsets[idx]! as usize;
    const len = flat.childLens[idx]! as usize;
    if (off > flat.children.length || len > flat.children.length - off) {
      throw new Error(`FlatAst node ${id} has out-of-bounds child range`);
    }
    // Validate children and push in reverse order so the stack pops left-to-right.
    for (let i: usize = len; i > 0; i--) {
      const cid = flat.children[off + i - 1]!;
      if (cid !== FLAT_NONE) {
        if ((cid as usize) >= n) {
          throw new Error(`FlatAst child id ${cid} is out of bounds`);
        }
        if (visited[cid as usize]!) {
          throw new Error(`FlatAst contains cycle or shared DAG node ${cid}`);
        }
        visited[cid as usize] = true;
        stackIds.push(cid);
        stackDepths.push(depth + 1);
      }
    }
  }
}

export function flatAstStats(flat: Ref<FlatAst>): FlatAstStats {
  const nodeCount = flat.kinds.length;
  const childPoolLen = flat.children.length;
  const extraPoolLen = flat.extra.length;
  const stringCount = flat.strings.length;
  const intCount = flat.ints.length;
  const bigintCount = flat.bigints.length;
  const floatCount = flat.floats.length;

  // Per-node parallel arrays: u8 kind (1) + 6 * u32 (24) = 25 bytes/node.
  let flatBytes: usize =
    nodeCount * 25 +
    childPoolLen * 4 +
    extraPoolLen * 4 +
    intCount * 8 +
    floatCount * 8;

  for (let i: usize = 0; i < stringCount; i++) {
    // 16-byte string header + UTF-8 byte length.
    flatBytes += 16 + flat.strings[i]!.length;
  }
  for (let i: usize = 0; i < bigintCount; i++) {
    flatBytes += 16 + flat.bigints[i]!.length;
  }

  const estimatedHeapBytes = nodeCount * HEAP_BYTES_PER_NODE;
  const bytesPerNode =
    nodeCount > 0 ? (flatBytes as f64) / (nodeCount as f64) : 0.0;
  const savingsRatio =
    estimatedHeapBytes > 0
      ? 1.0 - (flatBytes as f64) / (estimatedHeapBytes as f64)
      : 0.0;

  return {
    nodeCount,
    childPoolLen,
    extraPoolLen,
    stringCount,
    intCount,
    bigintCount,
    floatCount,
    flatBytes,
    estimatedHeapBytes,
    bytesPerNode,
    savingsRatio,
  };
}

// ============================================================================
// Compact Binary Serialization / Deserialization
// ============================================================================

const FLAT_MAGIC_0: u8 = 0x46; // 'F'
const FLAT_MAGIC_1: u8 = 0x41; // 'A'
const FLAT_MAGIC_2: u8 = 0x53; // 'S'
const FLAT_MAGIC_3: u8 = 0x54; // 'T'
const FLAT_VERSION: u32 = 1;
const FLAT_HEADER_BYTES: usize = 44; // 4 magic + 10 * u32

function writeU32LE(out: Mut<u8[]>, v: u32): void {
  out.push((v & 0xff) as u8);
  out.push(((v >> 8) & 0xff) as u8);
  out.push(((v >> 16) & 0xff) as u8);
  out.push(((v >> 24) & 0xff) as u8);
}

function writeI64LE(out: Mut<u8[]>, v: i64): void {
  let x = v;
  for (let i: usize = 0; i < 8; i++) {
    out.push((x & 0xff) as u8);
    x = x >> 8;
  }
}

function writeF64LE(out: Mut<u8[]>, v: f64): void {
  let view = new DataView(new ArrayBuffer(8));
  view.setFloat64(0, v, true);
  for (let i: usize = 0; i < 8; i++) {
    out.push(view.getUint8(i as i64) as u8);
  }
}

function writeU32Array(out: Mut<u8[]>, xs: Ref<u32[]>): void {
  for (let i: usize = 0; i < xs.length; i++) {
    writeU32LE(out, xs[i]!);
  }
}

function writeStringArray(out: Mut<u8[]>, xs: Ref<string[]>): void {
  const enc = new TextEncoder();
  for (let i: usize = 0; i < xs.length; i++) {
    const encoded = enc.encode(xs[i]!);
    writeU32LE(out, encoded.length as u32);
    for (let j: usize = 0; j < encoded.length; j++) {
      out.push(encoded[j]!);
    }
  }
}

export function encodeFlatAst(flat: Ref<FlatAst>): u8[] {
  let out: u8[] = [];
  out.push(FLAT_MAGIC_0);
  out.push(FLAT_MAGIC_1);
  out.push(FLAT_MAGIC_2);
  out.push(FLAT_MAGIC_3);
  writeU32LE(out, FLAT_VERSION);
  writeU32LE(out, 0); // reserved flags
  writeU32LE(out, flat.root);
  writeU32LE(out, flat.kinds.length as u32);
  writeU32LE(out, flat.children.length as u32);
  writeU32LE(out, flat.extra.length as u32);
  writeU32LE(out, flat.strings.length as u32);
  writeU32LE(out, flat.ints.length as u32);
  writeU32LE(out, flat.bigints.length as u32);
  writeU32LE(out, flat.floats.length as u32);

  for (let i: usize = 0; i < flat.kinds.length; i++) {
    out.push(flat.kinds[i]!);
  }
  writeU32Array(out, flat.starts);
  writeU32Array(out, flat.ends);
  writeU32Array(out, flat.astIds);
  writeU32Array(out, flat.childOffsets);
  writeU32Array(out, flat.childLens);
  writeU32Array(out, flat.payloads);
  writeU32Array(out, flat.children);
  writeU32Array(out, flat.extra);
  writeStringArray(out, flat.strings);
  for (let i: usize = 0; i < flat.ints.length; i++) {
    writeI64LE(out, flat.ints[i]!);
  }
  writeStringArray(out, flat.bigints);
  for (let i: usize = 0; i < flat.floats.length; i++) {
    writeF64LE(out, flat.floats[i]!);
  }
  return out;
}

class BinaryReader {
  pos: usize = 0;
}

/** @throws {Error} */
function ensureRoom(
  bytes: Ref<u8[]>,
  r: Ref<BinaryReader>,
  need: usize,
  what: string,
): void {
  if (need > bytes.length || r.pos > bytes.length - need) {
    throw new Error(`FlatAst binary truncated while reading ${what}`);
  }
}

/** @throws {Error} */
function readU32LE(
  bytes: Ref<u8[]>,
  r: Mut<BinaryReader>,
  what: string,
): u32 {
  ensureRoom(bytes, r, 4, what);
  const p = r.pos;
  const v: u32 =
    (bytes[p]! as u32) |
    ((bytes[p + 1]! as u32) << 8) |
    ((bytes[p + 2]! as u32) << 16) |
    ((bytes[p + 3]! as u32) << 24);
  r.pos = p + 4;
  return v;
}

/** @throws {Error} */
function readI64LE(
  bytes: Ref<u8[]>,
  r: Mut<BinaryReader>,
  what: string,
): i64 {
  ensureRoom(bytes, r, 8, what);
  const p = r.pos;
  let v: i64 = 0;
  for (let i: usize = 0; i < 8; i++) {
    v = v | ((bytes[p + i]! as i64) << ((i * 8) as i64));
  }
  r.pos = p + 8;
  return v;
}

/** @throws {Error} */
function readF64LE(
  bytes: Ref<u8[]>,
  r: Mut<BinaryReader>,
  what: string,
): f64 {
  ensureRoom(bytes, r, 8, what);
  let view = new DataView(new ArrayBuffer(8));
  const p = r.pos;
  for (let i: usize = 0; i < 8; i++) {
    view.setUint8(i as i64, bytes[p + i]!);
  }
  r.pos = p + 8;
  return view.getFloat64(0, true);
}

/** @throws {Error} */
function readU32Array(
  bytes: Ref<u8[]>,
  r: Mut<BinaryReader>,
  count: usize,
  what: string,
): u32[] {
  if (count > bytes.length / 4) {
    throw new Error(`FlatAst binary count overflow for ${what}`);
  }
  ensureRoom(bytes, r, count * 4, what);
  let out: u32[] = [];
  for (let i: usize = 0; i < count; i++) {
    out.push(readU32LE(bytes, r, what));
  }
  return out;
}

/** @throws {Error} */
function readStringArray(
  bytes: Ref<u8[]>,
  r: Mut<BinaryReader>,
  count: usize,
  what: string,
): string[] {
  if (count > bytes.length / 4) {
    throw new Error(`FlatAst binary string count overflow for ${what}`);
  }
  const dec = new TextDecoder("utf-8", { fatal: true });
  let out: string[] = [];
  for (let i: usize = 0; i < count; i++) {
    const byteLen = readU32LE(bytes, r, what) as usize;
    ensureRoom(bytes, r, byteLen, what);
    let slice: u8[] = [];
    const p = r.pos;
    for (let j: usize = 0; j < byteLen; j++) {
      slice.push(bytes[p + j]!);
    }
    r.pos = p + byteLen;
    try {
      out.push(dec.decode(slice));
    } catch (_e) {
      throw new Error(`FlatAst binary contains invalid UTF-8 in ${what}`);
    }
  }
  return out;
}

/** @throws {Error} */
export function decodeFlatAst(bytes: Ref<u8[]>): FlatAst {
  if (bytes.length < FLAT_HEADER_BYTES) {
    throw new Error("FlatAst binary is shorter than the 44-byte header");
  }
  if (
    bytes[0]! !== FLAT_MAGIC_0 ||
    bytes[1]! !== FLAT_MAGIC_1 ||
    bytes[2]! !== FLAT_MAGIC_2 ||
    bytes[3]! !== FLAT_MAGIC_3
  ) {
    throw new Error("FlatAst binary has invalid magic header");
  }
  let r = new BinaryReader();
  r.pos = 4;
  const version = readU32LE(bytes, r, "version");
  if (version !== FLAT_VERSION) {
    throw new Error(`FlatAst binary unsupported version ${version}`);
  }
  const flags = readU32LE(bytes, r, "flags");
  if (flags !== 0) {
    throw new Error(`FlatAst binary unsupported flags ${flags}`);
  }
  const root = readU32LE(bytes, r, "root");
  const nodeCount = readU32LE(bytes, r, "nodeCount") as usize;
  const childrenLen = readU32LE(bytes, r, "childrenLen") as usize;
  const extraLen = readU32LE(bytes, r, "extraLen") as usize;
  const stringCount = readU32LE(bytes, r, "stringCount") as usize;
  const intCount = readU32LE(bytes, r, "intCount") as usize;
  const bigintCount = readU32LE(bytes, r, "bigintCount") as usize;
  const floatCount = readU32LE(bytes, r, "floatCount") as usize;

  if (nodeCount === 0) {
    if (root !== 0 || childrenLen !== 0) {
      throw new Error("FlatAst empty binary must have root=0 and childrenLen=0");
    }
  } else if ((root as usize) >= nodeCount) {
    throw new Error("FlatAst binary root id is out of bounds");
  }

  // Each node requires at least 25 bytes (1 kind + 6 u32 fields).
  if (nodeCount > (bytes.length - r.pos) / 25) {
    throw new Error("FlatAst binary nodeCount exceeds remaining payload size");
  }

  ensureRoom(bytes, r, nodeCount, "kinds");
  let flat = new FlatAst();
  flat.root = root;
  for (let i: usize = 0; i < nodeCount; i++) {
    const k = bytes[r.pos + i]!;
    if (k > NK_MAX) {
      throw new Error(`FlatAst binary contains invalid node kind ${k}`);
    }
    flat.kinds.push(k);
  }
  r.pos += nodeCount;

  flat.starts = readU32Array(bytes, r, nodeCount, "starts");
  flat.ends = readU32Array(bytes, r, nodeCount, "ends");
  flat.astIds = readU32Array(bytes, r, nodeCount, "astIds");
  flat.childOffsets = readU32Array(bytes, r, nodeCount, "childOffsets");
  flat.childLens = readU32Array(bytes, r, nodeCount, "childLens");
  flat.payloads = readU32Array(bytes, r, nodeCount, "payloads");
  flat.children = readU32Array(bytes, r, childrenLen, "children");
  flat.extra = readU32Array(bytes, r, extraLen, "extra");
  flat.strings = readStringArray(bytes, r, stringCount, "strings");

  if (intCount > bytes.length / 8) {
    throw new Error("FlatAst binary int count overflow");
  }
  ensureRoom(bytes, r, intCount * 8, "ints");
  for (let i: usize = 0; i < intCount; i++) {
    flat.ints.push(readI64LE(bytes, r, "ints"));
  }

  flat.bigints = readStringArray(bytes, r, bigintCount, "bigints");

  if (floatCount > bytes.length / 8) {
    throw new Error("FlatAst binary float count overflow");
  }
  ensureRoom(bytes, r, floatCount * 8, "floats");
  for (let i: usize = 0; i < floatCount; i++) {
    flat.floats.push(readF64LE(bytes, r, "floats"));
  }

  if (r.pos !== bytes.length) {
    throw new Error("FlatAst binary has unexpected trailing bytes");
  }

  // Structural integrity checks: child ranges, child node references, and strict
  // O(N) tree check rejecting cycles, root re-entry, and shared DAG children.
  let seen: boolean[] = [];
  for (let i: usize = 0; i < nodeCount; i++) seen.push(false);
  if (nodeCount > 0) {
    seen[root as usize] = true;
  }
  for (let i: usize = 0; i < nodeCount; i++) {
    const cOff = flat.childOffsets[i]! as usize;
    const cLen = flat.childLens[i]! as usize;
    if (cOff > childrenLen || cLen > childrenLen - cOff) {
      throw new Error("FlatAst binary has out-of-bounds child range");
    }
    for (let j: usize = 0; j < cLen; j++) {
      const cid = flat.children[cOff + j]!;
      if (cid === FLAT_NONE) continue;
      if ((cid as usize) >= nodeCount) {
        throw new Error("FlatAst binary has out-of-bounds child node id");
      }
      if (seen[cid as usize]!) {
        throw new Error("FlatAst binary contains cycle, root re-entry, or shared DAG child");
      }
      seen[cid as usize] = true;
    }
  }
  for (let i: usize = 0; i < childrenLen; i++) {
    const cid = flat.children[i]!;
    if (cid !== FLAT_NONE && (cid as usize) >= nodeCount) {
      throw new Error("FlatAst binary has out-of-bounds child node id");
    }
  }

  return flat;
}
