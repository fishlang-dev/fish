import { catalogued, type CompileError } from "./diag.fsh";
import { expression, leftHandSide, sequence } from "./expressions.fsh";
import { isToken, type Token } from "./lexer.fsh";
import {
  accessorOf,
  alignExpr,
  soaExpr,
  block,
  decorated,
  documentedArrow,
  NEST_BODY,
  documentedThrows,
  hintOf,
  isHintMark,
  isInitMark,
  isMark,
  isModifier,
  isThreadLocalMark,
  isWeakMark,
  modifierOf,
  endStatement,
  func,
  budgetExpr,
  contractExpr,
  contractMarkKind,
  invariantExpr,
  kernelExpr,
  signalSafeExpr,
  noAllocExpr,
  splitMarks,
  statement,
  type ClassMember,
  type ClassNode,
  type Cursor,
  type EnumMember,
  type Expr,
  type Modifier,
  type PropertyName,
  type Specifier,
  type Stmt,
  type TypeNode,
  type TypeParam,
} from "./parser.fsh";
import {
  annotation,
  parameters,
  propertyName,
  returnAnnotation,
  throwsClause,
  type,
  typeParameters,
  typeReference,
} from "./types.fsh";
import { nextId } from "./ids.fsh";

// Declarations beyond functions, aliases and interfaces: classes with their members,
// modifiers and decorators; enums; namespaces; and ambient `declare` forms.

// The declaration starting at the cursor, if its keyword is one of these, or undefined.
// Each keyword but `enum` is contextual, so it only counts with what follows on its line.
/** @throws {CompileError} */
export function atDeclarationKeyword(c: Mut<Cursor>): Stmt | undefined {
  const start = c.peek().start;
  const next = c.token(1);
  const sameLine = !next.newlineBefore;
  if (c.at("enum") || (c.at("const") && isToken(next, "enum")))
    return enumDeclaration(c);
  // `import(` and `import.meta` start expressions.
  if (c.at("import") && !isToken(next, "(") && !isToken(next, "."))
    return importDeclaration(c);
  if (
    (c.at("namespace") || c.at("module")) &&
    sameLine &&
    (next.kind === "ident" || (c.at("module") && next.kind === "string"))
  ) {
    return namespaceDeclaration(c);
  }
  // Inside `declare module "m" { }`, `global { }` augments the global scope without `declare`.
  if (c.at("global") && isToken(next, "{") && sameLine)
    return namespaceDeclaration(c);
  if (
    c.at("declare") &&
    sameLine &&
    DECLARABLE.includes(next.text) &&
    next.kind === "ident"
  ) {
    c.next();
    const body = c.at("global") ? namespaceDeclaration(c) : statement(c);
    const bodyEnd: usize = body.end;
    return { id: nextId(c.ids), kind: "declare", body, start, end: bodyEnd };
  }
  return undefined;
}

const DECLARABLE = [
  "var",
  "let",
  "const",
  "function",
  "async",
  "class",
  "abstract",
  "enum",
  "namespace",
  "module",
  "global",
  "interface",
  "type",
];

/** @throws {CompileError} */
function enumDeclaration(c: Mut<Cursor>): Stmt {
  const start = c.peek().start;
  const isConst = c.eat("const");
  c.expect("enum");
  const name = c.ident().text;
  const typeParams: TypeParam[] = c.at("<") ? typeParameters(c) : [];
  c.expect("{");
  // A member may hold values, `Circle(f64)`, rather than be one.
  const members = c.list((c): EnumMember => {
    const jsdoc = c.doc();
    const t = c.next();
    if (t.kind !== "ident" && t.kind !== "string")
      throw c.error("parser.memberName", [], t);
    const payload = c.eat("(") ? c.list((c) => type(c), ")") : undefined;
    const init = c.eat("=") ? expression(c) : undefined;
    return {
      id: nextId(c.ids),
      name: t.text,
      init,
      payload,
      start: t.start,
      end: c.end(),
      doc: jsdoc,
    };
  }, "}");
  return {
    id: nextId(c.ids),
    kind: "enum",
    name,
    const: isConst,
    typeParams,
    members,
    start,
    end: c.end(),
  };
}

// `namespace A.B { }`, `module A { }`, `module "m" { }`, `declare module "m";`, `global { }`.
/** @throws {CompileError} */
function namespaceDeclaration(c: Mut<Cursor>): Stmt {
  const start = c.peek().start;
  const global = c.eat("global");
  if (!global) c.next();
  const quoted = !global && c.peek().kind === "string";
  let name = global ? "global" : quoted ? c.next().text : c.ident().text;
  while (!quoted && !global && c.eat(".")) name += "." + c.ident().text;
  if (c.at("{"))
    return {
      id: nextId(c.ids),
      kind: "namespace",
      name,
      quoted,
      global,
      body: block(c),
      start,
      end: c.end(),
    };
  endStatement(c);
  return {
    id: nextId(c.ids),
    kind: "namespace",
    name,
    quoted,
    global,
    body: undefined,
    start,
    end: c.end(),
  };
}

/** @throws {CompileError} */
export function atClass(c: Mut<Cursor>): boolean {
  return (
    c.at("class") ||
    (c.at("abstract") &&
      isToken(c.peek(1), "class") &&
      !c.peek(1).newlineBefore)
  );
}

/** @throws {CompileError} */
export function atUnion(c: Mut<Cursor>): boolean {
  return (
    c.at("union") &&
    c.peek(1).kind === "ident" &&
    !c.peek(1).newlineBefore &&
    (isToken(c.peek(2), "{") ||
      isToken(c.peek(2), "<") ||
      isToken(c.peek(2), "extends") ||
      isToken(c.peek(2), "implements"))
  );
}

// `@c union Name { field1: T1; field2: T2; }`, lowered to a ClassNode with derive `"CUnion"`.
/** @throws {CompileError} */
export function unionDeclaration(
  c: Mut<Cursor>,
  start: usize,
  decorators: Expr[],
): Stmt {
  const kw = c.next();
  const name = c.ident().text;
  if (c.at("<")) {
    const tStart = c.peek().start;
    typeParameters(c);
    throw catalogued("E1007", "macros.cGeneric", [], tStart, c.end());
  }
  if (c.eat("extends")) {
    const eStart = c.peek().start;
    baseClass(c);
    throw catalogued("E1007", "macros.cExtends", [], eStart, c.end());
  }
  if (c.eat("implements")) {
    const iStart = c.peek().start;
    do typeReference(c);
    while (c.eat(","));
    throw catalogued("E1007", "parser.cUnionImplements", [], iStart, c.end());
  }
  c.expect("{");
  let members: ClassMember[] = [];
  while (!c.eat("}")) {
    if (c.peek().kind === "eof") throw c.error("parser.expected", ["}"]);
    if (!c.eat(";")) members.push(classMember(c));
  }
  if (!decorators.some((d) => isMark(d, "c")))
    throw catalogued("E1104", "parser.cUnionRequiresC", [], kw.start, kw.end);
  for (const d of decorators) {
    if (isWeakMark(d))
      throw catalogued("E1104", "parser.weak", [], d.start, d.end);
    if (isInitMark(d))
      throw catalogued("E1104", "parser.init", [], d.start, d.end);
    if (isThreadLocalMark(d))
      throw catalogued("E1104", "parser.threadLocal", [], d.start, d.end);
    if (isHintMark(d))
      throw catalogued("E1104", "parser.hintsBody", [], d.start, d.end);
  }
  const { macros, marks } = splitMarks(c, decorators);
  const badBudget = budgetExpr(marks);
  if (badBudget !== undefined)
    throw catalogued(
      "E1104",
      "parser.budgetFunction",
      [],
      badBudget.start,
      badBudget.end,
    );
  const badSs = signalSafeExpr(marks);
  if (badSs !== undefined)
    throw catalogued("E1104", "parser.signalSafe", [], badSs.start, badSs.end);
  const badSoaUnion = soaExpr(marks);
  if (badSoaUnion !== undefined)
    throw catalogued(
      "E1104",
      "classes.soaC",
      [],
      badSoaUnion.start,
      badSoaUnion.end,
    );
  const badKernel = kernelExpr(marks);
  if (badKernel !== undefined)
    throw catalogued("E1104", "parser.kernel", [], badKernel.start, badKernel.end);
  const badNoAlloc = noAllocExpr(marks);
  if (badNoAlloc !== undefined)
    throw catalogued(
      "E1104",
      "parser.noalloc",
      [],
      badNoAlloc.start,
      badNoAlloc.end,
    );
  const badContract = contractExpr(marks);
  if (badContract !== undefined)
    throw catalogued(
      "E1104",
      "parser.contractTarget",
      [contractMarkKind(badContract)!],
      badContract.start,
      badContract.end,
    );
  let node: ClassNode & { kind: "class" } = {
    kind: "class",
    id: nextId(c.ids),
    name,
    abstract: false,
    decorators: macros,
    typeParams: [],
    extends: undefined,
    implements: [],
    members,
    derives: ["CUnion"],
    start,
    end: c.end(),
  };
  if (marks !== undefined) node.marks = marks;
  return node;
}

/** @throws {CompileError} */
export function classDeclaration(
  c: Mut<Cursor>,
  start: usize,
  decorators: Expr[],
): Stmt {
  const abstract = c.eat("abstract");
  let node = classNode(c, start, abstract, decorators);
  node.id = nextId(c.ids);
  return node;
}

// `class Name<T> extends Base<T> implements I { ... }`, as a declaration or an expression.
// `start` is where the class's first decorator or modifier began.
/** @throws {CompileError} */
export function classNode(
  c: Mut<Cursor>,
  start: usize,
  abstract: boolean,
  decorators: Expr[],
): ClassNode & { kind: "class" } {
  c.expect("class");
  // A class expression may be anonymous, and so may `export default class`.
  const name =
    c.peek().kind === "ident" && !c.at("extends") && !c.at("implements")
      ? c.ident().text
      : undefined;
  const typeParams = typeParameters(c);
  const heritage = c.eat("extends") ? baseClass(c) : undefined;
  let implemented: TypeNode[] = [];
  if (c.eat("implements")) {
    do implemented.push(typeReference(c));
    while (c.eat(","));
  }
  c.expect("{");
  let members: ClassMember[] = [];
  while (!c.eat("}")) {
    if (c.peek().kind === "eof") throw c.error("parser.expected", ["}"]);
    if (!c.eat(";")) members.push(classMember(c));
  }
  for (const d of decorators) {
    if (isWeakMark(d))
      throw catalogued("E1104", "parser.weak", [], d.start, d.end);
    if (isInitMark(d))
      throw catalogued("E1104", "parser.init", [], d.start, d.end);
    if (isThreadLocalMark(d))
      throw catalogued("E1104", "parser.threadLocal", [], d.start, d.end);
    if (isHintMark(d))
      throw catalogued("E1104", "parser.hintsBody", [], d.start, d.end);
  }
  const { macros, marks } = splitMarks(c, decorators);
  const badBudget = budgetExpr(marks);
  if (badBudget !== undefined)
    throw catalogued(
      "E1104",
      "parser.budgetFunction",
      [],
      badBudget.start,
      badBudget.end,
    );
  const badSs = signalSafeExpr(marks);
  if (badSs !== undefined)
    throw catalogued("E1104", "parser.signalSafe", [], badSs.start, badSs.end);
  const badKernel = kernelExpr(marks);
  if (badKernel !== undefined)
    throw catalogued("E1104", "parser.kernel", [], badKernel.start, badKernel.end);
  const badNoAlloc = noAllocExpr(marks);
  if (badNoAlloc !== undefined)
    throw catalogued(
      "E1104",
      "parser.noalloc",
      [],
      badNoAlloc.start,
      badNoAlloc.end,
    );
  const badContract = contractExpr(marks);
  if (badContract !== undefined)
    throw catalogued(
      "E1104",
      "parser.contractTarget",
      [contractMarkKind(badContract)!],
      badContract.start,
      badContract.end,
    );
  let node: ClassNode & { kind: "class" } = {
    kind: "class",
    id: nextId(c.ids),
    name,
    abstract,
    decorators: macros,
    typeParams,
    extends: heritage,
    implements: implemented,
    members,
    start,
    end: c.end(),
  };
  if (marks !== undefined) node.marks = marks;
  return node;
}

// Any left-hand-side expression, as in `extends mixin(Base)`; type arguments after it, as
// in `extends Base<T> {`, can't be confirmed the way a generic call's are, so they're read here.
/** @throws {CompileError} */
function baseClass(c: Mut<Cursor>): Expr {
  const base = leftHandSide(c);
  if (!c.eat("<")) return base;
  const typeArgs = c.list((c) => type(c), ">");
  const baseStart: usize = base.start;
  return {
    id: nextId(c.ids),
    kind: "instantiation",
    expr: base,
    typeArgs,
    start: baseStart,
    end: c.end(),
  };
}

/** @throws {CompileError} */
function classMember(c: Mut<Cursor>): ClassMember {
  const start = c.peek().start;
  const jsdoc = c.doc();
  let written = decoratorList(c);
  written.reverse();
  let hints: string[] = [];
  let hintExprs: Expr[] = [];
  let nonHint: Expr[] = [];
  let firstHintStart: usize = 0;
  let firstHintEnd: usize = 0;
  while (written.length > 0) {
    const d = written.pop()!;
    if (isWeakMark(d))
      throw catalogued("E1104", "parser.weak", [], d.start, d.end);
    if (isInitMark(d))
      throw catalogued("E1104", "parser.init", [], d.start, d.end);
    if (isThreadLocalMark(d))
      throw catalogued("E1104", "parser.threadLocal", [], d.start, d.end);
    const hint = hintOf(d);
    if (hint !== undefined) {
      if (
        hints.includes(hint) ||
        (hint !== "cold" && hints.some((h) => h !== "cold"))
      )
        throw catalogued("E1104", "parser.inlineCold", [], d.start, d.end);
      if (hints.length === 0) {
        firstHintStart = d.start;
        firstHintEnd = d.end;
      }
      hints.push(hint);
      if (c.docs) hintExprs.push(d);
      else nonHint.push(d);
      continue;
    }
    nonHint.push(d);
  }
  const split = splitMarks(c, nonHint);
  const decorators = split.macros;
  let marks = split.marks;
  if (hintExprs.length > 0) {
    if (marks === undefined) marks = hintExprs;
    else {
      hintExprs.reverse();
      while (hintExprs.length > 0) marks.push(hintExprs.pop()!);
    }
  }
  const startsName = (t: Ref<Token>) =>
    ["ident", "string", "int", "float", "bigint", "private"].includes(t.kind) ||
    isToken(t, "[") ||
    isToken(t, "*");
  // A modifier is one only when a member follows it on the same line: `static() {}` is a
  // method named `static`, and `readonly: boolean` a field named `readonly`.
  let modifiers: Modifier[] = [];
  while (
    isModifier(c.peek().text) &&
    c.peek().kind === "ident" &&
    !c.peek(1).newlineBefore &&
    (startsName(c.peek(1)) || (c.at("static") && isToken(c.peek(1), "{")))
  ) {
    modifiers.push(modifierOf(c.next().text));
  }
  const badInvMember = invariantExpr(marks);
  if (badInvMember !== undefined)
    throw catalogued(
      "E1104",
      "parser.invariantTarget",
      [],
      badInvMember.start,
      badInvMember.end,
    );
  const badSoaMember = soaExpr(marks);
  if (badSoaMember !== undefined)
    throw catalogued(
      "E1104",
      "parser.soaTarget",
      [],
      badSoaMember.start,
      badSoaMember.end,
    );
  const badKernelMember = kernelExpr(marks);
  if (badKernelMember !== undefined)
    throw catalogued(
      "E1104",
      "parser.kernel",
      [],
      badKernelMember.start,
      badKernelMember.end,
    );
  if (modifiers.length === 1 && modifiers[0] === "static" && c.at("{")) {
    const badContractStatic = contractExpr(marks);
    if (badContractStatic !== undefined)
      throw catalogued(
        "E1104",
        "parser.contractTarget",
        [contractMarkKind(badContractStatic)!],
        badContractStatic.start,
        badContractStatic.end,
      );
    const badBudget = budgetExpr(marks);
    if (badBudget !== undefined)
      throw catalogued(
        "E1104",
        "parser.budgetFunction",
        [],
        badBudget.start,
        badBudget.end,
      );
    const badNoAllocStatic = noAllocExpr(marks);
    if (badNoAllocStatic !== undefined)
      throw catalogued(
        "E1104",
        "parser.noalloc",
        [],
        badNoAllocStatic.start,
        badNoAllocStatic.end,
      );
    const badAlign = alignExpr(marks);
    if (badAlign !== undefined)
      throw catalogued(
        "E1104",
        "parser.alignTarget",
        [],
        badAlign.start,
        badAlign.end,
      );
    if (hints.length > 0)
      throw catalogued(
        "E1104",
        "parser.hintsBody",
        [],
        firstHintStart,
        firstHintEnd,
      );
    return {
      id: nextId(c.ids),
      modifiers: [],
      decorators,
      start,
      kind: "staticBlock",
      body: block(c),
      end: c.end(),
    };
  }
  const member = { modifiers, decorators, start, doc: jsdoc, marks };
  if (c.at("[") && c.peek(1).kind === "ident" && isToken(c.peek(2), ":")) {
    const badBudget = budgetExpr(member.marks);
    if (badBudget !== undefined)
      throw catalogued(
        "E1104",
        "parser.budgetFunction",
        [],
        badBudget.start,
        badBudget.end,
      );
    const badNoAllocIdx = noAllocExpr(member.marks);
    if (badNoAllocIdx !== undefined)
      throw catalogued(
        "E1104",
        "parser.noalloc",
        [],
        badNoAllocIdx.start,
        badNoAllocIdx.end,
      );
    const badAlign = alignExpr(member.marks);
    if (badAlign !== undefined)
      throw catalogued(
        "E1104",
        "parser.alignTarget",
        [],
        badAlign.start,
        badAlign.end,
      );
    if (hints.length > 0)
      throw catalogued(
        "E1104",
        "parser.hintsBody",
        [],
        firstHintStart,
        firstHintEnd,
      );
    c.next();
    const params = parameters(c, "]");
    const valueType = annotation(c);
    endMember(c);
    return {
      id: nextId(c.ids),
      ...member,
      kind: "index",
      params,
      type: valueType,
      end: c.end(),
    };
  }
  if (
    (c.at("get") || c.at("set")) &&
    startsName(c.peek(1)) &&
    !isToken(c.peek(1), "*")
  ) {
    const kind = accessorOf(c.next().text);
    const name = memberName(c);
    const params = parameters(c);
    const returnType = returnAnnotation(c);
    const written = throwsClause(c);
    const doc = documentedThrows(c, start, written);
    const throws = written ?? doc;
    const body = memberBody(c);
    const badBudget = budgetExpr(member.marks);
    if (badBudget !== undefined && body === undefined)
      throw catalogued(
        "E1104",
        "parser.budgetFunction",
        [],
        badBudget.start,
        badBudget.end,
      );
    const badNoAllocBody = noAllocExpr(member.marks);
    if (badNoAllocBody !== undefined && body === undefined)
      throw catalogued(
        "E1104",
        "parser.noalloc",
        [],
        badNoAllocBody.start,
        badNoAllocBody.end,
      );
    const badContractCtor = contractExpr(member.marks);
    if (badContractCtor !== undefined && body === undefined)
      throw catalogued(
        "E1104",
        "parser.contractTarget",
        [contractMarkKind(badContractCtor)!],
        badContractCtor.start,
        badContractCtor.end,
      );
    const badAlign = alignExpr(member.marks);
    if (badAlign !== undefined)
      throw catalogued(
        "E1104",
        "parser.alignTarget",
        [],
        badAlign.start,
        badAlign.end,
      );
    if (hints.length > 0 && body === undefined)
      throw catalogued(
        "E1104",
        "parser.hintsBody",
        [],
        firstHintStart,
        firstHintEnd,
      );
    let accessor: Extract<ClassMember, { kind: "get" | "set" }> = {
      id: nextId(c.ids),
      ...member,
      kind,
      name,
      params,
      returnType,
      body,
      end: c.end(),
    };
    if (throws !== undefined) accessor.throws = throws;
    return accessor;
  }
  if (c.at("constructor") && isToken(c.peek(1), "(")) {
    c.next();
    const params = parameters(c);
    const written = throwsClause(c);
    const doc = documentedThrows(c, start, written);
    const throws = written ?? doc;
    const body = memberBody(c);
    const badBudget = budgetExpr(member.marks);
    if (badBudget !== undefined && body === undefined)
      throw catalogued(
        "E1104",
        "parser.budgetFunction",
        [],
        badBudget.start,
        badBudget.end,
      );
    const badNoAllocBody = noAllocExpr(member.marks);
    if (badNoAllocBody !== undefined && body === undefined)
      throw catalogued(
        "E1104",
        "parser.noalloc",
        [],
        badNoAllocBody.start,
        badNoAllocBody.end,
      );
    const badContractCtor = contractExpr(member.marks);
    if (badContractCtor !== undefined && body === undefined)
      throw catalogued(
        "E1104",
        "parser.contractTarget",
        [contractMarkKind(badContractCtor)!],
        badContractCtor.start,
        badContractCtor.end,
      );
    const badAlign = alignExpr(member.marks);
    if (badAlign !== undefined)
      throw catalogued(
        "E1104",
        "parser.alignTarget",
        [],
        badAlign.start,
        badAlign.end,
      );
    if (hints.length > 0 && body === undefined)
      throw catalogued(
        "E1104",
        "parser.hintsBody",
        [],
        firstHintStart,
        firstHintEnd,
      );
    let ctor: Extract<ClassMember, { kind: "constructor" }> = {
      id: nextId(c.ids),
      ...member,
      kind: "constructor",
      params,
      body,
      end: c.end(),
    };
    if (throws !== undefined) ctor.throws = throws;
    return ctor;
  }
  const generator = c.eat("*");
  const name = memberName(c);
  const optional = c.eat("?");
  if (generator || c.at("(") || c.at("<")) {
    const typeParams = typeParameters(c);
    const params = parameters(c);
    const returnType = returnAnnotation(c);
    const written = throwsClause(c);
    const doc = documentedThrows(c, start, written);
    const throws = written ?? doc;
    const body = memberBody(c);
    const badBudget = budgetExpr(member.marks);
    if (badBudget !== undefined && (body === undefined || generator))
      throw catalogued(
        "E1104",
        "parser.budgetFunction",
        [],
        badBudget.start,
        badBudget.end,
      );
    const badNoAllocMethod = noAllocExpr(member.marks);
    if (badNoAllocMethod !== undefined && (body === undefined || generator))
      throw catalogued(
        "E1104",
        "parser.noalloc",
        [],
        badNoAllocMethod.start,
        badNoAllocMethod.end,
      );
    const badContractMethod = contractExpr(member.marks);
    if (badContractMethod !== undefined && (body === undefined || generator))
      throw catalogued(
        "E1104",
        "parser.contractTarget",
        [contractMarkKind(badContractMethod)!],
        badContractMethod.start,
        badContractMethod.end,
      );
    if (badContractMethod !== undefined && member.modifiers.includes("async"))
      throw catalogued(
        "E1104",
        "parser.contractAsync",
        [contractMarkKind(badContractMethod)!],
        badContractMethod.start,
        badContractMethod.end,
      );
    const badAlign = alignExpr(member.marks);
    if (badAlign !== undefined)
      throw catalogued(
        "E1104",
        "parser.alignTarget",
        [],
        badAlign.start,
        badAlign.end,
      );
    if (hints.length > 0 && body === undefined)
      throw catalogued(
        "E1104",
        "parser.hintsBody",
        [],
        firstHintStart,
        firstHintEnd,
      );
    let method: Extract<ClassMember, { kind: "method" }> = {
      id: nextId(c.ids),
      ...member,
      kind: "method",
      name,
      optional,
      generator,
      typeParams,
      params,
      returnType,
      body,
      end: c.end(),
    };
    if (throws !== undefined) method.throws = throws;
    return method;
  }
  const badBudget = budgetExpr(member.marks);
  if (badBudget !== undefined)
    throw catalogued(
      "E1104",
      "parser.budgetFunction",
      [],
      badBudget.start,
      badBudget.end,
    );
  const badNoAllocField = noAllocExpr(member.marks);
  if (badNoAllocField !== undefined)
    throw catalogued(
      "E1104",
      "parser.noalloc",
      [],
      badNoAllocField.start,
      badNoAllocField.end,
    );
  if (hints.length > 0)
    throw catalogued(
      "E1104",
      "parser.hintsBody",
      [],
      firstHintStart,
      firstHintEnd,
    );
  const badAlign = alignExpr(member.marks);
  if (
    badAlign !== undefined &&
    (member.modifiers.includes("static") ||
      member.modifiers.includes("accessor"))
  )
    throw catalogued(
      "E1104",
      "parser.alignTarget",
      [],
      badAlign.start,
      badAlign.end,
    );
  const definite = !optional && c.eat("!");
  const fieldType = c.at(":") ? annotation(c) : undefined;
  let init: Expr | undefined = undefined;
  if (c.eat("=")) {
    const value = expression(c);
    init = documentedArrow(c, start, value);
  }
  endMember(c);
  return {
    id: nextId(c.ids),
    ...member,
    kind: "field",
    name,
    optional,
    definite,
    type: fieldType,
    init,
    end: c.end(),
  };
}

// An overload signature or an abstract member has no body.
/** @throws {CompileError} */
function memberBody(c: Mut<Cursor>): Stmt[] | undefined {
  if (c.at("{")) {
    c.enter(NEST_BODY);
    const body = block(c);
    c.depth -= NEST_BODY;
    return body;
  }
  endMember(c);
  return undefined;
}

// `@a`, `@a.b`, `@a.b(args)` or `@(expression)`. A decorator never takes `[`, so in
// `@dec [key]() {}` the brackets are the member's computed name.
/** @throws {CompileError} */
export function decoratorList(c: Mut<Cursor>): Expr[] {
  let decorators: Expr[] = [];
  while (c.at("@")) {
    c.next();
    let e: Expr;
    if (c.eat("(")) {
      e = sequence(c);
      c.expect(")");
    } else {
      const first = c.ident();
      e = {
        id: nextId(c.ids),
        kind: "ident",
        name: first.text,
        start: first.start,
        end: first.end,
      };
      while (c.eat(".")) {
        const name = c.next();
        if (name.kind !== "ident" && name.kind !== "private")
          throw c.error("parser.propertyName", [], name);
        const eStart: usize = e.start;
        e = {
          id: nextId(c.ids),
          kind: "member",
          object: e,
          name: name.text,
          optional: false,
          start: eStart,
          end: name.end,
        };
      }
    }
    if (c.eat("(")) {
      const args = c.list((c) => expression(c), ")");
      const eStart: usize = e.start;
      e = {
        id: nextId(c.ids),
        kind: "call",
        callee: e,
        typeArgs: [],
        args,
        optional: false,
        start: eStart,
        end: c.end(),
      };
    }
    decorators.push(e);
  }
  return decorators;
}

// Member names may be reserved words or private names such as `#count`.
/** @throws {CompileError} */
function memberName(c: Mut<Cursor>): PropertyName {
  return c.peek().kind === "private" ? c.next().text : propertyName(c);
}

// A field ends with `;`, a line break, or the class's closing brace.
/** @throws {CompileError} */
function endMember(c: Mut<Cursor>) {
  if (c.eat(";") || c.at("}") || c.peek().newlineBefore) return;
  throw c.error("parser.expected", [";"]);
}

/** @throws {CompileError} */
function importDeclaration(c: Mut<Cursor>): Stmt {
  const start = c.expect("import").start;
  const typeOnly = atTypeModifier(c) && c.eat("type");
  // `import defer * as ns` loads the module on first use; `import defer from` is a default.
  const defer = c.at("defer") && isToken(c.peek(1), "*") && c.eat("defer");
  if (c.peek().kind === "ident" && isToken(c.peek(1), "=")) {
    const name = c.ident().text;
    c.expect("=");
    const required = c.at("require") && isToken(c.peek(1), "(");
    let module: string | undefined = undefined;
    let entity: string | undefined = undefined;
    if (required) {
      c.next();
      c.expect("(");
      module = moduleName(c);
      c.expect(")");
    } else {
      let dotted = c.ident().text;
      while (c.eat(".")) dotted += "." + c.next().text;
      entity = dotted;
    }
    endStatement(c);
    return {
      id: nextId(c.ids),
      kind: "importEquals",
      typeOnly,
      name,
      require: module,
      entity,
      start,
      end: c.end(),
    };
  }
  let fallback: string | undefined = undefined;
  let namespace: string | undefined = undefined;
  let named: Specifier[] | undefined = undefined;
  if (c.peek().kind !== "string") {
    if (
      (c.peek().kind === "ident" && !c.at("from")) ||
      (c.at("from") && isToken(c.peek(1), "from"))
    ) {
      fallback = c.ident().text;
      if (!c.at("from")) c.expect(",");
    }
    if (c.eat("*")) {
      c.expect("as");
      namespace = c.ident().text;
    } else if (c.at("{")) {
      named = specifiers(c);
    }
    c.expect("from");
  }
  const module = moduleName(c);
  const attributes =
    c.eat("with") ||
    (c.at("assert") && !c.peek().newlineBefore && c.eat("assert"))
      ? expression(c)
      : undefined;
  endStatement(c);
  return {
    id: nextId(c.ids),
    kind: "import",
    typeOnly,
    defer,
    default: fallback,
    namespace,
    named,
    module,
    attributes,
    start,
    end: c.end(),
  };
}

// `import type from "m"` imports a default named `type`; `type` modifies only when an import
// clause follows it.
/** @throws {CompileError} */
function atTypeModifier(c: Mut<Cursor>): boolean {
  if (!c.at("type")) return false;
  const next = c.token(1);
  if (isToken(next, "{") || isToken(next, "*")) return true;
  return (
    next.kind === "ident" &&
    !(isToken(next, "from") && c.peek(2).kind === "string") &&
    !isToken(next, "=")
  );
}

/** @throws {CompileError} */
export function specifiers(c: Mut<Cursor>): Specifier[] {
  c.expect("{");
  return c.list((c): Specifier => {
    const start = c.peek().start;
    // `{ type as x }` renames `type`; `{ type x }` and `{ type as as x }` are type-only.
    const next = c.token(1);
    const after = c.token(2);
    const named = next.kind === "ident" || next.kind === "string";
    const typeOnly =
      c.at("type") &&
      named &&
      !(
        isToken(next, "as") &&
        after.kind === "ident" &&
        !isToken(after, "as")
      ) &&
      c.eat("type");
    const name = specifierName(c);
    const alias = c.eat("as") ? specifierName(c) : undefined;
    return { id: nextId(c.ids), name, alias, typeOnly, start, end: c.end() };
  }, "}");
}

// Specifier names may be reserved words, as in `default as d`, or strings.
/** @throws {CompileError} */
export function specifierName(c: Mut<Cursor>): string {
  const t = c.next();
  if (t.kind !== "ident" && t.kind !== "string")
    throw c.error("parser.name", [], t);
  return t.text;
}

/** @throws {CompileError} */
export function moduleName(c: Mut<Cursor>): string {
  if (c.peek().kind !== "string") throw c.error("parser.moduleName", []);
  return c.next().text;
}

// Every form of `export`. Decorators written before `export` belong to the class after it.
/** @throws {CompileError} */
export function exportDeclaration(
  c: Mut<Cursor>,
  start: usize,
  decorators: Expr[],
): Stmt {
  c.expect("export");
  if (c.eat("default")) {
    const classStart = decorators.length > 0 ? start : c.peek().start;
    const all = [...decorators, ...decoratorList(c)];
    if (atClass(c))
      return {
        id: nextId(c.ids),
        kind: "exportDefault",
        declaration: classDeclaration(c, classStart, all),
        value: undefined,
        start,
        end: c.end(),
      };
    if (all.length > 0) throw c.error("parser.classAfterDecorators", []);
    if (
      c.at("function") ||
      (c.at("async") &&
        isToken(c.peek(1), "function") &&
        !c.peek(1).newlineBefore)
    ) {
      return {
        id: nextId(c.ids),
        kind: "exportDefault",
        declaration: func(c, true),
        value: undefined,
        start,
        end: c.end(),
      };
    }
    if (c.at("interface"))
      return {
        id: nextId(c.ids),
        kind: "exportDefault",
        declaration: statement(c),
        value: undefined,
        start,
        end: c.end(),
      };
    const value = expression(c);
    endStatement(c);
    return {
      id: nextId(c.ids),
      kind: "exportDefault",
      declaration: undefined,
      value,
      start,
      end: c.end(),
    };
  }
  if (decorators.length > 0 || c.at("@")) {
    const classStart = decorators.length > 0 ? start : c.peek().start;
    const all = [...decorators, ...decoratorList(c)];
    const body = atClass(c)
      ? classDeclaration(c, classStart, all)
      : atUnion(c)
        ? unionDeclaration(c, classStart, all)
        : decorated(c, classStart, all);
    return { id: nextId(c.ids), kind: "export", body, start, end: c.end() };
  }
  if (c.eat("=")) {
    const value = expression(c);
    endStatement(c);
    return {
      id: nextId(c.ids),
      kind: "exportAssign",
      value,
      start,
      end: c.end(),
    };
  }
  if (c.at("as") && isToken(c.peek(1), "namespace")) {
    c.next();
    c.next();
    const name = c.ident().text;
    endStatement(c);
    return {
      id: nextId(c.ids),
      kind: "exportAsNamespace",
      name,
      start,
      end: c.end(),
    };
  }
  // `export type { A }` and `export type * from`, but `export type A = B` is an alias.
  const typeOnly =
    c.at("type") &&
    (isToken(c.peek(1), "{") || isToken(c.peek(1), "*")) &&
    c.eat("type");
  if (c.eat("*")) {
    const alias = c.eat("as") ? specifierName(c) : undefined;
    c.expect("from");
    const module = moduleName(c);
    endStatement(c);
    return {
      id: nextId(c.ids),
      kind: "exportAll",
      typeOnly,
      alias,
      module,
      start,
      end: c.end(),
    };
  }
  if (c.at("{")) {
    const list = specifiers(c);
    const module = c.eat("from") ? moduleName(c) : undefined;
    endStatement(c);
    return {
      id: nextId(c.ids),
      kind: "exportNamed",
      typeOnly,
      specifiers: list,
      module,
      start,
      end: c.end(),
    };
  }
  const body = statement(c);
  const bodyEnd: usize = body.end;
  return { id: nextId(c.ids), kind: "export", body, start, end: bodyEnd };
}
