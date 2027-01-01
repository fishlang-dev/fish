// Generated from the parser's AST types by `fishc run scripts/walkgen.fsh`; a test fails when it is stale.
// Each `rebuilt` function gives a node as the rewrite table has it, each node under it put in
// place the same way, writing the slots that held replaced nodes.
import type { Expr, TypeNode, Stmt, TupleElement, PropertyName, TypeMember, ObjectProp, ClassNode, ClassMember, Param, Pattern, MatchArm, PatternProp, Specifier, EnumMember, SwitchCase, Declarator, TypeParam, TypeAlias, Interface, JsName, Func } from "./parser.fsh";

// What a rebuild reads each node's replacement through: the node itself when it has none.
export interface Replacements {
  isEmpty(): boolean;
  current(node: Expr): Expr;
  currentTypeNode(node: TypeNode): TypeNode;
  currentStmt(node: Stmt): Stmt;
  currentTupleElement(node: TupleElement): TupleElement;
  currentTypeMember(node: TypeMember): TypeMember;
  currentObjectProp(node: ObjectProp): ObjectProp;
  currentClassNode(node: ClassNode): ClassNode;
  currentClassMember(node: ClassMember): ClassMember;
  currentParam(node: Param): Param;
  currentPattern(node: Pattern): Pattern;
  currentMatchArm(node: MatchArm): MatchArm;
  currentPatternProp(node: PatternProp): PatternProp;
  currentSpecifier(node: Specifier): Specifier;
  currentEnumMember(node: EnumMember): EnumMember;
  currentSwitchCase(node: SwitchCase): SwitchCase;
  currentDeclarator(node: Declarator): Declarator;
  currentTypeParam(node: TypeParam): TypeParam;
  currentTypeAlias(node: TypeAlias): TypeAlias;
  currentInterface(node: Interface): Interface;
  currentFunc(node: Func): Func;
  // A statement list checking edited, by its owner's id and the field holding it.
  currentList(owner: usize, field: string): Stmt[] | undefined;
}

export function rebuiltExpr(n: Expr, r: Ref<Replacements>): Expr {
  let m = r.current(n);
  switch (m.kind) {
    case "template":
      if (m.exprs.length > 0) {
        let i3 = m.exprs.splice(0);
        i3.reverse();
        while (i3.length > 0) {
          let e3 = i3.pop()!;
          e3 = rebuiltExpr(e3, r);
          m.exprs.push(e3);
        }
      }
      break;
    case "tagged":
      m.tag = rebuiltExpr(m.tag, r);
      if (m.typeArgs.length > 0) {
        let i4 = m.typeArgs.splice(0);
        i4.reverse();
        while (i4.length > 0) {
          let e4 = i4.pop()!;
          e4 = rebuiltTypeNode(e4, r);
          m.typeArgs.push(e4);
        }
      }
      m.template = rebuiltExpr(m.template, r);
      break;
    case "spread":
      m.value = rebuiltExpr(m.value, r);
      break;
    case "array":
      if (m.elements.length > 0) {
        let i5 = m.elements.splice(0);
        i5.reverse();
        while (i5.length > 0) {
          const last = i5.pop();
          if (last === undefined) {
            m.elements.push(undefined);
          } else {
            let e5 = last!;
            e5 = rebuiltExpr(e5, r);
            m.elements.push(e5);
          }
        }
      }
      break;
    case "object":
      if (m.props.length > 0) {
        let i6 = m.props.splice(0);
        i6.reverse();
        while (i6.length > 0) {
          let e6 = i6.pop()!;
          e6 = rebuiltObjectProp(e6, r);
          m.props.push(e6);
        }
      }
      break;
    case "function":
      if (m.typeParams.length > 0) {
        let i8 = m.typeParams.splice(0);
        i8.reverse();
        while (i8.length > 0) {
          let e8 = i8.pop()!;
          e8 = rebuiltTypeParam(e8, r);
          m.typeParams.push(e8);
        }
      }
      if (m.params.length > 0) {
        let i9 = m.params.splice(0);
        i9.reverse();
        while (i9.length > 0) {
          let e9 = i9.pop()!;
          e9 = rebuiltParam(e9, r);
          m.params.push(e9);
        }
      }
      if (m.returnType !== undefined) {
        let o10 = m.returnType!;
        o10 = rebuiltTypeNode(o10, r);
        m.returnType = o10;
      }
      const l11 = r.currentList(m.id, "body");
      if (l11 !== undefined) m.body = l11;
      rebuiltStmts(m.body, r);
      break;
    case "arrow":
      if (m.typeParams.length > 0) {
        let i12 = m.typeParams.splice(0);
        i12.reverse();
        while (i12.length > 0) {
          let e12 = i12.pop()!;
          e12 = rebuiltTypeParam(e12, r);
          m.typeParams.push(e12);
        }
      }
      if (m.params.length > 0) {
        let i13 = m.params.splice(0);
        i13.reverse();
        while (i13.length > 0) {
          let e13 = i13.pop()!;
          e13 = rebuiltParam(e13, r);
          m.params.push(e13);
        }
      }
      if (m.returnType !== undefined) {
        let o14 = m.returnType!;
        o14 = rebuiltTypeNode(o14, r);
        m.returnType = o14;
      }
      if (m.throws !== undefined) {
        let v15 = m.throws!;
        v15 = rebuiltTypeNode(v15, r);
        m.throws = v15;
      }
      m.body = rebuiltOneOf0(m.body, r);
      break;
    case "member":
      m.object = rebuiltExpr(m.object, r);
      break;
    case "index":
      m.object = rebuiltExpr(m.object, r);
      m.index = rebuiltExpr(m.index, r);
      break;
    case "call":
      m.callee = rebuiltExpr(m.callee, r);
      if (m.typeArgs.length > 0) {
        let i16 = m.typeArgs.splice(0);
        i16.reverse();
        while (i16.length > 0) {
          let e16 = i16.pop()!;
          e16 = rebuiltTypeNode(e16, r);
          m.typeArgs.push(e16);
        }
      }
      if (m.args.length > 0) {
        let i17 = m.args.splice(0);
        i17.reverse();
        while (i17.length > 0) {
          let e17 = i17.pop()!;
          e17 = rebuiltExpr(e17, r);
          m.args.push(e17);
        }
      }
      break;
    case "new":
      m.callee = rebuiltExpr(m.callee, r);
      if (m.typeArgs.length > 0) {
        let i20 = m.typeArgs.splice(0);
        i20.reverse();
        while (i20.length > 0) {
          let e20 = i20.pop()!;
          e20 = rebuiltTypeNode(e20, r);
          m.typeArgs.push(e20);
        }
      }
      if (m.args !== undefined) {
        let o21 = m.args!;
        if (o21.length > 0) {
          let i22 = o21.splice(0);
          i22.reverse();
          while (i22.length > 0) {
            let e22 = i22.pop()!;
            e22 = rebuiltExpr(e22, r);
            o21.push(e22);
          }
        }
        m.args = o21;
      }
      break;
    case "instantiation":
      m.expr = rebuiltExpr(m.expr, r);
      if (m.typeArgs.length > 0) {
        let i23 = m.typeArgs.splice(0);
        i23.reverse();
        while (i23.length > 0) {
          let e23 = i23.pop()!;
          e23 = rebuiltTypeNode(e23, r);
          m.typeArgs.push(e23);
        }
      }
      break;
    case "import":
      if (m.args.length > 0) {
        let i24 = m.args.splice(0);
        i24.reverse();
        while (i24.length > 0) {
          let e24 = i24.pop()!;
          e24 = rebuiltExpr(e24, r);
          m.args.push(e24);
        }
      }
      break;
    case "nonNull":
      m.expr = rebuiltExpr(m.expr, r);
      if (m.narrows !== undefined) {
        let v25 = m.narrows!;
        v25 = rebuiltTypeNode(v25, r);
        m.narrows = v25;
      }
      break;
    case "throw":
      m.value = rebuiltExpr(m.value, r);
      break;
    case "class":
      if (m.decorators.length > 0) {
        let i29 = m.decorators.splice(0);
        i29.reverse();
        while (i29.length > 0) {
          let e29 = i29.pop()!;
          e29 = rebuiltExpr(e29, r);
          m.decorators.push(e29);
        }
      }
      if (m.typeParams.length > 0) {
        let i30 = m.typeParams.splice(0);
        i30.reverse();
        while (i30.length > 0) {
          let e30 = i30.pop()!;
          e30 = rebuiltTypeParam(e30, r);
          m.typeParams.push(e30);
        }
      }
      if (m.extends !== undefined) {
        let o31 = m.extends!;
        o31 = rebuiltExpr(o31, r);
        m.extends = o31;
      }
      if (m.implements.length > 0) {
        let i32 = m.implements.splice(0);
        i32.reverse();
        while (i32.length > 0) {
          let e32 = i32.pop()!;
          e32 = rebuiltTypeNode(e32, r);
          m.implements.push(e32);
        }
      }
      if (m.members.length > 0) {
        let i33 = m.members.splice(0);
        i33.reverse();
        while (i33.length > 0) {
          let e33 = i33.pop()!;
          e33 = rebuiltClassMember(e33, r);
          m.members.push(e33);
        }
      }
      if (m.marks !== undefined) {
        let v37 = m.marks!;
        if (v37.length > 0) {
          let i38 = v37.splice(0);
          i38.reverse();
          while (i38.length > 0) {
            let e38 = i38.pop()!;
            e38 = rebuiltExpr(e38, r);
            v37.push(e38);
          }
        }
        m.marks = v37;
      }
      break;
    case "unary":
      m.operand = rebuiltExpr(m.operand, r);
      break;
    case "update":
      m.operand = rebuiltExpr(m.operand, r);
      break;
    case "binary":
      m.left = rebuiltExpr(m.left, r);
      m.right = rebuiltExpr(m.right, r);
      break;
    case "conditional":
      m.cond = rebuiltExpr(m.cond, r);
      m.then = rebuiltExpr(m.then, r);
      m.else = rebuiltExpr(m.else, r);
      break;
    case "assign":
      m.target = rebuiltExpr(m.target, r);
      m.value = rebuiltExpr(m.value, r);
      break;
    case "pipe":
      m.value = rebuiltExpr(m.value, r);
      m.body = rebuiltExpr(m.body, r);
      break;
    case "match":
      m.subject = rebuiltExpr(m.subject, r);
      if (m.arms.length > 0) {
        let i39 = m.arms.splice(0);
        i39.reverse();
        while (i39.length > 0) {
          let e39 = i39.pop()!;
          e39 = rebuiltMatchArm(e39, r);
          m.arms.push(e39);
        }
      }
      break;
    case "comptime":
      m.expr = rebuiltExpr(m.expr, r);
      break;
    case "unsafe":
      m.expr = rebuiltExpr(m.expr, r);
      break;
    case "destructure":
      m.pattern = rebuiltPattern(m.pattern, r);
      m.value = rebuiltExpr(m.value, r);
      break;
    case "sequence":
      if (m.exprs.length > 0) {
        let i40 = m.exprs.splice(0);
        i40.reverse();
        while (i40.length > 0) {
          let e40 = i40.pop()!;
          e40 = rebuiltExpr(e40, r);
          m.exprs.push(e40);
        }
      }
      break;
    case "yield":
      if (m.value !== undefined) {
        let o41 = m.value!;
        o41 = rebuiltExpr(o41, r);
        m.value = o41;
      }
      break;
    case "as":
      m.expr = rebuiltExpr(m.expr, r);
      m.type = rebuiltTypeNode(m.type, r);
      break;
    case "satisfies":
      m.expr = rebuiltExpr(m.expr, r);
      m.type = rebuiltTypeNode(m.type, r);
      break;
    case "matches":
      m.expr = rebuiltExpr(m.expr, r);
      m.type = rebuiltTypeNode(m.type, r);
      break;
    case "matchesPattern":
      m.expr = rebuiltExpr(m.expr, r);
      m.pattern = rebuiltPattern(m.pattern, r);
      break;
    case "assertion":
      m.type = rebuiltTypeNode(m.type, r);
      m.expr = rebuiltExpr(m.expr, r);
      break;
  }
  return m;
}

export function rebuiltTypeNode(n: TypeNode, r: Ref<Replacements>): TypeNode {
  let m = r.currentTypeNode(n);
  switch (m.kind) {
    case "ref":
      if (m.args.length > 0) {
        let i1 = m.args.splice(0);
        i1.reverse();
        while (i1.length > 0) {
          let e1 = i1.pop()!;
          e1 = rebuiltTypeNode(e1, r);
          m.args.push(e1);
        }
      }
      break;
    case "literal":
      m.value = rebuiltExpr(m.value, r);
      break;
    case "array":
      m.element = rebuiltTypeNode(m.element, r);
      break;
    case "tuple":
      if (m.elements.length > 0) {
        let i2 = m.elements.splice(0);
        i2.reverse();
        while (i2.length > 0) {
          let e2 = i2.pop()!;
          e2 = rebuiltTupleElement(e2, r);
          m.elements.push(e2);
        }
      }
      break;
    case "object":
      if (m.members.length > 0) {
        let i3 = m.members.splice(0);
        i3.reverse();
        while (i3.length > 0) {
          let e3 = i3.pop()!;
          e3 = rebuiltTypeMember(e3, r);
          m.members.push(e3);
        }
      }
      break;
    case "function":
      if (m.typeParams.length > 0) {
        let i4 = m.typeParams.splice(0);
        i4.reverse();
        while (i4.length > 0) {
          let e4 = i4.pop()!;
          e4 = rebuiltTypeParam(e4, r);
          m.typeParams.push(e4);
        }
      }
      if (m.params.length > 0) {
        let i5 = m.params.splice(0);
        i5.reverse();
        while (i5.length > 0) {
          let e5 = i5.pop()!;
          e5 = rebuiltParam(e5, r);
          m.params.push(e5);
        }
      }
      m.returns = rebuiltTypeNode(m.returns, r);
      if (m.throws !== undefined) {
        let v6 = m.throws!;
        v6 = rebuiltTypeNode(v6, r);
        m.throws = v6;
      }
      break;
    case "union":
      if (m.types.length > 0) {
        let i7 = m.types.splice(0);
        i7.reverse();
        while (i7.length > 0) {
          let e7 = i7.pop()!;
          e7 = rebuiltTypeNode(e7, r);
          m.types.push(e7);
        }
      }
      break;
    case "intersection":
      if (m.types.length > 0) {
        let i8 = m.types.splice(0);
        i8.reverse();
        while (i8.length > 0) {
          let e8 = i8.pop()!;
          e8 = rebuiltTypeNode(e8, r);
          m.types.push(e8);
        }
      }
      break;
    case "operator":
      m.type = rebuiltTypeNode(m.type, r);
      break;
    case "indexed":
      m.object = rebuiltTypeNode(m.object, r);
      m.index = rebuiltTypeNode(m.index, r);
      break;
    case "query":
      m.target = rebuiltTypeNode(m.target, r);
      break;
    case "import":
      if (m.args.length > 0) {
        let i10 = m.args.splice(0);
        i10.reverse();
        while (i10.length > 0) {
          let e10 = i10.pop()!;
          e10 = rebuiltTypeNode(e10, r);
          m.args.push(e10);
        }
      }
      break;
    case "conditional":
      m.check = rebuiltTypeNode(m.check, r);
      m.extends = rebuiltTypeNode(m.extends, r);
      m.then = rebuiltTypeNode(m.then, r);
      m.else = rebuiltTypeNode(m.else, r);
      break;
    case "infer":
      if (m.constraint !== undefined) {
        let o11 = m.constraint!;
        o11 = rebuiltTypeNode(o11, r);
        m.constraint = o11;
      }
      break;
    case "template":
      if (m.types.length > 0) {
        let i13 = m.types.splice(0);
        i13.reverse();
        while (i13.length > 0) {
          let e13 = i13.pop()!;
          e13 = rebuiltTypeNode(e13, r);
          m.types.push(e13);
        }
      }
      break;
    case "mapped":
      m.constraint = rebuiltTypeNode(m.constraint, r);
      if (m.as !== undefined) {
        let o14 = m.as!;
        o14 = rebuiltTypeNode(o14, r);
        m.as = o14;
      }
      if (m.type !== undefined) {
        let o15 = m.type!;
        o15 = rebuiltTypeNode(o15, r);
        m.type = o15;
      }
      break;
    case "predicate":
      if (m.type !== undefined) {
        let o18 = m.type!;
        o18 = rebuiltTypeNode(o18, r);
        m.type = o18;
      }
      break;
  }
  return m;
}

export function rebuiltStmt(n: Stmt, r: Ref<Replacements>): Stmt {
  let m = r.currentStmt(n);
  switch (m.kind) {
    case "expr":
      m.expr = rebuiltExpr(m.expr, r);
      break;
    case "let":
      if (m.declarations.length > 0) {
        let i1 = m.declarations.splice(0);
        i1.reverse();
        while (i1.length > 0) {
          let e1 = i1.pop()!;
          e1 = rebuiltDeclarator(e1, r);
          m.declarations.push(e1);
        }
      }
      break;
    case "return":
      if (m.value !== undefined) {
        let o4 = m.value!;
        o4 = rebuiltExpr(o4, r);
        m.value = o4;
      }
      break;
    case "if":
      m.cond = rebuiltExpr(m.cond, r);
      const l6 = r.currentList(m.id, "then");
      if (l6 !== undefined) m.then = l6;
      rebuiltStmts(m.then, r);
      if (m.else !== undefined) {
        let o7 = m.else!;
        const l8 = r.currentList(m.id, "else");
        if (l8 !== undefined) o7 = l8;
        rebuiltStmts(o7, r);
        m.else = o7;
      }
      break;
    case "while":
      m.cond = rebuiltExpr(m.cond, r);
      const l9 = r.currentList(m.id, "body");
      if (l9 !== undefined) m.body = l9;
      rebuiltStmts(m.body, r);
      break;
    case "doWhile":
      const l10 = r.currentList(m.id, "body");
      if (l10 !== undefined) m.body = l10;
      rebuiltStmts(m.body, r);
      m.cond = rebuiltExpr(m.cond, r);
      break;
    case "switch":
      m.discriminant = rebuiltExpr(m.discriminant, r);
      if (m.cases.length > 0) {
        let i11 = m.cases.splice(0);
        i11.reverse();
        while (i11.length > 0) {
          let e11 = i11.pop()!;
          e11 = rebuiltSwitchCase(e11, r);
          m.cases.push(e11);
        }
      }
      break;
    case "labeled":
      m.body = rebuiltStmt(m.body, r);
      break;
    case "throw":
      m.value = rebuiltExpr(m.value, r);
      break;
    case "try":
      const l15 = r.currentList(m.id, "block");
      if (l15 !== undefined) m.block = l15;
      rebuiltStmts(m.block, r);
      if (m.param !== undefined) {
        let o16 = m.param!;
        o16 = rebuiltPattern(o16, r);
        m.param = o16;
      }
      if (m.paramType !== undefined) {
        let o17 = m.paramType!;
        o17 = rebuiltTypeNode(o17, r);
        m.paramType = o17;
      }
      if (m.handler !== undefined) {
        let o18 = m.handler!;
        const l19 = r.currentList(m.id, "handler");
        if (l19 !== undefined) o18 = l19;
        rebuiltStmts(o18, r);
        m.handler = o18;
      }
      if (m.finalizer !== undefined) {
        let o20 = m.finalizer!;
        const l21 = r.currentList(m.id, "finalizer");
        if (l21 !== undefined) o20 = l21;
        rebuiltStmts(o20, r);
        m.finalizer = o20;
      }
      break;
    case "for":
      if (m.init !== undefined) {
        let o22 = m.init!;
        o22 = rebuiltStmt(o22, r);
        m.init = o22;
      }
      if (m.test !== undefined) {
        let o23 = m.test!;
        o23 = rebuiltExpr(o23, r);
        m.test = o23;
      }
      if (m.update !== undefined) {
        let o24 = m.update!;
        o24 = rebuiltExpr(o24, r);
        m.update = o24;
      }
      const l25 = r.currentList(m.id, "body");
      if (l25 !== undefined) m.body = l25;
      rebuiltStmts(m.body, r);
      break;
    case "forIn":
      m.left = rebuiltOneOf1(m.left, r);
      m.right = rebuiltExpr(m.right, r);
      const l27 = r.currentList(m.id, "body");
      if (l27 !== undefined) m.body = l27;
      rebuiltStmts(m.body, r);
      break;
    case "forOf":
      m.left = rebuiltOneOf1(m.left, r);
      m.right = rebuiltExpr(m.right, r);
      const l29 = r.currentList(m.id, "body");
      if (l29 !== undefined) m.body = l29;
      rebuiltStmts(m.body, r);
      break;
    case "block":
      const l30 = r.currentList(m.id, "body");
      if (l30 !== undefined) m.body = l30;
      rebuiltStmts(m.body, r);
      break;
    case "enum":
      if (m.typeParams.length > 0) {
        let i31 = m.typeParams.splice(0);
        i31.reverse();
        while (i31.length > 0) {
          let e31 = i31.pop()!;
          e31 = rebuiltTypeParam(e31, r);
          m.typeParams.push(e31);
        }
      }
      if (m.members.length > 0) {
        let i32 = m.members.splice(0);
        i32.reverse();
        while (i32.length > 0) {
          let e32 = i32.pop()!;
          e32 = rebuiltEnumMember(e32, r);
          m.members.push(e32);
        }
      }
      if (m.decorators !== undefined) {
        let v33 = m.decorators!;
        if (v33.length > 0) {
          let i34 = v33.splice(0);
          i34.reverse();
          while (i34.length > 0) {
            let e34 = i34.pop()!;
            e34 = rebuiltExpr(e34, r);
            v33.push(e34);
          }
        }
        m.decorators = v33;
      }
      break;
    case "namespace":
      if (m.body !== undefined) {
        let o38 = m.body!;
        const l39 = r.currentList(m.id, "body");
        if (l39 !== undefined) o38 = l39;
        rebuiltStmts(o38, r);
        m.body = o38;
      }
      break;
    case "declare":
      m.body = rebuiltStmt(m.body, r);
      break;
    case "comptime":
      const l40 = r.currentList(m.id, "body");
      if (l40 !== undefined) m.body = l40;
      rebuiltStmts(m.body, r);
      break;
    case "unsafe":
      const l41 = r.currentList(m.id, "body");
      if (l41 !== undefined) m.body = l41;
      rebuiltStmts(m.body, r);
      break;
    case "import":
      if (m.named !== undefined) {
        let o44 = m.named!;
        if (o44.length > 0) {
          let i45 = o44.splice(0);
          i45.reverse();
          while (i45.length > 0) {
            let e45 = i45.pop()!;
            e45 = rebuiltSpecifier(e45, r);
            o44.push(e45);
          }
        }
        m.named = o44;
      }
      if (m.attributes !== undefined) {
        let o46 = m.attributes!;
        o46 = rebuiltExpr(o46, r);
        m.attributes = o46;
      }
      break;
    case "export":
      m.body = rebuiltStmt(m.body, r);
      break;
    case "exportDefault":
      if (m.declaration !== undefined) {
        let o49 = m.declaration!;
        o49 = rebuiltStmt(o49, r);
        m.declaration = o49;
      }
      if (m.value !== undefined) {
        let o50 = m.value!;
        o50 = rebuiltExpr(o50, r);
        m.value = o50;
      }
      break;
    case "exportNamed":
      if (m.specifiers.length > 0) {
        let i51 = m.specifiers.splice(0);
        i51.reverse();
        while (i51.length > 0) {
          let e51 = i51.pop()!;
          e51 = rebuiltSpecifier(e51, r);
          m.specifiers.push(e51);
        }
      }
      break;
    case "exportAssign":
      m.value = rebuiltExpr(m.value, r);
      break;
    case "typeAlias":
      if (m.typeParams.length > 0) {
        let i54 = m.typeParams.splice(0);
        i54.reverse();
        while (i54.length > 0) {
          let e54 = i54.pop()!;
          e54 = rebuiltTypeParam(e54, r);
          m.typeParams.push(e54);
        }
      }
      m.type = rebuiltTypeNode(m.type, r);
      if (m.decorators !== undefined) {
        let v55 = m.decorators!;
        if (v55.length > 0) {
          let i56 = v55.splice(0);
          i56.reverse();
          while (i56.length > 0) {
            let e56 = i56.pop()!;
            e56 = rebuiltExpr(e56, r);
            v55.push(e56);
          }
        }
        m.decorators = v55;
      }
      if (m.js !== undefined) {
        let v57 = m.js!;
        v57 = rebuiltJsName(v57, r);
        m.js = v57;
      }
      break;
    case "interface":
      if (m.typeParams.length > 0) {
        let i60 = m.typeParams.splice(0);
        i60.reverse();
        while (i60.length > 0) {
          let e60 = i60.pop()!;
          e60 = rebuiltTypeParam(e60, r);
          m.typeParams.push(e60);
        }
      }
      if (m.extends.length > 0) {
        let i61 = m.extends.splice(0);
        i61.reverse();
        while (i61.length > 0) {
          let e61 = i61.pop()!;
          e61 = rebuiltTypeNode(e61, r);
          m.extends.push(e61);
        }
      }
      if (m.members.length > 0) {
        let i62 = m.members.splice(0);
        i62.reverse();
        while (i62.length > 0) {
          let e62 = i62.pop()!;
          e62 = rebuiltTypeMember(e62, r);
          m.members.push(e62);
        }
      }
      if (m.decorators !== undefined) {
        let v63 = m.decorators!;
        if (v63.length > 0) {
          let i64 = v63.splice(0);
          i64.reverse();
          while (i64.length > 0) {
            let e64 = i64.pop()!;
            e64 = rebuiltExpr(e64, r);
            v63.push(e64);
          }
        }
        m.decorators = v63;
      }
      if (m.js !== undefined) {
        let v65 = m.js!;
        v65 = rebuiltJsName(v65, r);
        m.js = v65;
      }
      if (m.jsClass !== undefined) {
        let v66 = m.jsClass!;
        if (v66.constructors.length > 0) {
          let i67 = v66.constructors.splice(0);
          i67.reverse();
          while (i67.length > 0) {
            let e67 = i67.pop()!;
            if (e67.length > 0) {
              let i68 = e67.splice(0);
              i68.reverse();
              while (i68.length > 0) {
                let e68 = i68.pop()!;
                e68 = rebuiltParam(e68, r);
                e67.push(e68);
              }
            }
            v66.constructors.push(e67);
          }
        }
        if (v66.statics.length > 0) {
          let i69 = v66.statics.splice(0);
          i69.reverse();
          while (i69.length > 0) {
            let e69 = i69.pop()!;
            e69 = rebuiltTypeMember(e69, r);
            v66.statics.push(e69);
          }
        }
        m.jsClass = v66;
      }
      if (m.jsSource !== undefined) {
        let v70 = m.jsSource!;
        v70 = rebuiltStmt(v70, r);
        m.jsSource = v70;
      }
      break;
    case "function":
      if (m.typeParams.length > 0) {
        let i73 = m.typeParams.splice(0);
        i73.reverse();
        while (i73.length > 0) {
          let e73 = i73.pop()!;
          e73 = rebuiltTypeParam(e73, r);
          m.typeParams.push(e73);
        }
      }
      if (m.params.length > 0) {
        let i74 = m.params.splice(0);
        i74.reverse();
        while (i74.length > 0) {
          let e74 = i74.pop()!;
          e74 = rebuiltParam(e74, r);
          m.params.push(e74);
        }
      }
      if (m.returnType !== undefined) {
        let o75 = m.returnType!;
        o75 = rebuiltTypeNode(o75, r);
        m.returnType = o75;
      }
      if (m.throws !== undefined) {
        let v76 = m.throws!;
        v76 = rebuiltTypeNode(v76, r);
        m.throws = v76;
      }
      if (m.body !== undefined) {
        let o77 = m.body!;
        const l78 = r.currentList(m.id, "body");
        if (l78 !== undefined) o77 = l78;
        rebuiltStmts(o77, r);
        m.body = o77;
      }
      if (m.decorators !== undefined) {
        let v79 = m.decorators!;
        if (v79.length > 0) {
          let i80 = v79.splice(0);
          i80.reverse();
          while (i80.length > 0) {
            let e80 = i80.pop()!;
            e80 = rebuiltExpr(e80, r);
            v79.push(e80);
          }
        }
        m.decorators = v79;
      }
      if (m.js !== undefined) {
        let v81 = m.js!;
        v81 = rebuiltJsName(v81, r);
        m.js = v81;
      }
      if (m.marks !== undefined) {
        let v94 = m.marks!;
        if (v94.length > 0) {
          let i95 = v94.splice(0);
          i95.reverse();
          while (i95.length > 0) {
            let e95 = i95.pop()!;
            e95 = rebuiltExpr(e95, r);
            v94.push(e95);
          }
        }
        m.marks = v94;
      }
      break;
    case "class":
      if (m.decorators.length > 0) {
        let i97 = m.decorators.splice(0);
        i97.reverse();
        while (i97.length > 0) {
          let e97 = i97.pop()!;
          e97 = rebuiltExpr(e97, r);
          m.decorators.push(e97);
        }
      }
      if (m.typeParams.length > 0) {
        let i98 = m.typeParams.splice(0);
        i98.reverse();
        while (i98.length > 0) {
          let e98 = i98.pop()!;
          e98 = rebuiltTypeParam(e98, r);
          m.typeParams.push(e98);
        }
      }
      if (m.extends !== undefined) {
        let o99 = m.extends!;
        o99 = rebuiltExpr(o99, r);
        m.extends = o99;
      }
      if (m.implements.length > 0) {
        let i100 = m.implements.splice(0);
        i100.reverse();
        while (i100.length > 0) {
          let e100 = i100.pop()!;
          e100 = rebuiltTypeNode(e100, r);
          m.implements.push(e100);
        }
      }
      if (m.members.length > 0) {
        let i101 = m.members.splice(0);
        i101.reverse();
        while (i101.length > 0) {
          let e101 = i101.pop()!;
          e101 = rebuiltClassMember(e101, r);
          m.members.push(e101);
        }
      }
      if (m.marks !== undefined) {
        let v105 = m.marks!;
        if (v105.length > 0) {
          let i106 = v105.splice(0);
          i106.reverse();
          while (i106.length > 0) {
            let e106 = i106.pop()!;
            e106 = rebuiltExpr(e106, r);
            v105.push(e106);
          }
        }
        m.marks = v105;
      }
      break;
  }
  return m;
}

export function rebuiltTupleElement(n: TupleElement, r: Ref<Replacements>): TupleElement {
  let m = r.currentTupleElement(n);
  m.type = rebuiltTypeNode(m.type, r);
  return m;
}

export function rebuiltTypeMember(n: TypeMember, r: Ref<Replacements>): TypeMember {
  let m = r.currentTypeMember(n);
  switch (m.kind) {
    case "property":
      m.name = rebuiltOneOf2(m.name, r);
      if (m.type !== undefined) {
        let o1 = m.type!;
        o1 = rebuiltTypeNode(o1, r);
        m.type = o1;
      }
      break;
    case "method":
      m.name = rebuiltOneOf2(m.name, r);
      if (m.typeParams.length > 0) {
        let i3 = m.typeParams.splice(0);
        i3.reverse();
        while (i3.length > 0) {
          let e3 = i3.pop()!;
          e3 = rebuiltTypeParam(e3, r);
          m.typeParams.push(e3);
        }
      }
      if (m.params.length > 0) {
        let i4 = m.params.splice(0);
        i4.reverse();
        while (i4.length > 0) {
          let e4 = i4.pop()!;
          e4 = rebuiltParam(e4, r);
          m.params.push(e4);
        }
      }
      if (m.returns !== undefined) {
        let o5 = m.returns!;
        o5 = rebuiltTypeNode(o5, r);
        m.returns = o5;
      }
      if (m.throws !== undefined) {
        let v6 = m.throws!;
        v6 = rebuiltTypeNode(v6, r);
        m.throws = v6;
      }
      break;
    case "call":
      if (m.typeParams.length > 0) {
        let i9 = m.typeParams.splice(0);
        i9.reverse();
        while (i9.length > 0) {
          let e9 = i9.pop()!;
          e9 = rebuiltTypeParam(e9, r);
          m.typeParams.push(e9);
        }
      }
      if (m.params.length > 0) {
        let i10 = m.params.splice(0);
        i10.reverse();
        while (i10.length > 0) {
          let e10 = i10.pop()!;
          e10 = rebuiltParam(e10, r);
          m.params.push(e10);
        }
      }
      if (m.returns !== undefined) {
        let o11 = m.returns!;
        o11 = rebuiltTypeNode(o11, r);
        m.returns = o11;
      }
      break;
    case "construct":
      if (m.typeParams.length > 0) {
        let i12 = m.typeParams.splice(0);
        i12.reverse();
        while (i12.length > 0) {
          let e12 = i12.pop()!;
          e12 = rebuiltTypeParam(e12, r);
          m.typeParams.push(e12);
        }
      }
      if (m.params.length > 0) {
        let i13 = m.params.splice(0);
        i13.reverse();
        while (i13.length > 0) {
          let e13 = i13.pop()!;
          e13 = rebuiltParam(e13, r);
          m.params.push(e13);
        }
      }
      if (m.returns !== undefined) {
        let o14 = m.returns!;
        o14 = rebuiltTypeNode(o14, r);
        m.returns = o14;
      }
      break;
    case "index":
      if (m.params.length > 0) {
        let i15 = m.params.splice(0);
        i15.reverse();
        while (i15.length > 0) {
          let e15 = i15.pop()!;
          e15 = rebuiltParam(e15, r);
          m.params.push(e15);
        }
      }
      m.type = rebuiltTypeNode(m.type, r);
      break;
    case "get":
      m.name = rebuiltOneOf2(m.name, r);
      if (m.params.length > 0) {
        let i16 = m.params.splice(0);
        i16.reverse();
        while (i16.length > 0) {
          let e16 = i16.pop()!;
          e16 = rebuiltParam(e16, r);
          m.params.push(e16);
        }
      }
      if (m.returns !== undefined) {
        let o17 = m.returns!;
        o17 = rebuiltTypeNode(o17, r);
        m.returns = o17;
      }
      break;
    case "set":
      m.name = rebuiltOneOf2(m.name, r);
      if (m.params.length > 0) {
        let i18 = m.params.splice(0);
        i18.reverse();
        while (i18.length > 0) {
          let e18 = i18.pop()!;
          e18 = rebuiltParam(e18, r);
          m.params.push(e18);
        }
      }
      if (m.returns !== undefined) {
        let o19 = m.returns!;
        o19 = rebuiltTypeNode(o19, r);
        m.returns = o19;
      }
      break;
  }
  return m;
}

export function rebuiltObjectProp(n: ObjectProp, r: Ref<Replacements>): ObjectProp {
  let m = r.currentObjectProp(n);
  switch (m.kind) {
    case "property":
      m.key = rebuiltOneOf2(m.key, r);
      m.value = rebuiltExpr(m.value, r);
      break;
    case "shorthand":
      if (m.default !== undefined) {
        let o1 = m.default!;
        o1 = rebuiltExpr(o1, r);
        m.default = o1;
      }
      break;
    case "spread":
      m.value = rebuiltExpr(m.value, r);
      break;
    case "method":
      m.key = rebuiltOneOf2(m.key, r);
      if (m.typeParams.length > 0) {
        let i2 = m.typeParams.splice(0);
        i2.reverse();
        while (i2.length > 0) {
          let e2 = i2.pop()!;
          e2 = rebuiltTypeParam(e2, r);
          m.typeParams.push(e2);
        }
      }
      if (m.params.length > 0) {
        let i3 = m.params.splice(0);
        i3.reverse();
        while (i3.length > 0) {
          let e3 = i3.pop()!;
          e3 = rebuiltParam(e3, r);
          m.params.push(e3);
        }
      }
      if (m.returnType !== undefined) {
        let o4 = m.returnType!;
        o4 = rebuiltTypeNode(o4, r);
        m.returnType = o4;
      }
      const l5 = r.currentList(m.id, "body");
      if (l5 !== undefined) m.body = l5;
      rebuiltStmts(m.body, r);
      break;
    case "get":
      m.key = rebuiltOneOf2(m.key, r);
      if (m.params.length > 0) {
        let i6 = m.params.splice(0);
        i6.reverse();
        while (i6.length > 0) {
          let e6 = i6.pop()!;
          e6 = rebuiltParam(e6, r);
          m.params.push(e6);
        }
      }
      if (m.returnType !== undefined) {
        let o7 = m.returnType!;
        o7 = rebuiltTypeNode(o7, r);
        m.returnType = o7;
      }
      const l8 = r.currentList(m.id, "body");
      if (l8 !== undefined) m.body = l8;
      rebuiltStmts(m.body, r);
      break;
    case "set":
      m.key = rebuiltOneOf2(m.key, r);
      if (m.params.length > 0) {
        let i9 = m.params.splice(0);
        i9.reverse();
        while (i9.length > 0) {
          let e9 = i9.pop()!;
          e9 = rebuiltParam(e9, r);
          m.params.push(e9);
        }
      }
      if (m.returnType !== undefined) {
        let o10 = m.returnType!;
        o10 = rebuiltTypeNode(o10, r);
        m.returnType = o10;
      }
      const l11 = r.currentList(m.id, "body");
      if (l11 !== undefined) m.body = l11;
      rebuiltStmts(m.body, r);
      break;
  }
  return m;
}

export function rebuiltClassNode(n: ClassNode, r: Ref<Replacements>): ClassNode {
  let m = r.currentClassNode(n);
  if (m.decorators.length > 0) {
    let i2 = m.decorators.splice(0);
    i2.reverse();
    while (i2.length > 0) {
      let e2 = i2.pop()!;
      e2 = rebuiltExpr(e2, r);
      m.decorators.push(e2);
    }
  }
  if (m.typeParams.length > 0) {
    let i3 = m.typeParams.splice(0);
    i3.reverse();
    while (i3.length > 0) {
      let e3 = i3.pop()!;
      e3 = rebuiltTypeParam(e3, r);
      m.typeParams.push(e3);
    }
  }
  if (m.extends !== undefined) {
    let o4 = m.extends!;
    o4 = rebuiltExpr(o4, r);
    m.extends = o4;
  }
  if (m.implements.length > 0) {
    let i5 = m.implements.splice(0);
    i5.reverse();
    while (i5.length > 0) {
      let e5 = i5.pop()!;
      e5 = rebuiltTypeNode(e5, r);
      m.implements.push(e5);
    }
  }
  if (m.members.length > 0) {
    let i6 = m.members.splice(0);
    i6.reverse();
    while (i6.length > 0) {
      let e6 = i6.pop()!;
      e6 = rebuiltClassMember(e6, r);
      m.members.push(e6);
    }
  }
  if (m.marks !== undefined) {
    let v10 = m.marks!;
    if (v10.length > 0) {
      let i11 = v10.splice(0);
      i11.reverse();
      while (i11.length > 0) {
        let e11 = i11.pop()!;
        e11 = rebuiltExpr(e11, r);
        v10.push(e11);
      }
    }
    m.marks = v10;
  }
  return m;
}

export function rebuiltClassMember(n: ClassMember, r: Ref<Replacements>): ClassMember {
  let m = r.currentClassMember(n);
  switch (m.kind) {
    case "field":
      if (m.decorators.length > 0) {
        let i2 = m.decorators.splice(0);
        i2.reverse();
        while (i2.length > 0) {
          let e2 = i2.pop()!;
          e2 = rebuiltExpr(e2, r);
          m.decorators.push(e2);
        }
      }
      if (m.marks !== undefined) {
        let v4 = m.marks!;
        if (v4.length > 0) {
          let i5 = v4.splice(0);
          i5.reverse();
          while (i5.length > 0) {
            let e5 = i5.pop()!;
            e5 = rebuiltExpr(e5, r);
            v4.push(e5);
          }
        }
        m.marks = v4;
      }
      m.name = rebuiltOneOf2(m.name, r);
      if (m.type !== undefined) {
        let o6 = m.type!;
        o6 = rebuiltTypeNode(o6, r);
        m.type = o6;
      }
      if (m.init !== undefined) {
        let o7 = m.init!;
        o7 = rebuiltExpr(o7, r);
        m.init = o7;
      }
      break;
    case "method":
      if (m.decorators.length > 0) {
        let i9 = m.decorators.splice(0);
        i9.reverse();
        while (i9.length > 0) {
          let e9 = i9.pop()!;
          e9 = rebuiltExpr(e9, r);
          m.decorators.push(e9);
        }
      }
      if (m.marks !== undefined) {
        let v11 = m.marks!;
        if (v11.length > 0) {
          let i12 = v11.splice(0);
          i12.reverse();
          while (i12.length > 0) {
            let e12 = i12.pop()!;
            e12 = rebuiltExpr(e12, r);
            v11.push(e12);
          }
        }
        m.marks = v11;
      }
      m.name = rebuiltOneOf2(m.name, r);
      if (m.typeParams.length > 0) {
        let i13 = m.typeParams.splice(0);
        i13.reverse();
        while (i13.length > 0) {
          let e13 = i13.pop()!;
          e13 = rebuiltTypeParam(e13, r);
          m.typeParams.push(e13);
        }
      }
      if (m.params.length > 0) {
        let i14 = m.params.splice(0);
        i14.reverse();
        while (i14.length > 0) {
          let e14 = i14.pop()!;
          e14 = rebuiltParam(e14, r);
          m.params.push(e14);
        }
      }
      if (m.returnType !== undefined) {
        let o15 = m.returnType!;
        o15 = rebuiltTypeNode(o15, r);
        m.returnType = o15;
      }
      if (m.throws !== undefined) {
        let v16 = m.throws!;
        v16 = rebuiltTypeNode(v16, r);
        m.throws = v16;
      }
      if (m.body !== undefined) {
        let o17 = m.body!;
        const l18 = r.currentList(m.id, "body");
        if (l18 !== undefined) o17 = l18;
        rebuiltStmts(o17, r);
        m.body = o17;
      }
      break;
    case "constructor":
      if (m.decorators.length > 0) {
        let i23 = m.decorators.splice(0);
        i23.reverse();
        while (i23.length > 0) {
          let e23 = i23.pop()!;
          e23 = rebuiltExpr(e23, r);
          m.decorators.push(e23);
        }
      }
      if (m.marks !== undefined) {
        let v25 = m.marks!;
        if (v25.length > 0) {
          let i26 = v25.splice(0);
          i26.reverse();
          while (i26.length > 0) {
            let e26 = i26.pop()!;
            e26 = rebuiltExpr(e26, r);
            v25.push(e26);
          }
        }
        m.marks = v25;
      }
      if (m.params.length > 0) {
        let i27 = m.params.splice(0);
        i27.reverse();
        while (i27.length > 0) {
          let e27 = i27.pop()!;
          e27 = rebuiltParam(e27, r);
          m.params.push(e27);
        }
      }
      if (m.throws !== undefined) {
        let v28 = m.throws!;
        v28 = rebuiltTypeNode(v28, r);
        m.throws = v28;
      }
      if (m.body !== undefined) {
        let o29 = m.body!;
        const l30 = r.currentList(m.id, "body");
        if (l30 !== undefined) o29 = l30;
        rebuiltStmts(o29, r);
        m.body = o29;
      }
      break;
    case "get":
      if (m.decorators.length > 0) {
        let i32 = m.decorators.splice(0);
        i32.reverse();
        while (i32.length > 0) {
          let e32 = i32.pop()!;
          e32 = rebuiltExpr(e32, r);
          m.decorators.push(e32);
        }
      }
      if (m.marks !== undefined) {
        let v34 = m.marks!;
        if (v34.length > 0) {
          let i35 = v34.splice(0);
          i35.reverse();
          while (i35.length > 0) {
            let e35 = i35.pop()!;
            e35 = rebuiltExpr(e35, r);
            v34.push(e35);
          }
        }
        m.marks = v34;
      }
      m.name = rebuiltOneOf2(m.name, r);
      if (m.params.length > 0) {
        let i36 = m.params.splice(0);
        i36.reverse();
        while (i36.length > 0) {
          let e36 = i36.pop()!;
          e36 = rebuiltParam(e36, r);
          m.params.push(e36);
        }
      }
      if (m.returnType !== undefined) {
        let o37 = m.returnType!;
        o37 = rebuiltTypeNode(o37, r);
        m.returnType = o37;
      }
      if (m.throws !== undefined) {
        let v38 = m.throws!;
        v38 = rebuiltTypeNode(v38, r);
        m.throws = v38;
      }
      if (m.body !== undefined) {
        let o39 = m.body!;
        const l40 = r.currentList(m.id, "body");
        if (l40 !== undefined) o39 = l40;
        rebuiltStmts(o39, r);
        m.body = o39;
      }
      break;
    case "set":
      if (m.decorators.length > 0) {
        let i42 = m.decorators.splice(0);
        i42.reverse();
        while (i42.length > 0) {
          let e42 = i42.pop()!;
          e42 = rebuiltExpr(e42, r);
          m.decorators.push(e42);
        }
      }
      if (m.marks !== undefined) {
        let v44 = m.marks!;
        if (v44.length > 0) {
          let i45 = v44.splice(0);
          i45.reverse();
          while (i45.length > 0) {
            let e45 = i45.pop()!;
            e45 = rebuiltExpr(e45, r);
            v44.push(e45);
          }
        }
        m.marks = v44;
      }
      m.name = rebuiltOneOf2(m.name, r);
      if (m.params.length > 0) {
        let i46 = m.params.splice(0);
        i46.reverse();
        while (i46.length > 0) {
          let e46 = i46.pop()!;
          e46 = rebuiltParam(e46, r);
          m.params.push(e46);
        }
      }
      if (m.returnType !== undefined) {
        let o47 = m.returnType!;
        o47 = rebuiltTypeNode(o47, r);
        m.returnType = o47;
      }
      if (m.throws !== undefined) {
        let v48 = m.throws!;
        v48 = rebuiltTypeNode(v48, r);
        m.throws = v48;
      }
      if (m.body !== undefined) {
        let o49 = m.body!;
        const l50 = r.currentList(m.id, "body");
        if (l50 !== undefined) o49 = l50;
        rebuiltStmts(o49, r);
        m.body = o49;
      }
      break;
    case "index":
      if (m.decorators.length > 0) {
        let i52 = m.decorators.splice(0);
        i52.reverse();
        while (i52.length > 0) {
          let e52 = i52.pop()!;
          e52 = rebuiltExpr(e52, r);
          m.decorators.push(e52);
        }
      }
      if (m.marks !== undefined) {
        let v54 = m.marks!;
        if (v54.length > 0) {
          let i55 = v54.splice(0);
          i55.reverse();
          while (i55.length > 0) {
            let e55 = i55.pop()!;
            e55 = rebuiltExpr(e55, r);
            v54.push(e55);
          }
        }
        m.marks = v54;
      }
      if (m.params.length > 0) {
        let i56 = m.params.splice(0);
        i56.reverse();
        while (i56.length > 0) {
          let e56 = i56.pop()!;
          e56 = rebuiltParam(e56, r);
          m.params.push(e56);
        }
      }
      m.type = rebuiltTypeNode(m.type, r);
      break;
    case "staticBlock":
      if (m.decorators.length > 0) {
        let i58 = m.decorators.splice(0);
        i58.reverse();
        while (i58.length > 0) {
          let e58 = i58.pop()!;
          e58 = rebuiltExpr(e58, r);
          m.decorators.push(e58);
        }
      }
      if (m.marks !== undefined) {
        let v60 = m.marks!;
        if (v60.length > 0) {
          let i61 = v60.splice(0);
          i61.reverse();
          while (i61.length > 0) {
            let e61 = i61.pop()!;
            e61 = rebuiltExpr(e61, r);
            v60.push(e61);
          }
        }
        m.marks = v60;
      }
      const l62 = r.currentList(m.id, "body");
      if (l62 !== undefined) m.body = l62;
      rebuiltStmts(m.body, r);
      break;
  }
  return m;
}

export function rebuiltParam(n: Param, r: Ref<Replacements>): Param {
  let m = r.currentParam(n);
  m.pattern = rebuiltPattern(m.pattern, r);
  if (m.type !== undefined) {
    let o1 = m.type!;
    o1 = rebuiltTypeNode(o1, r);
    m.type = o1;
  }
  if (m.default !== undefined) {
    let o2 = m.default!;
    o2 = rebuiltExpr(o2, r);
    m.default = o2;
  }
  if (m.decorators.length > 0) {
    let i4 = m.decorators.splice(0);
    i4.reverse();
    while (i4.length > 0) {
      let e4 = i4.pop()!;
      e4 = rebuiltExpr(e4, r);
      m.decorators.push(e4);
    }
  }
  return m;
}

export function rebuiltPattern(n: Pattern, r: Ref<Replacements>): Pattern {
  let m = r.currentPattern(n);
  switch (m.kind) {
    case "object":
      if (m.props.length > 0) {
        let i1 = m.props.splice(0);
        i1.reverse();
        while (i1.length > 0) {
          let e1 = i1.pop()!;
          e1 = rebuiltPatternProp(e1, r);
          m.props.push(e1);
        }
      }
      if (m.rest !== undefined) {
        let o2 = m.rest!;
        o2 = rebuiltPattern(o2, r);
        m.rest = o2;
      }
      break;
    case "array":
      if (m.elements.length > 0) {
        let i3 = m.elements.splice(0);
        i3.reverse();
        while (i3.length > 0) {
          const last = i3.pop();
          if (last === undefined) {
            m.elements.push(undefined);
          } else {
            let e3 = last!;
            e3 = rebuiltPattern(e3, r);
            m.elements.push(e3);
          }
        }
      }
      if (m.rest !== undefined) {
        let o4 = m.rest!;
        o4 = rebuiltPattern(o4, r);
        m.rest = o4;
      }
      break;
    case "default":
      m.target = rebuiltPattern(m.target, r);
      m.value = rebuiltExpr(m.value, r);
      break;
    case "expr":
      m.expr = rebuiltExpr(m.expr, r);
      break;
    case "literal":
      m.value = rebuiltExpr(m.value, r);
      break;
    case "range":
      m.low = rebuiltExpr(m.low, r);
      m.high = rebuiltExpr(m.high, r);
      break;
    case "template":
      if (m.holes.length > 0) {
        let i6 = m.holes.splice(0);
        i6.reverse();
        while (i6.length > 0) {
          let e6 = i6.pop()!;
          e6 = rebuiltPattern(e6, r);
          m.holes.push(e6);
        }
      }
      break;
    case "regex":
      m.value = rebuiltExpr(m.value, r);
      if (m.holes.length > 0) {
        let i7 = m.holes.splice(0);
        i7.reverse();
        while (i7.length > 0) {
          let e7 = i7.pop()!;
          e7 = rebuiltPattern(e7, r);
          m.holes.push(e7);
        }
      }
      break;
    case "typed":
      m.target = rebuiltPattern(m.target, r);
      m.type = rebuiltTypeNode(m.type, r);
      break;
    case "at":
      m.target = rebuiltPattern(m.target, r);
      m.pattern = rebuiltPattern(m.pattern, r);
      break;
    case "variant":
      if (m.args !== undefined) {
        let o8 = m.args!;
        if (o8.length > 0) {
          let i9 = o8.splice(0);
          i9.reverse();
          while (i9.length > 0) {
            let e9 = i9.pop()!;
            e9 = rebuiltPattern(e9, r);
            o8.push(e9);
          }
        }
        m.args = o8;
      }
      break;
    case "or":
      if (m.patterns.length > 0) {
        let i10 = m.patterns.splice(0);
        i10.reverse();
        while (i10.length > 0) {
          let e10 = i10.pop()!;
          e10 = rebuiltPattern(e10, r);
          m.patterns.push(e10);
        }
      }
      break;
  }
  return m;
}

export function rebuiltMatchArm(n: MatchArm, r: Ref<Replacements>): MatchArm {
  let m = r.currentMatchArm(n);
  m.pattern = rebuiltPattern(m.pattern, r);
  if (m.guard !== undefined) {
    let o1 = m.guard!;
    o1 = rebuiltExpr(o1, r);
    m.guard = o1;
  }
  m.body = rebuiltOneOf3(m.body, r);
  return m;
}

export function rebuiltPatternProp(n: PatternProp, r: Ref<Replacements>): PatternProp {
  let m = r.currentPatternProp(n);
  m.key = rebuiltOneOf2(m.key, r);
  m.value = rebuiltPattern(m.value, r);
  return m;
}

export function rebuiltSpecifier(n: Specifier, r: Ref<Replacements>): Specifier {
  let m = r.currentSpecifier(n);
  return m;
}

export function rebuiltEnumMember(n: EnumMember, r: Ref<Replacements>): EnumMember {
  let m = r.currentEnumMember(n);
  if (m.init !== undefined) {
    let o1 = m.init!;
    o1 = rebuiltExpr(o1, r);
    m.init = o1;
  }
  if (m.payload !== undefined) {
    let o2 = m.payload!;
    if (o2.length > 0) {
      let i3 = o2.splice(0);
      i3.reverse();
      while (i3.length > 0) {
        let e3 = i3.pop()!;
        e3 = rebuiltTypeNode(e3, r);
        o2.push(e3);
      }
    }
    m.payload = o2;
  }
  return m;
}

export function rebuiltSwitchCase(n: SwitchCase, r: Ref<Replacements>): SwitchCase {
  let m = r.currentSwitchCase(n);
  if (m.test !== undefined) {
    let o1 = m.test!;
    o1 = rebuiltExpr(o1, r);
    m.test = o1;
  }
  const l2 = r.currentList(m.id, "body");
  if (l2 !== undefined) m.body = l2;
  rebuiltStmts(m.body, r);
  return m;
}

export function rebuiltDeclarator(n: Declarator, r: Ref<Replacements>): Declarator {
  let m = r.currentDeclarator(n);
  m.target = rebuiltPattern(m.target, r);
  if (m.type !== undefined) {
    let o1 = m.type!;
    o1 = rebuiltTypeNode(o1, r);
    m.type = o1;
  }
  if (m.init !== undefined) {
    let o2 = m.init!;
    o2 = rebuiltExpr(o2, r);
    m.init = o2;
  }
  return m;
}

export function rebuiltTypeParam(n: TypeParam, r: Ref<Replacements>): TypeParam {
  let m = r.currentTypeParam(n);
  if (m.constraint !== undefined) {
    let o1 = m.constraint!;
    o1 = rebuiltTypeNode(o1, r);
    m.constraint = o1;
  }
  if (m.default !== undefined) {
    let o2 = m.default!;
    o2 = rebuiltTypeNode(o2, r);
    m.default = o2;
  }
  return m;
}

export function rebuiltTypeAlias(n: TypeAlias, r: Ref<Replacements>): TypeAlias {
  let m = r.currentTypeAlias(n);
  switch (m.kind) {
    case "typeAlias":
      if (m.typeParams.length > 0) {
        let i1 = m.typeParams.splice(0);
        i1.reverse();
        while (i1.length > 0) {
          let e1 = i1.pop()!;
          e1 = rebuiltTypeParam(e1, r);
          m.typeParams.push(e1);
        }
      }
      m.type = rebuiltTypeNode(m.type, r);
      if (m.decorators !== undefined) {
        let v2 = m.decorators!;
        if (v2.length > 0) {
          let i3 = v2.splice(0);
          i3.reverse();
          while (i3.length > 0) {
            let e3 = i3.pop()!;
            e3 = rebuiltExpr(e3, r);
            v2.push(e3);
          }
        }
        m.decorators = v2;
      }
      if (m.js !== undefined) {
        let v4 = m.js!;
        v4 = rebuiltJsName(v4, r);
        m.js = v4;
      }
      break;
  }
  return m;
}

export function rebuiltInterface(n: Interface, r: Ref<Replacements>): Interface {
  let m = r.currentInterface(n);
  switch (m.kind) {
    case "interface":
      if (m.typeParams.length > 0) {
        let i1 = m.typeParams.splice(0);
        i1.reverse();
        while (i1.length > 0) {
          let e1 = i1.pop()!;
          e1 = rebuiltTypeParam(e1, r);
          m.typeParams.push(e1);
        }
      }
      if (m.extends.length > 0) {
        let i2 = m.extends.splice(0);
        i2.reverse();
        while (i2.length > 0) {
          let e2 = i2.pop()!;
          e2 = rebuiltTypeNode(e2, r);
          m.extends.push(e2);
        }
      }
      if (m.members.length > 0) {
        let i3 = m.members.splice(0);
        i3.reverse();
        while (i3.length > 0) {
          let e3 = i3.pop()!;
          e3 = rebuiltTypeMember(e3, r);
          m.members.push(e3);
        }
      }
      if (m.decorators !== undefined) {
        let v4 = m.decorators!;
        if (v4.length > 0) {
          let i5 = v4.splice(0);
          i5.reverse();
          while (i5.length > 0) {
            let e5 = i5.pop()!;
            e5 = rebuiltExpr(e5, r);
            v4.push(e5);
          }
        }
        m.decorators = v4;
      }
      if (m.js !== undefined) {
        let v6 = m.js!;
        v6 = rebuiltJsName(v6, r);
        m.js = v6;
      }
      if (m.jsClass !== undefined) {
        let v7 = m.jsClass!;
        if (v7.constructors.length > 0) {
          let i8 = v7.constructors.splice(0);
          i8.reverse();
          while (i8.length > 0) {
            let e8 = i8.pop()!;
            if (e8.length > 0) {
              let i9 = e8.splice(0);
              i9.reverse();
              while (i9.length > 0) {
                let e9 = i9.pop()!;
                e9 = rebuiltParam(e9, r);
                e8.push(e9);
              }
            }
            v7.constructors.push(e8);
          }
        }
        if (v7.statics.length > 0) {
          let i10 = v7.statics.splice(0);
          i10.reverse();
          while (i10.length > 0) {
            let e10 = i10.pop()!;
            e10 = rebuiltTypeMember(e10, r);
            v7.statics.push(e10);
          }
        }
        m.jsClass = v7;
      }
      if (m.jsSource !== undefined) {
        let v11 = m.jsSource!;
        v11 = rebuiltStmt(v11, r);
        m.jsSource = v11;
      }
      break;
  }
  return m;
}

export function rebuiltJsName(n: JsName, r: Ref<Replacements>): JsName {
  let m = n;
  if (m.overloads !== undefined) {
    let v2 = m.overloads!;
    if (v2.length > 0) {
      let i3 = v2.splice(0);
      i3.reverse();
      while (i3.length > 0) {
        let e3 = i3.pop()!;
        e3 = rebuiltFunc(e3, r);
        v2.push(e3);
      }
    }
    m.overloads = v2;
  }
  return m;
}

export function rebuiltFunc(n: Func, r: Ref<Replacements>): Func {
  let m = r.currentFunc(n);
  switch (m.kind) {
    case "function":
      if (m.typeParams.length > 0) {
        let i2 = m.typeParams.splice(0);
        i2.reverse();
        while (i2.length > 0) {
          let e2 = i2.pop()!;
          e2 = rebuiltTypeParam(e2, r);
          m.typeParams.push(e2);
        }
      }
      if (m.params.length > 0) {
        let i3 = m.params.splice(0);
        i3.reverse();
        while (i3.length > 0) {
          let e3 = i3.pop()!;
          e3 = rebuiltParam(e3, r);
          m.params.push(e3);
        }
      }
      if (m.returnType !== undefined) {
        let o4 = m.returnType!;
        o4 = rebuiltTypeNode(o4, r);
        m.returnType = o4;
      }
      if (m.throws !== undefined) {
        let v5 = m.throws!;
        v5 = rebuiltTypeNode(v5, r);
        m.throws = v5;
      }
      if (m.body !== undefined) {
        let o6 = m.body!;
        const l7 = r.currentList(m.id, "body");
        if (l7 !== undefined) o6 = l7;
        rebuiltStmts(o6, r);
        m.body = o6;
      }
      if (m.decorators !== undefined) {
        let v8 = m.decorators!;
        if (v8.length > 0) {
          let i9 = v8.splice(0);
          i9.reverse();
          while (i9.length > 0) {
            let e9 = i9.pop()!;
            e9 = rebuiltExpr(e9, r);
            v8.push(e9);
          }
        }
        m.decorators = v8;
      }
      if (m.js !== undefined) {
        let v10 = m.js!;
        v10 = rebuiltJsName(v10, r);
        m.js = v10;
      }
      if (m.marks !== undefined) {
        let v23 = m.marks!;
        if (v23.length > 0) {
          let i24 = v23.splice(0);
          i24.reverse();
          while (i24.length > 0) {
            let e24 = i24.pop()!;
            e24 = rebuiltExpr(e24, r);
            v23.push(e24);
          }
        }
        m.marks = v23;
      }
      break;
  }
  return m;
}

export function rebuiltStmts(n: Mut<Stmt[]>, r: Ref<Replacements>): void {
  if (r.isEmpty() || n.length === 0) return;
  let a = n.splice(0);
  a.reverse();
  while (a.length > 0) {
    n.push(rebuiltStmt(a.pop()!, r));
  }
}

// Expr | Stmt[]
export function rebuiltOneOf0(n: Expr | Stmt[], r: Ref<Replacements>): Expr | Stmt[] {
  if (Array.isArray(n)) {
    rebuiltStmts(n, r);
    return n;
  }
  return rebuiltExpr(n, r) as Expr | Stmt[];
}

// Stmt | Pattern
export function rebuiltOneOf1(n: Stmt | Pattern, r: Ref<Replacements>): Stmt | Pattern {
  switch (n.kind) {
    case "expr":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "let":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "return":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "if":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "while":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "doWhile":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "switch":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "labeled":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "break":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "continue":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "throw":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "try":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "for":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "forIn":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "forOf":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "block":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "empty":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "debugger":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "enum":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "namespace":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "declare":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "comptime":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "unsafe":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "import":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "importEquals":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "export":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "exportDefault":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "exportNamed":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "exportAll":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "exportAssign":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "exportAsNamespace":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "typeAlias":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "interface":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "function":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "class":
      return rebuiltStmt(n, r) as Stmt | Pattern;
    case "ident":
      return rebuiltPattern(n, r) as Stmt | Pattern;
    case "object":
      return rebuiltPattern(n, r) as Stmt | Pattern;
    case "array":
      return rebuiltPattern(n, r) as Stmt | Pattern;
    case "default":
      return rebuiltPattern(n, r) as Stmt | Pattern;
    case "wildcard":
      return rebuiltPattern(n, r) as Stmt | Pattern;
    case "literal":
      return rebuiltPattern(n, r) as Stmt | Pattern;
    case "range":
      return rebuiltPattern(n, r) as Stmt | Pattern;
    case "template":
      return rebuiltPattern(n, r) as Stmt | Pattern;
    case "regex":
      return rebuiltPattern(n, r) as Stmt | Pattern;
    case "typed":
      return rebuiltPattern(n, r) as Stmt | Pattern;
    case "at":
      return rebuiltPattern(n, r) as Stmt | Pattern;
    case "variant":
      return rebuiltPattern(n, r) as Stmt | Pattern;
    case "or":
      return rebuiltPattern(n, r) as Stmt | Pattern;
  }
  return n;
}

// PropertyName
export function rebuiltOneOf2(n: PropertyName, r: Ref<Replacements>): PropertyName {
  if (typeof n === "string") return n;
  return rebuiltExpr(n, r) as PropertyName;
}

// Expr | Extract<Stmt, { kind: "block" }>
export function rebuiltOneOf3(n: Expr | Extract<Stmt, { kind: "block" }>, r: Ref<Replacements>): Expr | Extract<Stmt, { kind: "block" }> {
  switch (n.kind) {
    case "int":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "float":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "bigint":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "null":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "this":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "super":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "regex":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "template":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "tagged":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "bool":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "string":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "ident":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "spread":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "array":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "object":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "function":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "arrow":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "member":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "index":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "call":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "new":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "instantiation":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "meta":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "import":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "nonNull":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "throw":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "class":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "privateName":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "unary":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "update":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "binary":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "conditional":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "assign":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "pipe":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "topic":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "match":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "comptime":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "unsafe":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "destructure":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "sequence":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "yield":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "as":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "satisfies":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "matches":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "matchesPattern":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "assertion":
      return rebuiltExpr(n, r) as Expr | Extract<Stmt, { kind: "block" }>;
    case "block":
      const block = rebuiltStmt(n, r);
      if (block.kind !== "block") panic("internal error: a match arm's block became another statement");
      return block;
  }
  return n;
}

export function withIdExpr(n: Expr, id: usize, by: i64, at?: [usize, usize]): Expr {
  switch (n.kind) {
    case "int":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "float":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "bigint":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "null":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "this":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "super":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "regex":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "template":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "tagged":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "bool":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "string":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "ident":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "spread":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "array":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "object":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "function":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "arrow":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "member":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "index":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "call":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "new":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "instantiation":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "meta":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "import":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "nonNull":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "throw":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "class":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "privateName":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "unary":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "update":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "binary":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "conditional":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "assign":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "pipe":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "topic":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "match":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "comptime":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "unsafe":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "destructure":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "sequence":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "yield":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "as":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "satisfies":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "matches":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "matchesPattern":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "assertion":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    default:
      return n;
  }
}

export function idOfExpr(n: Ref<Expr>): usize {
  switch (n.kind) {
    case "int":
      return n.id;
    case "float":
      return n.id;
    case "bigint":
      return n.id;
    case "null":
      return n.id;
    case "this":
      return n.id;
    case "super":
      return n.id;
    case "regex":
      return n.id;
    case "template":
      return n.id;
    case "tagged":
      return n.id;
    case "bool":
      return n.id;
    case "string":
      return n.id;
    case "ident":
      return n.id;
    case "spread":
      return n.id;
    case "array":
      return n.id;
    case "object":
      return n.id;
    case "function":
      return n.id;
    case "arrow":
      return n.id;
    case "member":
      return n.id;
    case "index":
      return n.id;
    case "call":
      return n.id;
    case "new":
      return n.id;
    case "instantiation":
      return n.id;
    case "meta":
      return n.id;
    case "import":
      return n.id;
    case "nonNull":
      return n.id;
    case "throw":
      return n.id;
    case "class":
      return n.id;
    case "privateName":
      return n.id;
    case "unary":
      return n.id;
    case "update":
      return n.id;
    case "binary":
      return n.id;
    case "conditional":
      return n.id;
    case "assign":
      return n.id;
    case "pipe":
      return n.id;
    case "topic":
      return n.id;
    case "match":
      return n.id;
    case "comptime":
      return n.id;
    case "unsafe":
      return n.id;
    case "destructure":
      return n.id;
    case "sequence":
      return n.id;
    case "yield":
      return n.id;
    case "as":
      return n.id;
    case "satisfies":
      return n.id;
    case "matches":
      return n.id;
    case "matchesPattern":
      return n.id;
    default:
      return n.id;
  }
}

export function markExpr(n: Ref<Expr>): [usize, usize] {
  switch (n.kind) {
    case "int":
      return [n.id, n.start * 1048576 + n.end];
    case "float":
      return [n.id, n.start * 1048576 + n.end];
    case "bigint":
      return [n.id, n.start * 1048576 + n.end];
    case "null":
      return [n.id, n.start * 1048576 + n.end];
    case "this":
      return [n.id, n.start * 1048576 + n.end];
    case "super":
      return [n.id, n.start * 1048576 + n.end];
    case "regex":
      return [n.id, n.start * 1048576 + n.end];
    case "template":
      return [n.id, n.start * 1048576 + n.end];
    case "tagged":
      return [n.id, n.start * 1048576 + n.end];
    case "bool":
      return [n.id, n.start * 1048576 + n.end];
    case "string":
      return [n.id, n.start * 1048576 + n.end];
    case "ident":
      return [n.id, n.start * 1048576 + n.end];
    case "spread":
      return [n.id, n.start * 1048576 + n.end];
    case "array":
      return [n.id, n.start * 1048576 + n.end];
    case "object":
      return [n.id, n.start * 1048576 + n.end];
    case "function":
      return [n.id, n.start * 1048576 + n.end];
    case "arrow":
      return [n.id, n.start * 1048576 + n.end];
    case "member":
      return [n.id, n.start * 1048576 + n.end];
    case "index":
      return [n.id, n.start * 1048576 + n.end];
    case "call":
      return [n.id, n.start * 1048576 + n.end];
    case "new":
      return [n.id, n.start * 1048576 + n.end];
    case "instantiation":
      return [n.id, n.start * 1048576 + n.end];
    case "meta":
      return [n.id, n.start * 1048576 + n.end];
    case "import":
      return [n.id, n.start * 1048576 + n.end];
    case "nonNull":
      return [n.id, n.start * 1048576 + n.end];
    case "throw":
      return [n.id, n.start * 1048576 + n.end];
    case "class":
      return [n.id, n.start * 1048576 + n.end];
    case "privateName":
      return [n.id, n.start * 1048576 + n.end];
    case "unary":
      return [n.id, n.start * 1048576 + n.end];
    case "update":
      return [n.id, n.start * 1048576 + n.end];
    case "binary":
      return [n.id, n.start * 1048576 + n.end];
    case "conditional":
      return [n.id, n.start * 1048576 + n.end];
    case "assign":
      return [n.id, n.start * 1048576 + n.end];
    case "pipe":
      return [n.id, n.start * 1048576 + n.end];
    case "topic":
      return [n.id, n.start * 1048576 + n.end];
    case "match":
      return [n.id, n.start * 1048576 + n.end];
    case "comptime":
      return [n.id, n.start * 1048576 + n.end];
    case "unsafe":
      return [n.id, n.start * 1048576 + n.end];
    case "destructure":
      return [n.id, n.start * 1048576 + n.end];
    case "sequence":
      return [n.id, n.start * 1048576 + n.end];
    case "yield":
      return [n.id, n.start * 1048576 + n.end];
    case "as":
      return [n.id, n.start * 1048576 + n.end];
    case "satisfies":
      return [n.id, n.start * 1048576 + n.end];
    case "matches":
      return [n.id, n.start * 1048576 + n.end];
    case "matchesPattern":
      return [n.id, n.start * 1048576 + n.end];
    default:
      return [n.id, n.start * 1048576 + n.end];
  }
}

export function withIdTypeNode(n: TypeNode, id: usize, by: i64, at?: [usize, usize]): TypeNode {
  switch (n.kind) {
    case "ref":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "literal":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "array":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "tuple":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "object":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "function":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "union":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "intersection":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "operator":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "indexed":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "query":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "import":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "conditional":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "infer":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "template":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "mapped":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "predicate":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    default:
      return n;
  }
}

export function idOfTypeNode(n: Ref<TypeNode>): usize {
  switch (n.kind) {
    case "ref":
      return n.id;
    case "literal":
      return n.id;
    case "array":
      return n.id;
    case "tuple":
      return n.id;
    case "object":
      return n.id;
    case "function":
      return n.id;
    case "union":
      return n.id;
    case "intersection":
      return n.id;
    case "operator":
      return n.id;
    case "indexed":
      return n.id;
    case "query":
      return n.id;
    case "import":
      return n.id;
    case "conditional":
      return n.id;
    case "infer":
      return n.id;
    case "template":
      return n.id;
    case "mapped":
      return n.id;
    default:
      return n.id;
  }
}

export function markTypeNode(n: Ref<TypeNode>): [usize, usize] {
  switch (n.kind) {
    case "ref":
      return [n.id, n.start * 1048576 + n.end];
    case "literal":
      return [n.id, n.start * 1048576 + n.end];
    case "array":
      return [n.id, n.start * 1048576 + n.end];
    case "tuple":
      return [n.id, n.start * 1048576 + n.end];
    case "object":
      return [n.id, n.start * 1048576 + n.end];
    case "function":
      return [n.id, n.start * 1048576 + n.end];
    case "union":
      return [n.id, n.start * 1048576 + n.end];
    case "intersection":
      return [n.id, n.start * 1048576 + n.end];
    case "operator":
      return [n.id, n.start * 1048576 + n.end];
    case "indexed":
      return [n.id, n.start * 1048576 + n.end];
    case "query":
      return [n.id, n.start * 1048576 + n.end];
    case "import":
      return [n.id, n.start * 1048576 + n.end];
    case "conditional":
      return [n.id, n.start * 1048576 + n.end];
    case "infer":
      return [n.id, n.start * 1048576 + n.end];
    case "template":
      return [n.id, n.start * 1048576 + n.end];
    case "mapped":
      return [n.id, n.start * 1048576 + n.end];
    default:
      return [n.id, n.start * 1048576 + n.end];
  }
}

export function withIdStmt(n: Stmt, id: usize, by: i64, at?: [usize, usize]): Stmt {
  switch (n.kind) {
    case "expr":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "let":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "return":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "if":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "while":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "doWhile":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "switch":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "labeled":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "break":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "continue":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "throw":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "try":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "for":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "forIn":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "forOf":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "block":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "empty":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "debugger":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "enum":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "namespace":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "declare":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "comptime":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "unsafe":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "import":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "importEquals":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "export":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "exportDefault":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "exportNamed":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "exportAll":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "exportAssign":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "exportAsNamespace":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "typeAlias":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "interface":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "function":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "class":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    default:
      return n;
  }
}

export function idOfStmt(n: Ref<Stmt>): usize {
  switch (n.kind) {
    case "expr":
      return n.id;
    case "let":
      return n.id;
    case "return":
      return n.id;
    case "if":
      return n.id;
    case "while":
      return n.id;
    case "doWhile":
      return n.id;
    case "switch":
      return n.id;
    case "labeled":
      return n.id;
    case "break":
      return n.id;
    case "continue":
      return n.id;
    case "throw":
      return n.id;
    case "try":
      return n.id;
    case "for":
      return n.id;
    case "forIn":
      return n.id;
    case "forOf":
      return n.id;
    case "block":
      return n.id;
    case "empty":
      return n.id;
    case "debugger":
      return n.id;
    case "enum":
      return n.id;
    case "namespace":
      return n.id;
    case "declare":
      return n.id;
    case "comptime":
      return n.id;
    case "unsafe":
      return n.id;
    case "import":
      return n.id;
    case "importEquals":
      return n.id;
    case "export":
      return n.id;
    case "exportDefault":
      return n.id;
    case "exportNamed":
      return n.id;
    case "exportAll":
      return n.id;
    case "exportAssign":
      return n.id;
    case "exportAsNamespace":
      return n.id;
    case "typeAlias":
      return n.id;
    case "interface":
      return n.id;
    case "function":
      return n.id;
    default:
      return n.id;
  }
}

export function markStmt(n: Ref<Stmt>): [usize, usize] {
  switch (n.kind) {
    case "expr":
      return [n.id, n.start * 1048576 + n.end];
    case "let":
      return [n.id, n.start * 1048576 + n.end];
    case "return":
      return [n.id, n.start * 1048576 + n.end];
    case "if":
      return [n.id, n.start * 1048576 + n.end];
    case "while":
      return [n.id, n.start * 1048576 + n.end];
    case "doWhile":
      return [n.id, n.start * 1048576 + n.end];
    case "switch":
      return [n.id, n.start * 1048576 + n.end];
    case "labeled":
      return [n.id, n.start * 1048576 + n.end];
    case "break":
      return [n.id, n.start * 1048576 + n.end];
    case "continue":
      return [n.id, n.start * 1048576 + n.end];
    case "throw":
      return [n.id, n.start * 1048576 + n.end];
    case "try":
      return [n.id, n.start * 1048576 + n.end];
    case "for":
      return [n.id, n.start * 1048576 + n.end];
    case "forIn":
      return [n.id, n.start * 1048576 + n.end];
    case "forOf":
      return [n.id, n.start * 1048576 + n.end];
    case "block":
      return [n.id, n.start * 1048576 + n.end];
    case "empty":
      return [n.id, n.start * 1048576 + n.end];
    case "debugger":
      return [n.id, n.start * 1048576 + n.end];
    case "enum":
      return [n.id, n.start * 1048576 + n.end];
    case "namespace":
      return [n.id, n.start * 1048576 + n.end];
    case "declare":
      return [n.id, n.start * 1048576 + n.end];
    case "comptime":
      return [n.id, n.start * 1048576 + n.end];
    case "unsafe":
      return [n.id, n.start * 1048576 + n.end];
    case "import":
      return [n.id, n.start * 1048576 + n.end];
    case "importEquals":
      return [n.id, n.start * 1048576 + n.end];
    case "export":
      return [n.id, n.start * 1048576 + n.end];
    case "exportDefault":
      return [n.id, n.start * 1048576 + n.end];
    case "exportNamed":
      return [n.id, n.start * 1048576 + n.end];
    case "exportAll":
      return [n.id, n.start * 1048576 + n.end];
    case "exportAssign":
      return [n.id, n.start * 1048576 + n.end];
    case "exportAsNamespace":
      return [n.id, n.start * 1048576 + n.end];
    case "typeAlias":
      return [n.id, n.start * 1048576 + n.end];
    case "interface":
      return [n.id, n.start * 1048576 + n.end];
    case "function":
      return [n.id, n.start * 1048576 + n.end];
    default:
      return [n.id, n.start * 1048576 + n.end];
  }
}

export function withIdTupleElement(n: TupleElement, id: usize, by: i64, at?: [usize, usize]): TupleElement {
  n.id = id;
  if (at !== undefined) {
    n.start = at[0];
    n.end = at[1];
  } else if (by !== 0) {
    n.start = ((n.start as i64) + by) as usize;
    n.end = ((n.end as i64) + by) as usize;
  }
  return n;
}

export function idOfTupleElement(n: Ref<TupleElement>): usize {
  return n.id;
}

export function markTupleElement(n: Ref<TupleElement>): [usize, usize] {
  return [n.id, n.start * 1048576 + n.end];
}

export function withIdTypeMember(n: TypeMember, id: usize, by: i64, at?: [usize, usize]): TypeMember {
  switch (n.kind) {
    case "property":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "method":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "call":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "construct":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "index":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "get":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "set":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    default:
      return n;
  }
}

export function idOfTypeMember(n: Ref<TypeMember>): usize {
  switch (n.kind) {
    case "property":
      return n.id;
    case "method":
      return n.id;
    case "call":
      return n.id;
    case "construct":
      return n.id;
    case "index":
      return n.id;
    case "get":
      return n.id;
    default:
      return n.id;
  }
}

export function markTypeMember(n: Ref<TypeMember>): [usize, usize] {
  switch (n.kind) {
    case "property":
      return [n.id, n.start * 1048576 + n.end];
    case "method":
      return [n.id, n.start * 1048576 + n.end];
    case "call":
      return [n.id, n.start * 1048576 + n.end];
    case "construct":
      return [n.id, n.start * 1048576 + n.end];
    case "index":
      return [n.id, n.start * 1048576 + n.end];
    case "get":
      return [n.id, n.start * 1048576 + n.end];
    default:
      return [n.id, n.start * 1048576 + n.end];
  }
}

export function withIdObjectProp(n: ObjectProp, id: usize, by: i64, at?: [usize, usize]): ObjectProp {
  switch (n.kind) {
    case "property":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "shorthand":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "spread":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "method":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "get":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "set":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    default:
      return n;
  }
}

export function idOfObjectProp(n: Ref<ObjectProp>): usize {
  switch (n.kind) {
    case "property":
      return n.id;
    case "shorthand":
      return n.id;
    case "spread":
      return n.id;
    case "method":
      return n.id;
    case "get":
      return n.id;
    default:
      return n.id;
  }
}

export function markObjectProp(n: Ref<ObjectProp>): [usize, usize] {
  switch (n.kind) {
    case "property":
      return [n.id, n.start * 1048576 + n.end];
    case "shorthand":
      return [n.id, n.start * 1048576 + n.end];
    case "spread":
      return [n.id, n.start * 1048576 + n.end];
    case "method":
      return [n.id, n.start * 1048576 + n.end];
    case "get":
      return [n.id, n.start * 1048576 + n.end];
    default:
      return [n.id, n.start * 1048576 + n.end];
  }
}

export function withIdClassNode(n: ClassNode, id: usize, by: i64, at?: [usize, usize]): ClassNode {
  n.id = id;
  if (at !== undefined) {
    n.start = at[0];
    n.end = at[1];
  } else if (by !== 0) {
    n.start = ((n.start as i64) + by) as usize;
    n.end = ((n.end as i64) + by) as usize;
  }
  return n;
}

export function idOfClassNode(n: Ref<ClassNode>): usize {
  return n.id;
}

export function markClassNode(n: Ref<ClassNode>): [usize, usize] {
  return [n.id, n.start * 1048576 + n.end];
}

export function withIdClassMember(n: ClassMember, id: usize, by: i64, at?: [usize, usize]): ClassMember {
  switch (n.kind) {
    case "field":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "method":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "constructor":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "get":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "set":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "index":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "staticBlock":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    default:
      return n;
  }
}

export function idOfClassMember(n: Ref<ClassMember>): usize {
  switch (n.kind) {
    case "field":
      return n.id;
    case "method":
      return n.id;
    case "constructor":
      return n.id;
    case "get":
      return n.id;
    case "set":
      return n.id;
    case "index":
      return n.id;
    default:
      return n.id;
  }
}

export function markClassMember(n: Ref<ClassMember>): [usize, usize] {
  switch (n.kind) {
    case "field":
      return [n.id, n.start * 1048576 + n.end];
    case "method":
      return [n.id, n.start * 1048576 + n.end];
    case "constructor":
      return [n.id, n.start * 1048576 + n.end];
    case "get":
      return [n.id, n.start * 1048576 + n.end];
    case "set":
      return [n.id, n.start * 1048576 + n.end];
    case "index":
      return [n.id, n.start * 1048576 + n.end];
    default:
      return [n.id, n.start * 1048576 + n.end];
  }
}

export function withIdParam(n: Param, id: usize, by: i64, at?: [usize, usize]): Param {
  n.id = id;
  if (at !== undefined) {
    n.start = at[0];
    n.end = at[1];
  } else if (by !== 0) {
    n.start = ((n.start as i64) + by) as usize;
    n.end = ((n.end as i64) + by) as usize;
  }
  return n;
}

export function idOfParam(n: Ref<Param>): usize {
  return n.id;
}

export function markParam(n: Ref<Param>): [usize, usize] {
  return [n.id, n.start * 1048576 + n.end];
}

export function withIdPattern(n: Pattern, id: usize, by: i64, at?: [usize, usize]): Pattern {
  switch (n.kind) {
    case "ident":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "object":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "array":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "default":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "expr":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "wildcard":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "literal":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "range":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "template":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "regex":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "typed":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "at":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "variant":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    case "or":
      n.id = id;
      if (at !== undefined) {
        n.start = at[0];
        n.end = at[1];
      } else if (by !== 0) {
        n.start = ((n.start as i64) + by) as usize;
        n.end = ((n.end as i64) + by) as usize;
      }
      return n;
    default:
      return n;
  }
}

export function idOfPattern(n: Ref<Pattern>): usize {
  switch (n.kind) {
    case "ident":
      return n.id;
    case "object":
      return n.id;
    case "array":
      return n.id;
    case "default":
      return n.id;
    case "expr":
      return n.id;
    case "wildcard":
      return n.id;
    case "literal":
      return n.id;
    case "range":
      return n.id;
    case "template":
      return n.id;
    case "regex":
      return n.id;
    case "typed":
      return n.id;
    case "at":
      return n.id;
    case "variant":
      return n.id;
    default:
      return n.id;
  }
}

export function markPattern(n: Ref<Pattern>): [usize, usize] {
  switch (n.kind) {
    case "ident":
      return [n.id, n.start * 1048576 + n.end];
    case "object":
      return [n.id, n.start * 1048576 + n.end];
    case "array":
      return [n.id, n.start * 1048576 + n.end];
    case "default":
      return [n.id, n.start * 1048576 + n.end];
    case "expr":
      return [n.id, n.start * 1048576 + n.end];
    case "wildcard":
      return [n.id, n.start * 1048576 + n.end];
    case "literal":
      return [n.id, n.start * 1048576 + n.end];
    case "range":
      return [n.id, n.start * 1048576 + n.end];
    case "template":
      return [n.id, n.start * 1048576 + n.end];
    case "regex":
      return [n.id, n.start * 1048576 + n.end];
    case "typed":
      return [n.id, n.start * 1048576 + n.end];
    case "at":
      return [n.id, n.start * 1048576 + n.end];
    case "variant":
      return [n.id, n.start * 1048576 + n.end];
    default:
      return [n.id, n.start * 1048576 + n.end];
  }
}

export function withIdMatchArm(n: MatchArm, id: usize, by: i64, at?: [usize, usize]): MatchArm {
  n.id = id;
  if (at !== undefined) {
    n.start = at[0];
    n.end = at[1];
  } else if (by !== 0) {
    n.start = ((n.start as i64) + by) as usize;
    n.end = ((n.end as i64) + by) as usize;
  }
  return n;
}

export function idOfMatchArm(n: Ref<MatchArm>): usize {
  return n.id;
}

export function markMatchArm(n: Ref<MatchArm>): [usize, usize] {
  return [n.id, n.start * 1048576 + n.end];
}

export function withIdPatternProp(n: PatternProp, id: usize, by: i64, at?: [usize, usize]): PatternProp {
  n.id = id;
  if (at !== undefined) {
    n.start = at[0];
    n.end = at[1];
  } else if (by !== 0) {
    n.start = ((n.start as i64) + by) as usize;
    n.end = ((n.end as i64) + by) as usize;
  }
  return n;
}

export function idOfPatternProp(n: Ref<PatternProp>): usize {
  return n.id;
}

export function markPatternProp(n: Ref<PatternProp>): [usize, usize] {
  return [n.id, n.start * 1048576 + n.end];
}

export function withIdSpecifier(n: Specifier, id: usize, by: i64, at?: [usize, usize]): Specifier {
  n.id = id;
  if (at !== undefined) {
    n.start = at[0];
    n.end = at[1];
  } else if (by !== 0) {
    n.start = ((n.start as i64) + by) as usize;
    n.end = ((n.end as i64) + by) as usize;
  }
  return n;
}

export function idOfSpecifier(n: Ref<Specifier>): usize {
  return n.id;
}

export function markSpecifier(n: Ref<Specifier>): [usize, usize] {
  return [n.id, n.start * 1048576 + n.end];
}

export function withIdEnumMember(n: EnumMember, id: usize, by: i64, at?: [usize, usize]): EnumMember {
  n.id = id;
  if (at !== undefined) {
    n.start = at[0];
    n.end = at[1];
  } else if (by !== 0) {
    n.start = ((n.start as i64) + by) as usize;
    n.end = ((n.end as i64) + by) as usize;
  }
  return n;
}

export function idOfEnumMember(n: Ref<EnumMember>): usize {
  return n.id;
}

export function markEnumMember(n: Ref<EnumMember>): [usize, usize] {
  return [n.id, n.start * 1048576 + n.end];
}

export function withIdSwitchCase(n: SwitchCase, id: usize, by: i64, at?: [usize, usize]): SwitchCase {
  n.id = id;
  if (at !== undefined) {
    n.start = at[0];
    n.end = at[1];
  } else if (by !== 0) {
    n.start = ((n.start as i64) + by) as usize;
    n.end = ((n.end as i64) + by) as usize;
  }
  return n;
}

export function idOfSwitchCase(n: Ref<SwitchCase>): usize {
  return n.id;
}

export function markSwitchCase(n: Ref<SwitchCase>): [usize, usize] {
  return [n.id, n.start * 1048576 + n.end];
}

export function withIdDeclarator(n: Declarator, id: usize, by: i64, at?: [usize, usize]): Declarator {
  n.id = id;
  if (at !== undefined) {
    n.start = at[0];
    n.end = at[1];
  } else if (by !== 0) {
    n.start = ((n.start as i64) + by) as usize;
    n.end = ((n.end as i64) + by) as usize;
  }
  return n;
}

export function idOfDeclarator(n: Ref<Declarator>): usize {
  return n.id;
}

export function markDeclarator(n: Ref<Declarator>): [usize, usize] {
  return [n.id, n.start * 1048576 + n.end];
}

export function withIdTypeParam(n: TypeParam, id: usize, by: i64, at?: [usize, usize]): TypeParam {
  n.id = id;
  if (at !== undefined) {
    n.start = at[0];
    n.end = at[1];
  } else if (by !== 0) {
    n.start = ((n.start as i64) + by) as usize;
    n.end = ((n.end as i64) + by) as usize;
  }
  return n;
}

export function idOfTypeParam(n: Ref<TypeParam>): usize {
  return n.id;
}

export function markTypeParam(n: Ref<TypeParam>): [usize, usize] {
  return [n.id, n.start * 1048576 + n.end];
}

export function withIdTypeAlias(n: TypeAlias, id: usize, by: i64, at?: [usize, usize]): TypeAlias {
  n.id = id;
  if (at !== undefined) {
    n.start = at[0];
    n.end = at[1];
  } else if (by !== 0) {
    n.start = ((n.start as i64) + by) as usize;
    n.end = ((n.end as i64) + by) as usize;
  }
  return n;
}

export function idOfTypeAlias(n: Ref<TypeAlias>): usize {
  return n.id;
}

export function markTypeAlias(n: Ref<TypeAlias>): [usize, usize] {
  return [n.id, n.start * 1048576 + n.end];
}

export function withIdInterface(n: Interface, id: usize, by: i64, at?: [usize, usize]): Interface {
  n.id = id;
  if (at !== undefined) {
    n.start = at[0];
    n.end = at[1];
  } else if (by !== 0) {
    n.start = ((n.start as i64) + by) as usize;
    n.end = ((n.end as i64) + by) as usize;
  }
  return n;
}

export function idOfInterface(n: Ref<Interface>): usize {
  return n.id;
}

export function markInterface(n: Ref<Interface>): [usize, usize] {
  return [n.id, n.start * 1048576 + n.end];
}

export function withIdFunc(n: Func, id: usize, by: i64, at?: [usize, usize]): Func {
  n.id = id;
  if (at !== undefined) {
    n.start = at[0];
    n.end = at[1];
  } else if (by !== 0) {
    n.start = ((n.start as i64) + by) as usize;
    n.end = ((n.end as i64) + by) as usize;
  }
  return n;
}

export function idOfFunc(n: Ref<Func>): usize {
  return n.id;
}

export function markFunc(n: Ref<Func>): [usize, usize] {
  return [n.id, n.start * 1048576 + n.end];
}

export function cloneExpr(n: Ref<Expr>): Expr {
  switch (n.kind) {
    case "int":
      return { kind: "int" as const, start: n.start, end: n.end, id: n.id, value: n.value };
    case "float":
      return { kind: "float" as const, start: n.start, end: n.end, id: n.id, value: n.value };
    case "bigint":
      return { kind: "bigint" as const, start: n.start, end: n.end, id: n.id, value: n.value };
    case "null":
      return { kind: "null" as const, start: n.start, end: n.end, id: n.id };
    case "this":
      return { kind: "this" as const, start: n.start, end: n.end, id: n.id };
    case "super":
      return { kind: "super" as const, start: n.start, end: n.end, id: n.id };
    case "regex":
      return { kind: "regex" as const, start: n.start, end: n.end, id: n.id, pattern: n.pattern, flags: n.flags };
    case "template":
      return { kind: "template" as const, start: n.start, end: n.end, id: n.id, quasis: [...n.quasis], raw: [...n.raw], exprs: n.exprs.map((x1) => cloneExpr(x1)) };
    case "tagged":
      return { kind: "tagged" as const, start: n.start, end: n.end, id: n.id, tag: cloneExpr(n.tag), typeArgs: n.typeArgs.map((x1) => cloneTypeNode(x1)), template: cloneExpr(n.template) };
    case "bool":
      return { kind: "bool" as const, start: n.start, end: n.end, id: n.id, value: n.value };
    case "string":
      return { kind: "string" as const, start: n.start, end: n.end, id: n.id, value: n.value };
    case "ident":
      return { kind: "ident" as const, start: n.start, end: n.end, id: n.id, name: n.name };
    case "spread":
      return { kind: "spread" as const, start: n.start, end: n.end, id: n.id, value: cloneExpr(n.value) };
    case "array":
      return { kind: "array" as const, start: n.start, end: n.end, id: n.id, elements: n.elements.map((x1): Extract<Expr, { kind: "array" }>["elements"][usize] => (x1 !== undefined ? cloneExpr(x1!) : undefined)) };
    case "object":
      return { kind: "object" as const, start: n.start, end: n.end, id: n.id, props: n.props.map((x1) => cloneObjectProp(x1)) };
    case "function":
      return { kind: "function" as const, start: n.start, end: n.end, id: n.id, name: n.name, async: n.async, generator: n.generator, typeParams: n.typeParams.map((x1) => cloneTypeParam(x1)), params: n.params.map((x1) => cloneParam(x1)), returnType: n.returnType !== undefined ? cloneTypeNode(n.returnType!) : undefined, body: cloneStmts(n.body) };
    case "arrow":
      return { kind: "arrow" as const, start: n.start, end: n.end, id: n.id, move: n.move, async: n.async, typeParams: n.typeParams.map((x1) => cloneTypeParam(x1)), params: n.params.map((x1) => cloneParam(x1)), returnType: n.returnType !== undefined ? cloneTypeNode(n.returnType!) : undefined, throws: n.throws !== undefined ? cloneTypeNode(n.throws!) : undefined, body: cloneOneOf0(n.body) };
    case "member":
      return { kind: "member" as const, start: n.start, end: n.end, id: n.id, object: cloneExpr(n.object), name: n.name, optional: n.optional };
    case "index":
      return { kind: "index" as const, start: n.start, end: n.end, id: n.id, object: cloneExpr(n.object), index: cloneExpr(n.index), optional: n.optional };
    case "call":
      return { kind: "call" as const, start: n.start, end: n.end, id: n.id, callee: cloneExpr(n.callee), typeArgs: n.typeArgs.map((x1) => cloneTypeNode(x1)), args: n.args.map((x1) => cloneExpr(x1)), optional: n.optional, implementation: n.implementation, shown: n.shown };
    case "new":
      return { kind: "new" as const, start: n.start, end: n.end, id: n.id, callee: cloneExpr(n.callee), typeArgs: n.typeArgs.map((x1) => cloneTypeNode(x1)), args: n.args !== undefined ? n.args!.map((x1) => cloneExpr(x1)) : undefined };
    case "instantiation":
      return { kind: "instantiation" as const, start: n.start, end: n.end, id: n.id, expr: cloneExpr(n.expr), typeArgs: n.typeArgs.map((x1) => cloneTypeNode(x1)) };
    case "meta":
      return { kind: "meta" as const, start: n.start, end: n.end, id: n.id, name: n.name };
    case "import":
      return { kind: "import" as const, start: n.start, end: n.end, id: n.id, args: n.args.map((x1) => cloneExpr(x1)) };
    case "nonNull":
      return { kind: "nonNull" as const, start: n.start, end: n.end, id: n.id, expr: cloneExpr(n.expr), narrows: n.narrows !== undefined ? cloneTypeNode(n.narrows!) : undefined, reason: n.reason, redundant: n.redundant };
    case "throw":
      return { kind: "throw" as const, start: n.start, end: n.end, id: n.id, value: cloneExpr(n.value) };
    case "class":
      return { kind: "class" as const, start: n.start, end: n.end, id: n.id, name: n.name, abstract: n.abstract, decorators: n.decorators.map((x1) => cloneExpr(x1)), typeParams: n.typeParams.map((x1) => cloneTypeParam(x1)), extends: n.extends !== undefined ? cloneExpr(n.extends!) : undefined, implements: n.implements.map((x1) => cloneTypeNode(x1)), members: n.members.map((x1) => cloneClassMember(x1)), derives: n.derives !== undefined ? [...n.derives!] : undefined, doc: n.doc, marks: n.marks !== undefined ? n.marks!.map((x1) => cloneExpr(x1)) : undefined };
    case "privateName":
      return { kind: "privateName" as const, start: n.start, end: n.end, id: n.id, name: n.name };
    case "unary":
      return { kind: "unary" as const, start: n.start, end: n.end, id: n.id, op: n.op, operand: cloneExpr(n.operand) };
    case "update":
      return { kind: "update" as const, start: n.start, end: n.end, id: n.id, op: n.op, prefix: n.prefix, operand: cloneExpr(n.operand) };
    case "binary":
      return { kind: "binary" as const, start: n.start, end: n.end, id: n.id, op: n.op, left: cloneExpr(n.left), right: cloneExpr(n.right) };
    case "conditional":
      return { kind: "conditional" as const, start: n.start, end: n.end, id: n.id, cond: cloneExpr(n.cond), then: cloneExpr(n.then), else: cloneExpr(n.else) };
    case "assign":
      return { kind: "assign" as const, start: n.start, end: n.end, id: n.id, op: n.op, target: cloneExpr(n.target), value: cloneExpr(n.value) };
    case "pipe":
      return { kind: "pipe" as const, start: n.start, end: n.end, id: n.id, value: cloneExpr(n.value), body: cloneExpr(n.body) };
    case "topic":
      return { kind: "topic" as const, start: n.start, end: n.end, id: n.id };
    case "match":
      return { kind: "match" as const, start: n.start, end: n.end, id: n.id, subject: cloneExpr(n.subject), arms: n.arms.map((x1) => cloneMatchArm(x1)) };
    case "comptime":
      return { kind: "comptime" as const, start: n.start, end: n.end, id: n.id, expr: cloneExpr(n.expr) };
    case "unsafe":
      return { kind: "unsafe" as const, start: n.start, end: n.end, id: n.id, expr: cloneExpr(n.expr) };
    case "destructure":
      return { kind: "destructure" as const, start: n.start, end: n.end, id: n.id, pattern: clonePattern(n.pattern), value: cloneExpr(n.value) };
    case "sequence":
      return { kind: "sequence" as const, start: n.start, end: n.end, id: n.id, exprs: n.exprs.map((x1) => cloneExpr(x1)) };
    case "yield":
      return { kind: "yield" as const, start: n.start, end: n.end, id: n.id, value: n.value !== undefined ? cloneExpr(n.value!) : undefined, delegate: n.delegate };
    case "as":
      return { kind: "as" as const, start: n.start, end: n.end, id: n.id, expr: cloneExpr(n.expr), type: cloneTypeNode(n.type) };
    case "satisfies":
      return { kind: "satisfies" as const, start: n.start, end: n.end, id: n.id, expr: cloneExpr(n.expr), type: cloneTypeNode(n.type) };
    case "matches":
      return { kind: "matches" as const, start: n.start, end: n.end, id: n.id, expr: cloneExpr(n.expr), type: cloneTypeNode(n.type) };
    case "matchesPattern":
      return { kind: "matchesPattern" as const, start: n.start, end: n.end, id: n.id, expr: cloneExpr(n.expr), pattern: clonePattern(n.pattern) };
    case "assertion":
      return { kind: "assertion" as const, start: n.start, end: n.end, id: n.id, type: cloneTypeNode(n.type), expr: cloneExpr(n.expr) };
    default:
      return cloneExpr(n);
  }
}

export function cloneTypeNode(n: Ref<TypeNode>): TypeNode {
  switch (n.kind) {
    case "ref":
      return { kind: "ref" as const, start: n.start, end: n.end, id: n.id, name: n.name, args: n.args.map((x1) => cloneTypeNode(x1)) };
    case "literal":
      return { kind: "literal" as const, start: n.start, end: n.end, id: n.id, value: cloneExpr(n.value) };
    case "array":
      return { kind: "array" as const, start: n.start, end: n.end, id: n.id, element: cloneTypeNode(n.element) };
    case "tuple":
      return { kind: "tuple" as const, start: n.start, end: n.end, id: n.id, elements: n.elements.map((x1) => cloneTupleElement(x1)) };
    case "object":
      return { kind: "object" as const, start: n.start, end: n.end, id: n.id, members: n.members.map((x1) => cloneTypeMember(x1)) };
    case "function":
      return { kind: "function" as const, start: n.start, end: n.end, id: n.id, typeParams: n.typeParams.map((x1) => cloneTypeParam(x1)), params: n.params.map((x1) => cloneParam(x1)), returns: cloneTypeNode(n.returns), throws: n.throws !== undefined ? cloneTypeNode(n.throws!) : undefined, construct: n.construct, abstract: n.abstract };
    case "union":
      return { kind: "union" as const, start: n.start, end: n.end, id: n.id, types: n.types.map((x1) => cloneTypeNode(x1)) };
    case "intersection":
      return { kind: "intersection" as const, start: n.start, end: n.end, id: n.id, types: n.types.map((x1) => cloneTypeNode(x1)) };
    case "operator":
      return { kind: "operator" as const, start: n.start, end: n.end, id: n.id, op: n.op, type: cloneTypeNode(n.type) };
    case "indexed":
      return { kind: "indexed" as const, start: n.start, end: n.end, id: n.id, object: cloneTypeNode(n.object), index: cloneTypeNode(n.index) };
    case "query":
      return { kind: "query" as const, start: n.start, end: n.end, id: n.id, target: cloneTypeNode(n.target) };
    case "import":
      return { kind: "import" as const, start: n.start, end: n.end, id: n.id, module: n.module, name: n.name, args: n.args.map((x1) => cloneTypeNode(x1)) };
    case "conditional":
      return { kind: "conditional" as const, start: n.start, end: n.end, id: n.id, check: cloneTypeNode(n.check), extends: cloneTypeNode(n.extends), then: cloneTypeNode(n.then), else: cloneTypeNode(n.else) };
    case "infer":
      return { kind: "infer" as const, start: n.start, end: n.end, id: n.id, name: n.name, constraint: n.constraint !== undefined ? cloneTypeNode(n.constraint!) : undefined };
    case "template":
      return { kind: "template" as const, start: n.start, end: n.end, id: n.id, quasis: [...n.quasis], types: n.types.map((x1) => cloneTypeNode(x1)) };
    case "mapped":
      return { kind: "mapped" as const, start: n.start, end: n.end, id: n.id, name: n.name, constraint: cloneTypeNode(n.constraint), as: n.as !== undefined ? cloneTypeNode(n.as!) : undefined, type: n.type !== undefined ? cloneTypeNode(n.type!) : undefined, readonly: n.readonly, optional: n.optional };
    case "predicate":
      return { kind: "predicate" as const, start: n.start, end: n.end, id: n.id, asserts: n.asserts, name: n.name, type: n.type !== undefined ? cloneTypeNode(n.type!) : undefined };
    default:
      return cloneTypeNode(n);
  }
}

export function cloneStmt(n: Ref<Stmt>): Stmt {
  switch (n.kind) {
    case "expr":
      return { kind: "expr" as const, start: n.start, end: n.end, id: n.id, expr: cloneExpr(n.expr) };
    case "let":
      return { kind: "let" as const, start: n.start, end: n.end, id: n.id, keyword: n.keyword, declarations: n.declarations.map((x1) => cloneDeclarator(x1)), threadLocal: n.threadLocal, doc: n.doc };
    case "return":
      return { kind: "return" as const, start: n.start, end: n.end, id: n.id, value: n.value !== undefined ? cloneExpr(n.value!) : undefined, musttail: n.musttail };
    case "if":
      return { kind: "if" as const, start: n.start, end: n.end, id: n.id, cond: cloneExpr(n.cond), then: cloneStmts(n.then), else: n.else !== undefined ? cloneStmts(n.else!) : undefined };
    case "while":
      return { kind: "while" as const, start: n.start, end: n.end, id: n.id, cond: cloneExpr(n.cond), body: cloneStmts(n.body) };
    case "doWhile":
      return { kind: "doWhile" as const, start: n.start, end: n.end, id: n.id, body: cloneStmts(n.body), cond: cloneExpr(n.cond) };
    case "switch":
      return { kind: "switch" as const, start: n.start, end: n.end, id: n.id, discriminant: cloneExpr(n.discriminant), cases: n.cases.map((x1) => cloneSwitchCase(x1)), jumpTable: n.jumpTable };
    case "labeled":
      return { kind: "labeled" as const, start: n.start, end: n.end, id: n.id, label: n.label, body: cloneStmt(n.body) };
    case "break":
      return { kind: "break" as const, start: n.start, end: n.end, id: n.id, label: n.label };
    case "continue":
      return { kind: "continue" as const, start: n.start, end: n.end, id: n.id, label: n.label };
    case "throw":
      return { kind: "throw" as const, start: n.start, end: n.end, id: n.id, value: cloneExpr(n.value) };
    case "try":
      return { kind: "try" as const, start: n.start, end: n.end, id: n.id, block: cloneStmts(n.block), param: n.param !== undefined ? clonePattern(n.param!) : undefined, paramType: n.paramType !== undefined ? cloneTypeNode(n.paramType!) : undefined, handler: n.handler !== undefined ? cloneStmts(n.handler!) : undefined, finalizer: n.finalizer !== undefined ? cloneStmts(n.finalizer!) : undefined };
    case "for":
      return { kind: "for" as const, start: n.start, end: n.end, id: n.id, init: n.init !== undefined ? cloneStmt(n.init!) : undefined, test: n.test !== undefined ? cloneExpr(n.test!) : undefined, update: n.update !== undefined ? cloneExpr(n.update!) : undefined, body: cloneStmts(n.body) };
    case "forIn":
      return { kind: "forIn" as const, start: n.start, end: n.end, id: n.id, await: n.await, mutable: n.mutable, left: cloneOneOf1(n.left), right: cloneExpr(n.right), body: cloneStmts(n.body) };
    case "forOf":
      return { kind: "forOf" as const, start: n.start, end: n.end, id: n.id, await: n.await, mutable: n.mutable, left: cloneOneOf1(n.left), right: cloneExpr(n.right), body: cloneStmts(n.body) };
    case "block":
      return { kind: "block" as const, start: n.start, end: n.end, id: n.id, body: cloneStmts(n.body) };
    case "empty":
      return { kind: "empty" as const, start: n.start, end: n.end, id: n.id };
    case "debugger":
      return { kind: "debugger" as const, start: n.start, end: n.end, id: n.id };
    case "enum":
      return { kind: "enum" as const, start: n.start, end: n.end, id: n.id, name: n.name, const: n.const, typeParams: n.typeParams.map((x1) => cloneTypeParam(x1)), members: n.members.map((x1) => cloneEnumMember(x1)), decorators: n.decorators !== undefined ? n.decorators!.map((x1) => cloneExpr(x1)) : undefined, derives: n.derives !== undefined ? [...n.derives!] : undefined, doc: n.doc };
    case "namespace":
      return { kind: "namespace" as const, start: n.start, end: n.end, id: n.id, name: n.name, quoted: n.quoted, global: n.global, body: n.body !== undefined ? cloneStmts(n.body!) : undefined };
    case "declare":
      return { kind: "declare" as const, start: n.start, end: n.end, id: n.id, body: cloneStmt(n.body) };
    case "comptime":
      return { kind: "comptime" as const, start: n.start, end: n.end, id: n.id, body: cloneStmts(n.body) };
    case "unsafe":
      return { kind: "unsafe" as const, start: n.start, end: n.end, id: n.id, body: cloneStmts(n.body) };
    case "import":
      return { kind: "import" as const, start: n.start, end: n.end, id: n.id, typeOnly: n.typeOnly, defer: n.defer, default: n.default, namespace: n.namespace, named: n.named !== undefined ? n.named!.map((x1) => cloneSpecifier(x1)) : undefined, module: n.module, attributes: n.attributes !== undefined ? cloneExpr(n.attributes!) : undefined };
    case "importEquals":
      return { kind: "importEquals" as const, start: n.start, end: n.end, id: n.id, typeOnly: n.typeOnly, name: n.name, require: n.require, entity: n.entity };
    case "export":
      return { kind: "export" as const, start: n.start, end: n.end, id: n.id, body: cloneStmt(n.body) };
    case "exportDefault":
      return { kind: "exportDefault" as const, start: n.start, end: n.end, id: n.id, declaration: n.declaration !== undefined ? cloneStmt(n.declaration!) : undefined, value: n.value !== undefined ? cloneExpr(n.value!) : undefined };
    case "exportNamed":
      return { kind: "exportNamed" as const, start: n.start, end: n.end, id: n.id, typeOnly: n.typeOnly, specifiers: n.specifiers.map((x1) => cloneSpecifier(x1)), module: n.module };
    case "exportAll":
      return { kind: "exportAll" as const, start: n.start, end: n.end, id: n.id, typeOnly: n.typeOnly, alias: n.alias, module: n.module };
    case "exportAssign":
      return { kind: "exportAssign" as const, start: n.start, end: n.end, id: n.id, value: cloneExpr(n.value) };
    case "exportAsNamespace":
      return { kind: "exportAsNamespace" as const, start: n.start, end: n.end, id: n.id, name: n.name };
    case "typeAlias":
      return { kind: "typeAlias" as const, start: n.start, end: n.end, id: n.id, name: n.name, typeParams: n.typeParams.map((x1) => cloneTypeParam(x1)), type: cloneTypeNode(n.type), decorators: n.decorators !== undefined ? n.decorators!.map((x1) => cloneExpr(x1)) : undefined, js: n.js !== undefined ? cloneJsName(n.js!) : undefined, shown: n.shown, doc: n.doc };
    case "interface":
      return { kind: "interface" as const, start: n.start, end: n.end, id: n.id, name: n.name, typeParams: n.typeParams.map((x1) => cloneTypeParam(x1)), extends: n.extends.map((x1) => cloneTypeNode(x1)), members: n.members.map((x1) => cloneTypeMember(x1)), decorators: n.decorators !== undefined ? n.decorators!.map((x1) => cloneExpr(x1)) : undefined, js: n.js !== undefined ? cloneJsName(n.js!) : undefined, jsClass: n.jsClass !== undefined ? { constructors: n.jsClass!.constructors.map((x1) => x1.map((x2) => cloneParam(x2))), statics: n.jsClass!.statics.map((x1) => cloneTypeMember(x1)) } : undefined, jsSource: n.jsSource !== undefined ? cloneStmt(n.jsSource!) : undefined, doc: n.doc };
    case "function":
      return { kind: "function" as const, start: n.start, end: n.end, id: n.id, name: n.name, async: n.async, generator: n.generator, macro: n.macro, lint: n.lint, typeParams: n.typeParams.map((x1) => cloneTypeParam(x1)), params: n.params.map((x1) => cloneParam(x1)), returnType: n.returnType !== undefined ? cloneTypeNode(n.returnType!) : undefined, throws: n.throws !== undefined ? cloneTypeNode(n.throws!) : undefined, body: n.body !== undefined ? cloneStmts(n.body!) : undefined, decorators: n.decorators !== undefined ? n.decorators!.map((x1) => cloneExpr(x1)) : undefined, js: n.js !== undefined ? cloneJsName(n.js!) : undefined, overloadNames: n.overloadNames !== undefined ? [...n.overloadNames!] : undefined, signature: n.signature, blocking: n.blocking, noPanic: n.noPanic, hints: n.hints !== undefined ? [...n.hints!] : undefined, probe: n.probe, weak: n.weak, init: n.init, tailcall: n.tailcall, doc: n.doc, marks: n.marks !== undefined ? n.marks!.map((x1) => cloneExpr(x1)) : undefined };
    case "class":
      return { kind: "class" as const, start: n.start, end: n.end, id: n.id, name: n.name, abstract: n.abstract, decorators: n.decorators.map((x1) => cloneExpr(x1)), typeParams: n.typeParams.map((x1) => cloneTypeParam(x1)), extends: n.extends !== undefined ? cloneExpr(n.extends!) : undefined, implements: n.implements.map((x1) => cloneTypeNode(x1)), members: n.members.map((x1) => cloneClassMember(x1)), derives: n.derives !== undefined ? [...n.derives!] : undefined, doc: n.doc, marks: n.marks !== undefined ? n.marks!.map((x1) => cloneExpr(x1)) : undefined };
    default:
      return cloneStmt(n);
  }
}

export function cloneTupleElement(n: Ref<TupleElement>): TupleElement {
  return { start: n.start, end: n.end, id: n.id, name: n.name, optional: n.optional, rest: n.rest, type: cloneTypeNode(n.type) };
}

export function cloneTypeMember(n: Ref<TypeMember>): TypeMember {
  switch (n.kind) {
    case "property":
      return { kind: "property" as const, start: n.start, end: n.end, id: n.id, name: cloneOneOf2(n.name), optional: n.optional, readonly: n.readonly, type: n.type !== undefined ? cloneTypeNode(n.type!) : undefined, doc: n.doc };
    case "method":
      return { kind: "method" as const, start: n.start, end: n.end, id: n.id, name: cloneOneOf2(n.name), optional: n.optional, typeParams: n.typeParams.map((x1) => cloneTypeParam(x1)), params: n.params.map((x1) => cloneParam(x1)), returns: n.returns !== undefined ? cloneTypeNode(n.returns!) : undefined, throws: n.throws !== undefined ? cloneTypeNode(n.throws!) : undefined, doc: n.doc, static: n.static };
    case "call":
      return { kind: "call" as const, start: n.start, end: n.end, id: n.id, typeParams: n.typeParams.map((x1) => cloneTypeParam(x1)), params: n.params.map((x1) => cloneParam(x1)), returns: n.returns !== undefined ? cloneTypeNode(n.returns!) : undefined };
    case "construct":
      return { kind: "construct" as const, start: n.start, end: n.end, id: n.id, typeParams: n.typeParams.map((x1) => cloneTypeParam(x1)), params: n.params.map((x1) => cloneParam(x1)), returns: n.returns !== undefined ? cloneTypeNode(n.returns!) : undefined };
    case "index":
      return { kind: "index" as const, start: n.start, end: n.end, id: n.id, readonly: n.readonly, params: n.params.map((x1) => cloneParam(x1)), type: cloneTypeNode(n.type) };
    case "get":
      return { kind: "get" as const, start: n.start, end: n.end, id: n.id, name: cloneOneOf2(n.name), params: n.params.map((x1) => cloneParam(x1)), returns: n.returns !== undefined ? cloneTypeNode(n.returns!) : undefined };
    case "set":
      return { kind: "set" as const, start: n.start, end: n.end, id: n.id, name: cloneOneOf2(n.name), params: n.params.map((x1) => cloneParam(x1)), returns: n.returns !== undefined ? cloneTypeNode(n.returns!) : undefined };
    default:
      return cloneTypeMember(n);
  }
}

export function cloneObjectProp(n: Ref<ObjectProp>): ObjectProp {
  switch (n.kind) {
    case "property":
      return { kind: "property" as const, start: n.start, end: n.end, id: n.id, key: cloneOneOf2(n.key), value: cloneExpr(n.value) };
    case "shorthand":
      return { kind: "shorthand" as const, start: n.start, end: n.end, id: n.id, name: n.name, default: n.default !== undefined ? cloneExpr(n.default!) : undefined };
    case "spread":
      return { kind: "spread" as const, start: n.start, end: n.end, id: n.id, value: cloneExpr(n.value) };
    case "method":
      return { kind: "method" as const, start: n.start, end: n.end, id: n.id, key: cloneOneOf2(n.key), async: n.async, generator: n.generator, typeParams: n.typeParams.map((x1) => cloneTypeParam(x1)), params: n.params.map((x1) => cloneParam(x1)), returnType: n.returnType !== undefined ? cloneTypeNode(n.returnType!) : undefined, body: cloneStmts(n.body) };
    case "get":
      return { kind: "get" as const, start: n.start, end: n.end, id: n.id, key: cloneOneOf2(n.key), params: n.params.map((x1) => cloneParam(x1)), returnType: n.returnType !== undefined ? cloneTypeNode(n.returnType!) : undefined, body: cloneStmts(n.body) };
    case "set":
      return { kind: "set" as const, start: n.start, end: n.end, id: n.id, key: cloneOneOf2(n.key), params: n.params.map((x1) => cloneParam(x1)), returnType: n.returnType !== undefined ? cloneTypeNode(n.returnType!) : undefined, body: cloneStmts(n.body) };
    default:
      return cloneObjectProp(n);
  }
}

export function cloneClassNode(n: Ref<ClassNode>): ClassNode {
  return { start: n.start, end: n.end, id: n.id, name: n.name, abstract: n.abstract, decorators: n.decorators.map((x1) => cloneExpr(x1)), typeParams: n.typeParams.map((x1) => cloneTypeParam(x1)), extends: n.extends !== undefined ? cloneExpr(n.extends!) : undefined, implements: n.implements.map((x1) => cloneTypeNode(x1)), members: n.members.map((x1) => cloneClassMember(x1)), derives: n.derives !== undefined ? [...n.derives!] : undefined, doc: n.doc, marks: n.marks !== undefined ? n.marks!.map((x1) => cloneExpr(x1)) : undefined };
}

export function cloneClassMember(n: Ref<ClassMember>): ClassMember {
  switch (n.kind) {
    case "field":
      return { kind: "field" as const, start: n.start, end: n.end, id: n.id, modifiers: [...n.modifiers], decorators: n.decorators.map((x1) => cloneExpr(x1)), doc: n.doc, marks: n.marks !== undefined ? n.marks!.map((x1) => cloneExpr(x1)) : undefined, name: cloneOneOf2(n.name), optional: n.optional, definite: n.definite, type: n.type !== undefined ? cloneTypeNode(n.type!) : undefined, init: n.init !== undefined ? cloneExpr(n.init!) : undefined };
    case "method":
      return { kind: "method" as const, start: n.start, end: n.end, id: n.id, modifiers: [...n.modifiers], decorators: n.decorators.map((x1) => cloneExpr(x1)), doc: n.doc, marks: n.marks !== undefined ? n.marks!.map((x1) => cloneExpr(x1)) : undefined, name: cloneOneOf2(n.name), optional: n.optional, generator: n.generator, typeParams: n.typeParams.map((x1) => cloneTypeParam(x1)), params: n.params.map((x1) => cloneParam(x1)), returnType: n.returnType !== undefined ? cloneTypeNode(n.returnType!) : undefined, throws: n.throws !== undefined ? cloneTypeNode(n.throws!) : undefined, body: n.body !== undefined ? cloneStmts(n.body!) : undefined, overloadNames: n.overloadNames !== undefined ? [...n.overloadNames!] : undefined, signature: n.signature };
    case "constructor":
      return { kind: "constructor" as const, start: n.start, end: n.end, id: n.id, modifiers: [...n.modifiers], decorators: n.decorators.map((x1) => cloneExpr(x1)), doc: n.doc, marks: n.marks !== undefined ? n.marks!.map((x1) => cloneExpr(x1)) : undefined, params: n.params.map((x1) => cloneParam(x1)), throws: n.throws !== undefined ? cloneTypeNode(n.throws!) : undefined, body: n.body !== undefined ? cloneStmts(n.body!) : undefined };
    case "get":
      return { kind: "get" as const, start: n.start, end: n.end, id: n.id, modifiers: [...n.modifiers], decorators: n.decorators.map((x1) => cloneExpr(x1)), doc: n.doc, marks: n.marks !== undefined ? n.marks!.map((x1) => cloneExpr(x1)) : undefined, name: cloneOneOf2(n.name), params: n.params.map((x1) => cloneParam(x1)), returnType: n.returnType !== undefined ? cloneTypeNode(n.returnType!) : undefined, throws: n.throws !== undefined ? cloneTypeNode(n.throws!) : undefined, body: n.body !== undefined ? cloneStmts(n.body!) : undefined };
    case "set":
      return { kind: "set" as const, start: n.start, end: n.end, id: n.id, modifiers: [...n.modifiers], decorators: n.decorators.map((x1) => cloneExpr(x1)), doc: n.doc, marks: n.marks !== undefined ? n.marks!.map((x1) => cloneExpr(x1)) : undefined, name: cloneOneOf2(n.name), params: n.params.map((x1) => cloneParam(x1)), returnType: n.returnType !== undefined ? cloneTypeNode(n.returnType!) : undefined, throws: n.throws !== undefined ? cloneTypeNode(n.throws!) : undefined, body: n.body !== undefined ? cloneStmts(n.body!) : undefined };
    case "index":
      return { kind: "index" as const, start: n.start, end: n.end, id: n.id, modifiers: [...n.modifiers], decorators: n.decorators.map((x1) => cloneExpr(x1)), doc: n.doc, marks: n.marks !== undefined ? n.marks!.map((x1) => cloneExpr(x1)) : undefined, params: n.params.map((x1) => cloneParam(x1)), type: cloneTypeNode(n.type) };
    case "staticBlock":
      return { kind: "staticBlock" as const, start: n.start, end: n.end, id: n.id, modifiers: [...n.modifiers], decorators: n.decorators.map((x1) => cloneExpr(x1)), doc: n.doc, marks: n.marks !== undefined ? n.marks!.map((x1) => cloneExpr(x1)) : undefined, body: cloneStmts(n.body) };
    default:
      return cloneClassMember(n);
  }
}

export function cloneParam(n: Ref<Param>): Param {
  return { start: n.start, end: n.end, id: n.id, pattern: clonePattern(n.pattern), type: n.type !== undefined ? cloneTypeNode(n.type!) : undefined, optional: n.optional, rest: n.rest, default: n.default !== undefined ? cloneExpr(n.default!) : undefined, modifiers: [...n.modifiers], decorators: n.decorators.map((x1) => cloneExpr(x1)), comptime: n.comptime };
}

export function clonePattern(n: Ref<Pattern>): Pattern {
  switch (n.kind) {
    case "ident":
      return { kind: "ident" as const, start: n.start, end: n.end, id: n.id, name: n.name };
    case "object":
      return { kind: "object" as const, start: n.start, end: n.end, id: n.id, props: n.props.map((x1) => clonePatternProp(x1)), rest: n.rest !== undefined ? clonePattern(n.rest!) : undefined };
    case "array":
      return { kind: "array" as const, start: n.start, end: n.end, id: n.id, elements: n.elements.map((x1): Extract<Pattern, { kind: "array" }>["elements"][usize] => (x1 !== undefined ? clonePattern(x1!) : undefined)), rest: n.rest !== undefined ? clonePattern(n.rest!) : undefined };
    case "default":
      return { kind: "default" as const, start: n.start, end: n.end, id: n.id, target: clonePattern(n.target), value: cloneExpr(n.value) };
    case "expr":
      return { kind: "expr" as const, start: n.start, end: n.end, id: n.id, expr: cloneExpr(n.expr) };
    case "wildcard":
      return { kind: "wildcard" as const, start: n.start, end: n.end, id: n.id };
    case "literal":
      return { kind: "literal" as const, start: n.start, end: n.end, id: n.id, value: cloneExpr(n.value) };
    case "range":
      return { kind: "range" as const, start: n.start, end: n.end, id: n.id, low: cloneExpr(n.low), high: cloneExpr(n.high) };
    case "template":
      return { kind: "template" as const, start: n.start, end: n.end, id: n.id, quasis: [...n.quasis], holes: n.holes.map((x1) => clonePattern(x1)) };
    case "regex":
      return { kind: "regex" as const, start: n.start, end: n.end, id: n.id, value: cloneExpr(n.value), holes: n.holes.map((x1) => clonePattern(x1)) };
    case "typed":
      return { kind: "typed" as const, start: n.start, end: n.end, id: n.id, target: clonePattern(n.target), type: cloneTypeNode(n.type) };
    case "at":
      return { kind: "at" as const, start: n.start, end: n.end, id: n.id, target: clonePattern(n.target), pattern: clonePattern(n.pattern) };
    case "variant":
      return { kind: "variant" as const, start: n.start, end: n.end, id: n.id, name: n.name, args: n.args !== undefined ? n.args!.map((x1) => clonePattern(x1)) : undefined };
    case "or":
      return { kind: "or" as const, start: n.start, end: n.end, id: n.id, patterns: n.patterns.map((x1) => clonePattern(x1)) };
    default:
      return clonePattern(n);
  }
}

export function cloneMatchArm(n: Ref<MatchArm>): MatchArm {
  return { start: n.start, end: n.end, id: n.id, pattern: clonePattern(n.pattern), guard: n.guard !== undefined ? cloneExpr(n.guard!) : undefined, body: cloneOneOf3(n.body) };
}

export function clonePatternProp(n: Ref<PatternProp>): PatternProp {
  return { start: n.start, end: n.end, id: n.id, key: cloneOneOf2(n.key), value: clonePattern(n.value) };
}

export function cloneSpecifier(n: Ref<Specifier>): Specifier {
  return { start: n.start, end: n.end, id: n.id, name: n.name, alias: n.alias, typeOnly: n.typeOnly };
}

export function cloneEnumMember(n: Ref<EnumMember>): EnumMember {
  return { start: n.start, end: n.end, id: n.id, name: n.name, init: n.init !== undefined ? cloneExpr(n.init!) : undefined, payload: n.payload !== undefined ? n.payload!.map((x1) => cloneTypeNode(x1)) : undefined, doc: n.doc };
}

export function cloneSwitchCase(n: Ref<SwitchCase>): SwitchCase {
  return { start: n.start, end: n.end, id: n.id, test: n.test !== undefined ? cloneExpr(n.test!) : undefined, body: cloneStmts(n.body) };
}

export function cloneDeclarator(n: Ref<Declarator>): Declarator {
  return { start: n.start, end: n.end, id: n.id, target: clonePattern(n.target), type: n.type !== undefined ? cloneTypeNode(n.type!) : undefined, init: n.init !== undefined ? cloneExpr(n.init!) : undefined };
}

export function cloneTypeParam(n: Ref<TypeParam>): TypeParam {
  return { start: n.start, end: n.end, id: n.id, name: n.name, constraint: n.constraint !== undefined ? cloneTypeNode(n.constraint!) : undefined, default: n.default !== undefined ? cloneTypeNode(n.default!) : undefined, modifiers: [...n.modifiers] };
}

export function cloneTypeAlias(n: Ref<TypeAlias>): TypeAlias {
  return { kind: "typeAlias" as const, start: n.start, end: n.end, id: n.id, name: n.name, typeParams: n.typeParams.map((x1) => cloneTypeParam(x1)), type: cloneTypeNode(n.type), decorators: n.decorators !== undefined ? n.decorators!.map((x1) => cloneExpr(x1)) : undefined, js: n.js !== undefined ? cloneJsName(n.js!) : undefined, shown: n.shown, doc: n.doc };
}

export function cloneInterface(n: Ref<Interface>): Interface {
  return { kind: "interface" as const, start: n.start, end: n.end, id: n.id, name: n.name, typeParams: n.typeParams.map((x1) => cloneTypeParam(x1)), extends: n.extends.map((x1) => cloneTypeNode(x1)), members: n.members.map((x1) => cloneTypeMember(x1)), decorators: n.decorators !== undefined ? n.decorators!.map((x1) => cloneExpr(x1)) : undefined, js: n.js !== undefined ? cloneJsName(n.js!) : undefined, jsClass: n.jsClass !== undefined ? { constructors: n.jsClass!.constructors.map((x1) => x1.map((x2) => cloneParam(x2))), statics: n.jsClass!.statics.map((x1) => cloneTypeMember(x1)) } : undefined, jsSource: n.jsSource !== undefined ? cloneStmt(n.jsSource!) : undefined, doc: n.doc };
}

export function cloneJsName(n: Ref<JsName>): JsName {
  return { module: n.module, package: n.package, name: n.name, const: n.const, overloads: n.overloads !== undefined ? n.overloads!.map((x1) => cloneFunc(x1)) : undefined, declared: n.declared };
}

export function cloneFunc(n: Ref<Func>): Func {
  return { kind: "function" as const, start: n.start, end: n.end, id: n.id, name: n.name, async: n.async, generator: n.generator, macro: n.macro, lint: n.lint, typeParams: n.typeParams.map((x1) => cloneTypeParam(x1)), params: n.params.map((x1) => cloneParam(x1)), returnType: n.returnType !== undefined ? cloneTypeNode(n.returnType!) : undefined, throws: n.throws !== undefined ? cloneTypeNode(n.throws!) : undefined, body: n.body !== undefined ? cloneStmts(n.body!) : undefined, decorators: n.decorators !== undefined ? n.decorators!.map((x1) => cloneExpr(x1)) : undefined, js: n.js !== undefined ? cloneJsName(n.js!) : undefined, overloadNames: n.overloadNames !== undefined ? [...n.overloadNames!] : undefined, signature: n.signature, blocking: n.blocking, noPanic: n.noPanic, hints: n.hints !== undefined ? [...n.hints!] : undefined, probe: n.probe, weak: n.weak, init: n.init, tailcall: n.tailcall, doc: n.doc, marks: n.marks !== undefined ? n.marks!.map((x1) => cloneExpr(x1)) : undefined };
}

export function cloneStmts(n: Ref<Stmt[]>): Stmt[] {
  return n.map((s) => cloneStmt(s));
}

// Expr | Stmt[]
export function cloneOneOf0(n: Ref<Expr | Stmt[]>): Expr | Stmt[] {
  if (Array.isArray(n)) return cloneStmts(n);
  return cloneExpr(n) as Expr | Stmt[];
}

// Stmt | Pattern
export function cloneOneOf1(n: Ref<Stmt | Pattern>): Stmt | Pattern {
  switch (n.kind) {
    case "expr":
      return { kind: "expr" as const, start: n.start, end: n.end, id: n.id, expr: cloneExpr(n.expr) };
    case "let":
      return { kind: "let" as const, start: n.start, end: n.end, id: n.id, keyword: n.keyword, declarations: n.declarations.map((x1) => cloneDeclarator(x1)), threadLocal: n.threadLocal, doc: n.doc };
    case "return":
      return { kind: "return" as const, start: n.start, end: n.end, id: n.id, value: n.value !== undefined ? cloneExpr(n.value!) : undefined, musttail: n.musttail };
    case "if":
      return { kind: "if" as const, start: n.start, end: n.end, id: n.id, cond: cloneExpr(n.cond), then: cloneStmts(n.then), else: n.else !== undefined ? cloneStmts(n.else!) : undefined };
    case "while":
      return { kind: "while" as const, start: n.start, end: n.end, id: n.id, cond: cloneExpr(n.cond), body: cloneStmts(n.body) };
    case "doWhile":
      return { kind: "doWhile" as const, start: n.start, end: n.end, id: n.id, body: cloneStmts(n.body), cond: cloneExpr(n.cond) };
    case "switch":
      return { kind: "switch" as const, start: n.start, end: n.end, id: n.id, discriminant: cloneExpr(n.discriminant), cases: n.cases.map((x1) => cloneSwitchCase(x1)), jumpTable: n.jumpTable };
    case "labeled":
      return { kind: "labeled" as const, start: n.start, end: n.end, id: n.id, label: n.label, body: cloneStmt(n.body) };
    case "break":
      return { kind: "break" as const, start: n.start, end: n.end, id: n.id, label: n.label };
    case "continue":
      return { kind: "continue" as const, start: n.start, end: n.end, id: n.id, label: n.label };
    case "throw":
      return { kind: "throw" as const, start: n.start, end: n.end, id: n.id, value: cloneExpr(n.value) };
    case "try":
      return { kind: "try" as const, start: n.start, end: n.end, id: n.id, block: cloneStmts(n.block), param: n.param !== undefined ? clonePattern(n.param!) : undefined, paramType: n.paramType !== undefined ? cloneTypeNode(n.paramType!) : undefined, handler: n.handler !== undefined ? cloneStmts(n.handler!) : undefined, finalizer: n.finalizer !== undefined ? cloneStmts(n.finalizer!) : undefined };
    case "for":
      return { kind: "for" as const, start: n.start, end: n.end, id: n.id, init: n.init !== undefined ? cloneStmt(n.init!) : undefined, test: n.test !== undefined ? cloneExpr(n.test!) : undefined, update: n.update !== undefined ? cloneExpr(n.update!) : undefined, body: cloneStmts(n.body) };
    case "forIn":
      return { kind: "forIn" as const, start: n.start, end: n.end, id: n.id, await: n.await, mutable: n.mutable, left: cloneOneOf1(n.left), right: cloneExpr(n.right), body: cloneStmts(n.body) };
    case "forOf":
      return { kind: "forOf" as const, start: n.start, end: n.end, id: n.id, await: n.await, mutable: n.mutable, left: cloneOneOf1(n.left), right: cloneExpr(n.right), body: cloneStmts(n.body) };
    case "block":
      return { kind: "block" as const, start: n.start, end: n.end, id: n.id, body: cloneStmts(n.body) };
    case "empty":
      return { kind: "empty" as const, start: n.start, end: n.end, id: n.id };
    case "debugger":
      return { kind: "debugger" as const, start: n.start, end: n.end, id: n.id };
    case "enum":
      return { kind: "enum" as const, start: n.start, end: n.end, id: n.id, name: n.name, const: n.const, typeParams: n.typeParams.map((x1) => cloneTypeParam(x1)), members: n.members.map((x1) => cloneEnumMember(x1)), decorators: n.decorators !== undefined ? n.decorators!.map((x1) => cloneExpr(x1)) : undefined, derives: n.derives !== undefined ? [...n.derives!] : undefined, doc: n.doc };
    case "namespace":
      return { kind: "namespace" as const, start: n.start, end: n.end, id: n.id, name: n.name, quoted: n.quoted, global: n.global, body: n.body !== undefined ? cloneStmts(n.body!) : undefined };
    case "declare":
      return { kind: "declare" as const, start: n.start, end: n.end, id: n.id, body: cloneStmt(n.body) };
    case "comptime":
      return { kind: "comptime" as const, start: n.start, end: n.end, id: n.id, body: cloneStmts(n.body) };
    case "unsafe":
      return { kind: "unsafe" as const, start: n.start, end: n.end, id: n.id, body: cloneStmts(n.body) };
    case "import":
      return { kind: "import" as const, start: n.start, end: n.end, id: n.id, typeOnly: n.typeOnly, defer: n.defer, default: n.default, namespace: n.namespace, named: n.named !== undefined ? n.named!.map((x1) => cloneSpecifier(x1)) : undefined, module: n.module, attributes: n.attributes !== undefined ? cloneExpr(n.attributes!) : undefined };
    case "importEquals":
      return { kind: "importEquals" as const, start: n.start, end: n.end, id: n.id, typeOnly: n.typeOnly, name: n.name, require: n.require, entity: n.entity };
    case "export":
      return { kind: "export" as const, start: n.start, end: n.end, id: n.id, body: cloneStmt(n.body) };
    case "exportDefault":
      return { kind: "exportDefault" as const, start: n.start, end: n.end, id: n.id, declaration: n.declaration !== undefined ? cloneStmt(n.declaration!) : undefined, value: n.value !== undefined ? cloneExpr(n.value!) : undefined };
    case "exportNamed":
      return { kind: "exportNamed" as const, start: n.start, end: n.end, id: n.id, typeOnly: n.typeOnly, specifiers: n.specifiers.map((x1) => cloneSpecifier(x1)), module: n.module };
    case "exportAll":
      return { kind: "exportAll" as const, start: n.start, end: n.end, id: n.id, typeOnly: n.typeOnly, alias: n.alias, module: n.module };
    case "exportAssign":
      return { kind: "exportAssign" as const, start: n.start, end: n.end, id: n.id, value: cloneExpr(n.value) };
    case "exportAsNamespace":
      return { kind: "exportAsNamespace" as const, start: n.start, end: n.end, id: n.id, name: n.name };
    case "typeAlias":
      return { kind: "typeAlias" as const, start: n.start, end: n.end, id: n.id, name: n.name, typeParams: n.typeParams.map((x1) => cloneTypeParam(x1)), type: cloneTypeNode(n.type), decorators: n.decorators !== undefined ? n.decorators!.map((x1) => cloneExpr(x1)) : undefined, js: n.js !== undefined ? cloneJsName(n.js!) : undefined, shown: n.shown, doc: n.doc };
    case "interface":
      return { kind: "interface" as const, start: n.start, end: n.end, id: n.id, name: n.name, typeParams: n.typeParams.map((x1) => cloneTypeParam(x1)), extends: n.extends.map((x1) => cloneTypeNode(x1)), members: n.members.map((x1) => cloneTypeMember(x1)), decorators: n.decorators !== undefined ? n.decorators!.map((x1) => cloneExpr(x1)) : undefined, js: n.js !== undefined ? cloneJsName(n.js!) : undefined, jsClass: n.jsClass !== undefined ? { constructors: n.jsClass!.constructors.map((x1) => x1.map((x2) => cloneParam(x2))), statics: n.jsClass!.statics.map((x1) => cloneTypeMember(x1)) } : undefined, jsSource: n.jsSource !== undefined ? cloneStmt(n.jsSource!) : undefined, doc: n.doc };
    case "function":
      return { kind: "function" as const, start: n.start, end: n.end, id: n.id, name: n.name, async: n.async, generator: n.generator, macro: n.macro, lint: n.lint, typeParams: n.typeParams.map((x1) => cloneTypeParam(x1)), params: n.params.map((x1) => cloneParam(x1)), returnType: n.returnType !== undefined ? cloneTypeNode(n.returnType!) : undefined, throws: n.throws !== undefined ? cloneTypeNode(n.throws!) : undefined, body: n.body !== undefined ? cloneStmts(n.body!) : undefined, decorators: n.decorators !== undefined ? n.decorators!.map((x1) => cloneExpr(x1)) : undefined, js: n.js !== undefined ? cloneJsName(n.js!) : undefined, overloadNames: n.overloadNames !== undefined ? [...n.overloadNames!] : undefined, signature: n.signature, blocking: n.blocking, noPanic: n.noPanic, hints: n.hints !== undefined ? [...n.hints!] : undefined, probe: n.probe, weak: n.weak, init: n.init, tailcall: n.tailcall, doc: n.doc, marks: n.marks !== undefined ? n.marks!.map((x1) => cloneExpr(x1)) : undefined };
    case "class":
      return { kind: "class" as const, start: n.start, end: n.end, id: n.id, name: n.name, abstract: n.abstract, decorators: n.decorators.map((x1) => cloneExpr(x1)), typeParams: n.typeParams.map((x1) => cloneTypeParam(x1)), extends: n.extends !== undefined ? cloneExpr(n.extends!) : undefined, implements: n.implements.map((x1) => cloneTypeNode(x1)), members: n.members.map((x1) => cloneClassMember(x1)), derives: n.derives !== undefined ? [...n.derives!] : undefined, doc: n.doc, marks: n.marks !== undefined ? n.marks!.map((x1) => cloneExpr(x1)) : undefined };
    case "ident":
      return { kind: "ident" as const, start: n.start, end: n.end, id: n.id, name: n.name };
    case "object":
      return { kind: "object" as const, start: n.start, end: n.end, id: n.id, props: n.props.map((x1) => clonePatternProp(x1)), rest: n.rest !== undefined ? clonePattern(n.rest!) : undefined };
    case "array":
      return { kind: "array" as const, start: n.start, end: n.end, id: n.id, elements: n.elements.map((x1): Extract<Pattern, { kind: "array" }>["elements"][usize] => (x1 !== undefined ? clonePattern(x1!) : undefined)), rest: n.rest !== undefined ? clonePattern(n.rest!) : undefined };
    case "default":
      return { kind: "default" as const, start: n.start, end: n.end, id: n.id, target: clonePattern(n.target), value: cloneExpr(n.value) };
    case "wildcard":
      return { kind: "wildcard" as const, start: n.start, end: n.end, id: n.id };
    case "literal":
      return { kind: "literal" as const, start: n.start, end: n.end, id: n.id, value: cloneExpr(n.value) };
    case "range":
      return { kind: "range" as const, start: n.start, end: n.end, id: n.id, low: cloneExpr(n.low), high: cloneExpr(n.high) };
    case "template":
      return { kind: "template" as const, start: n.start, end: n.end, id: n.id, quasis: [...n.quasis], holes: n.holes.map((x1) => clonePattern(x1)) };
    case "regex":
      return { kind: "regex" as const, start: n.start, end: n.end, id: n.id, value: cloneExpr(n.value), holes: n.holes.map((x1) => clonePattern(x1)) };
    case "typed":
      return { kind: "typed" as const, start: n.start, end: n.end, id: n.id, target: clonePattern(n.target), type: cloneTypeNode(n.type) };
    case "at":
      return { kind: "at" as const, start: n.start, end: n.end, id: n.id, target: clonePattern(n.target), pattern: clonePattern(n.pattern) };
    case "variant":
      return { kind: "variant" as const, start: n.start, end: n.end, id: n.id, name: n.name, args: n.args !== undefined ? n.args!.map((x1) => clonePattern(x1)) : undefined };
    case "or":
      return { kind: "or" as const, start: n.start, end: n.end, id: n.id, patterns: n.patterns.map((x1) => clonePattern(x1)) };
    default:
      return cloneOneOf1(n);
  }
}

// PropertyName
export function cloneOneOf2(n: Ref<PropertyName>): PropertyName {
  if (typeof n === "string") return n;
  return cloneExpr(n) as PropertyName;
}

// Expr | Extract<Stmt, { kind: "block" }>
export function cloneOneOf3(n: Ref<Expr | Extract<Stmt, { kind: "block" }>>): Expr | Extract<Stmt, { kind: "block" }> {
  switch (n.kind) {
    case "int":
      return { kind: "int" as const, start: n.start, end: n.end, id: n.id, value: n.value };
    case "float":
      return { kind: "float" as const, start: n.start, end: n.end, id: n.id, value: n.value };
    case "bigint":
      return { kind: "bigint" as const, start: n.start, end: n.end, id: n.id, value: n.value };
    case "null":
      return { kind: "null" as const, start: n.start, end: n.end, id: n.id };
    case "this":
      return { kind: "this" as const, start: n.start, end: n.end, id: n.id };
    case "super":
      return { kind: "super" as const, start: n.start, end: n.end, id: n.id };
    case "regex":
      return { kind: "regex" as const, start: n.start, end: n.end, id: n.id, pattern: n.pattern, flags: n.flags };
    case "template":
      return { kind: "template" as const, start: n.start, end: n.end, id: n.id, quasis: [...n.quasis], raw: [...n.raw], exprs: n.exprs.map((x1) => cloneExpr(x1)) };
    case "tagged":
      return { kind: "tagged" as const, start: n.start, end: n.end, id: n.id, tag: cloneExpr(n.tag), typeArgs: n.typeArgs.map((x1) => cloneTypeNode(x1)), template: cloneExpr(n.template) };
    case "bool":
      return { kind: "bool" as const, start: n.start, end: n.end, id: n.id, value: n.value };
    case "string":
      return { kind: "string" as const, start: n.start, end: n.end, id: n.id, value: n.value };
    case "ident":
      return { kind: "ident" as const, start: n.start, end: n.end, id: n.id, name: n.name };
    case "spread":
      return { kind: "spread" as const, start: n.start, end: n.end, id: n.id, value: cloneExpr(n.value) };
    case "array":
      return { kind: "array" as const, start: n.start, end: n.end, id: n.id, elements: n.elements.map((x1): Extract<Expr, { kind: "array" }>["elements"][usize] => (x1 !== undefined ? cloneExpr(x1!) : undefined)) };
    case "object":
      return { kind: "object" as const, start: n.start, end: n.end, id: n.id, props: n.props.map((x1) => cloneObjectProp(x1)) };
    case "function":
      return { kind: "function" as const, start: n.start, end: n.end, id: n.id, name: n.name, async: n.async, generator: n.generator, typeParams: n.typeParams.map((x1) => cloneTypeParam(x1)), params: n.params.map((x1) => cloneParam(x1)), returnType: n.returnType !== undefined ? cloneTypeNode(n.returnType!) : undefined, body: cloneStmts(n.body) };
    case "arrow":
      return { kind: "arrow" as const, start: n.start, end: n.end, id: n.id, move: n.move, async: n.async, typeParams: n.typeParams.map((x1) => cloneTypeParam(x1)), params: n.params.map((x1) => cloneParam(x1)), returnType: n.returnType !== undefined ? cloneTypeNode(n.returnType!) : undefined, throws: n.throws !== undefined ? cloneTypeNode(n.throws!) : undefined, body: cloneOneOf0(n.body) };
    case "member":
      return { kind: "member" as const, start: n.start, end: n.end, id: n.id, object: cloneExpr(n.object), name: n.name, optional: n.optional };
    case "index":
      return { kind: "index" as const, start: n.start, end: n.end, id: n.id, object: cloneExpr(n.object), index: cloneExpr(n.index), optional: n.optional };
    case "call":
      return { kind: "call" as const, start: n.start, end: n.end, id: n.id, callee: cloneExpr(n.callee), typeArgs: n.typeArgs.map((x1) => cloneTypeNode(x1)), args: n.args.map((x1) => cloneExpr(x1)), optional: n.optional, implementation: n.implementation, shown: n.shown };
    case "new":
      return { kind: "new" as const, start: n.start, end: n.end, id: n.id, callee: cloneExpr(n.callee), typeArgs: n.typeArgs.map((x1) => cloneTypeNode(x1)), args: n.args !== undefined ? n.args!.map((x1) => cloneExpr(x1)) : undefined };
    case "instantiation":
      return { kind: "instantiation" as const, start: n.start, end: n.end, id: n.id, expr: cloneExpr(n.expr), typeArgs: n.typeArgs.map((x1) => cloneTypeNode(x1)) };
    case "meta":
      return { kind: "meta" as const, start: n.start, end: n.end, id: n.id, name: n.name };
    case "import":
      return { kind: "import" as const, start: n.start, end: n.end, id: n.id, args: n.args.map((x1) => cloneExpr(x1)) };
    case "nonNull":
      return { kind: "nonNull" as const, start: n.start, end: n.end, id: n.id, expr: cloneExpr(n.expr), narrows: n.narrows !== undefined ? cloneTypeNode(n.narrows!) : undefined, reason: n.reason, redundant: n.redundant };
    case "throw":
      return { kind: "throw" as const, start: n.start, end: n.end, id: n.id, value: cloneExpr(n.value) };
    case "class":
      return { kind: "class" as const, start: n.start, end: n.end, id: n.id, name: n.name, abstract: n.abstract, decorators: n.decorators.map((x1) => cloneExpr(x1)), typeParams: n.typeParams.map((x1) => cloneTypeParam(x1)), extends: n.extends !== undefined ? cloneExpr(n.extends!) : undefined, implements: n.implements.map((x1) => cloneTypeNode(x1)), members: n.members.map((x1) => cloneClassMember(x1)), derives: n.derives !== undefined ? [...n.derives!] : undefined, doc: n.doc, marks: n.marks !== undefined ? n.marks!.map((x1) => cloneExpr(x1)) : undefined };
    case "privateName":
      return { kind: "privateName" as const, start: n.start, end: n.end, id: n.id, name: n.name };
    case "unary":
      return { kind: "unary" as const, start: n.start, end: n.end, id: n.id, op: n.op, operand: cloneExpr(n.operand) };
    case "update":
      return { kind: "update" as const, start: n.start, end: n.end, id: n.id, op: n.op, prefix: n.prefix, operand: cloneExpr(n.operand) };
    case "binary":
      return { kind: "binary" as const, start: n.start, end: n.end, id: n.id, op: n.op, left: cloneExpr(n.left), right: cloneExpr(n.right) };
    case "conditional":
      return { kind: "conditional" as const, start: n.start, end: n.end, id: n.id, cond: cloneExpr(n.cond), then: cloneExpr(n.then), else: cloneExpr(n.else) };
    case "assign":
      return { kind: "assign" as const, start: n.start, end: n.end, id: n.id, op: n.op, target: cloneExpr(n.target), value: cloneExpr(n.value) };
    case "pipe":
      return { kind: "pipe" as const, start: n.start, end: n.end, id: n.id, value: cloneExpr(n.value), body: cloneExpr(n.body) };
    case "topic":
      return { kind: "topic" as const, start: n.start, end: n.end, id: n.id };
    case "match":
      return { kind: "match" as const, start: n.start, end: n.end, id: n.id, subject: cloneExpr(n.subject), arms: n.arms.map((x1) => cloneMatchArm(x1)) };
    case "comptime":
      return { kind: "comptime" as const, start: n.start, end: n.end, id: n.id, expr: cloneExpr(n.expr) };
    case "unsafe":
      return { kind: "unsafe" as const, start: n.start, end: n.end, id: n.id, expr: cloneExpr(n.expr) };
    case "destructure":
      return { kind: "destructure" as const, start: n.start, end: n.end, id: n.id, pattern: clonePattern(n.pattern), value: cloneExpr(n.value) };
    case "sequence":
      return { kind: "sequence" as const, start: n.start, end: n.end, id: n.id, exprs: n.exprs.map((x1) => cloneExpr(x1)) };
    case "yield":
      return { kind: "yield" as const, start: n.start, end: n.end, id: n.id, value: n.value !== undefined ? cloneExpr(n.value!) : undefined, delegate: n.delegate };
    case "as":
      return { kind: "as" as const, start: n.start, end: n.end, id: n.id, expr: cloneExpr(n.expr), type: cloneTypeNode(n.type) };
    case "satisfies":
      return { kind: "satisfies" as const, start: n.start, end: n.end, id: n.id, expr: cloneExpr(n.expr), type: cloneTypeNode(n.type) };
    case "matches":
      return { kind: "matches" as const, start: n.start, end: n.end, id: n.id, expr: cloneExpr(n.expr), type: cloneTypeNode(n.type) };
    case "matchesPattern":
      return { kind: "matchesPattern" as const, start: n.start, end: n.end, id: n.id, expr: cloneExpr(n.expr), pattern: clonePattern(n.pattern) };
    case "assertion":
      return { kind: "assertion" as const, start: n.start, end: n.end, id: n.id, type: cloneTypeNode(n.type), expr: cloneExpr(n.expr) };
    case "block":
      return { kind: "block" as const, start: n.start, end: n.end, id: n.id, body: cloneStmts(n.body) };
    default:
      return cloneOneOf3(n);
  }
}
