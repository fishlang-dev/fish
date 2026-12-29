// Walks and renames over a file's tree that keep its scoping: the names a declaration, a pattern
// or a loop head binds, a scope-aware walk, and renaming a name everywhere it binds or is used.
import type {
  ClassMember,
  ClassNode,
  Declarator,
  EnumMember,
  Expr,
  Func,
  Interface,
  MatchArm,
  ObjectProp,
  Param,
  Pattern,
  PatternProp,
  Specifier,
  Stmt,
  SwitchCase,
  TupleElement,
  TypeAlias,
  TypeMember,
  TypeNode,
  TypeParam,
} from "./parser.fsh";
import {
  forEachChild,
  nextId,
  nodeIdOf,
  walkWhile,
  type AnyNode,
  type Ids,
} from "./nodes.fsh";
import { rebuiltStmts, type Replacements } from "./rebuild.fsh";
import { forEachNamedChild } from "./walk.fsh";

// A walk keeping the names local declarations take, so a rewrite of a module's name leaves the
// places it means something else alone: a block's declarations, a function's parameters, a loop
// head's bindings and a catch clause's name in its handler. `visit` returns true when it has
// handled a node and its children; only names `matters` cares about are tracked. A walk records
// the first error it finds, and stops there.
export interface Scoping {
  matters(name: string): boolean;
  visit(this: Mut<this>, n: Ref<AnyNode>, hidden: Ref<Set<string>>): boolean;
  stopped(): boolean;
}

export function scopedWalk(
  w: Mut<Scoping>,
  n: AnyNode,
  hidden: Ref<Set<string>>,
): void {
  if (w.stopped()) return;
  if (n.of === "stmts") {
    let declared: string[] = [];
    for (const s of n.node) {
      const d: Ref<Stmt> = s.kind === "export" ? s.body : s;
      if (d.kind === "let") {
        for (const x of d.declarations)
          for (const b of bindings(x.target)) declared.push(b);
      } else if (
        d.kind === "function" ||
        d.kind === "class" ||
        d.kind === "enum"
      )
        for (const b of namesOf(d)) declared.push(b);
      else if (d.kind === "namespace") declared.push(d.name.split(".")[0]!);
    }
    if (declared.some((d) => w.matters(d))) {
      const inner = joined(hidden, declared);
      for (const s of n.node) scopedWalk(w, { of: "stmt", node: s }, inner);
    } else
      for (const s of n.node) scopedWalk(w, { of: "stmt", node: s }, hidden);
    return;
  }
  // A catch clause's name reaches only its handler, so the try's own blocks are walked first.
  if (n.of === "stmt") {
    const t = n.node;
    if (t.kind === "try" && t.param !== undefined) {
      const caught = bindings(t.param);
      scopedWalk(w, { of: "stmts", node: t.block }, hidden);
      if (t.handler !== undefined) {
        if (caught.some((c) => w.matters(c))) {
          const inner = joined(hidden, caught);
          scopedWalk(w, { of: "stmts", node: t.handler }, inner);
        } else scopedWalk(w, { of: "stmts", node: t.handler }, hidden);
      }
      if (t.finalizer !== undefined)
        scopedWalk(w, { of: "stmts", node: t.finalizer }, hidden);
      return;
    }
  }
  let own: string[] = [];
  const params = paramsOf(n);
  if (params !== undefined)
    for (const p of params) for (const b of bindings(p.pattern)) own.push(b);
  for (const b of headBindings(n)) own.push(b);
  if (own.some((o) => w.matters(o))) {
    const inner = joined(hidden, own);
    if (!w.visit(n, inner)) forEachChild(n, (c) => scopedWalk(w, c, inner));
  } else if (!w.visit(n, hidden))
    forEachChild(n, (c) => scopedWalk(w, c, hidden));
}

export function joined(
  hidden: Ref<Set<string>>,
  names: Ref<string[]>,
): Set<string> {
  let out = new Set<string>();
  for (const h of hidden) out.add(h);
  for (const n of names) out.add(n);
  return out;
}

// The parameters a node has: functions, arrows, methods and function types.
export function paramsOf(n: Ref<AnyNode>): Ref<Param[]> | undefined {
  if (n.of === "typeNode") {
    const t = n.node;
    if (t.kind === "function") return t.params;
    return undefined;
  }
  if (n.of === "expr") {
    const e = n.node;
    if (e.kind === "function") return e.params;
    if (e.kind === "arrow") return e.params;
    return undefined;
  }
  if (n.of === "stmt") {
    const s = n.node;
    if (s.kind === "function") return s.params;
    return undefined;
  }
  if (n.of === "func") return n.node.params;
  if (n.of === "typeMember") {
    const m = n.node;
    if (m.kind === "method") return m.params;
    if (m.kind === "call" || m.kind === "construct") return m.params;
    if (m.kind === "index") return m.params;
    if (m.kind === "get" || m.kind === "set") return m.params;
    return undefined;
  }
  if (n.of === "objectProp") {
    const p = n.node;
    if (p.kind === "method") return p.params;
    if (p.kind === "get" || p.kind === "set") return p.params;
    return undefined;
  }
  if (n.of === "classMember") {
    const m = n.node;
    if (m.kind === "method") return m.params;
    if (m.kind === "constructor") return m.params;
    if (m.kind === "get" || m.kind === "set") return m.params;
    if (m.kind === "index") return m.params;
    return undefined;
  }
  return undefined;
}

// The bindings a loop head declares.
export function headBindings(n: Ref<AnyNode>): string[] {
  if (n.of !== "stmt") return [];
  const s = n.node;
  if (s.kind === "forOf" || s.kind === "forIn") {
    const left: Ref<Stmt | Pattern> = s.left;
    return left.kind === "let" ? letBindings(left) : [];
  }
  if (s.kind === "for" && s.init !== undefined) return letBindings(s.init);
  return [];
}

export function letBindings(s: Ref<Stmt>): string[] {
  let found: string[] = [];
  if (s.kind === "let")
    for (const d of s.declarations)
      for (const b of bindings(d.target)) found.push(b);
  return found;
}

export function isEncoding(p: Ref<ObjectProp>): boolean {
  return (
    (p.kind === "property" && p.key === "encoding") ||
    (p.kind === "shorthand" && p.name === "encoding")
  );
}

// The names a binding pattern binds.
// An identifier inside a default value counts, but not inside a key or a shorthand's default.
export function bindings(pattern: Ref<Pattern>): string[] {
  let found: string[] = [];
  bindingsIn({ of: "pattern", node: pattern }, found);
  return found;
}

export function bindingsIn(n: AnyNode, found: Mut<string[]>): void {
  if (n.of === "pattern" && n.node.kind === "ident") {
    found.push(n.node.name);
    return;
  }
  if (n.of === "expr" && n.node.kind === "ident") {
    found.push(n.node.name);
    return;
  }
  forEachNamedChild(n, (field, c) => {
    if (field !== "key" && field !== "default") bindingsIn(c, found);
  });
}

// The names a declaration's pattern binds, with where each is written; a default's value binds none.
export function boundNames(
  p: Ref<Pattern>,
  out: Mut<{ name: string; start: usize; end: usize }[]>,
): void {
  if (p.kind === "ident")
    out.push({ name: p.name, start: p.start, end: p.end });
  else if (p.kind === "default") boundNames(p.target, out);
  else if (p.kind === "object") {
    for (const prop of p.props) boundNames(prop.value, out);
    if (p.rest !== undefined) boundNames(p.rest!, out);
  } else if (p.kind === "array") {
    for (const e of p.elements) if (e !== undefined) boundNames(e!, out);
    if (p.rest !== undefined) boundNames(p.rest!, out);
  }
}

// The top-level names a declaration introduces.
export function namesOf(s: Ref<Stmt>): string[] {
  switch (s.kind) {
    case "function":
    case "enum":
    case "typeAlias":
    case "interface":
      return [s.name];
    case "class":
      return s.name === undefined ? [] : [s.name];
    case "let": {
      let out: string[] = [];
      for (const d of s.declarations) {
        let bound: { name: string; start: usize; end: usize }[] = [];
        boundNames(d.target, bound);
        for (const b of bound) out.push(b.name);
      }
      return out;
    }
    default:
      return [];
  }
}

// Renames every binding and use of a name, at any depth, to what `to` gives for it; a name it
// gives nothing for stays. Renaming a name everywhere in a file keeps its scoping, so a local
// shadowing a top-level name still does. A qualified name renames its first part. The names are
// found first, `to` asked once for each place, and the tree is then renamed in place.
function spanStart(n: Ref<AnyNode>): usize {
  switch (n.of) {
    case "expr":
      return n.node.start;
    case "stmt":
      return n.node.start;
    case "pattern":
      return n.node.start;
    case "objectProp":
      return n.node.start;
    case "typeAlias":
      return n.node.start;
    case "interface":
      return n.node.start;
    case "func":
      return n.node.start;
    default:
      return 0;
  }
}

function hiddenAt(
  hidden: Ref<{ start: usize; end: usize; names: Set<string> }[]>,
  at: usize,
  name: string,
): boolean {
  for (const h of hidden)
    if (at >= h.start && at <= h.end && h.names.has(name)) return true;
  return false;
}

export function renameIn(
  ids: Mut<Ids>,
  statements: Mut<Stmt[]>,
  to: (name: string) => string | undefined,
): void {
  let hidden: { start: usize; end: usize; names: Set<string> }[] = [];
  walkWhile({ of: "stmts", node: statements }, (n) => {
    if (n.of === "classMember" && n.node.kind === "constructor") {
      let names = new Set<string>();
      for (const p of n.node.params)
        if (p.modifiers.length > 0 && p.pattern.kind === "ident")
          names.add(p.pattern.name);
      if (names.size > 0)
        hidden.push({ start: n.node.start, end: n.node.end, names });
    }
    return true;
  });
  let edits = new Edits();
  let seen = new Set<i64>();
  walkWhile({ of: "stmts", node: statements }, (n) => {
    const id = nodeIdOf(n);
    if (id >= 0) {
      if (seen.has(id)) return false;
      seen.add(id);
    }
    if (n.of === "objectProp" && n.node.kind === "shorthand") {
      if (
        hidden.length === 0 ||
        !hiddenAt(hidden, n.node.start, n.node.name)
      ) {
        const given = to(n.node.name);
        // `{ x }` keeps its key while its value takes the new name.
        // A shorthand's name has no dots, so it is the name given.
        if (given !== undefined)
          edits.shorthands.set(n.node.id, {
            name: withHead(n.node.name, given),
            id: nextId(ids),
          });
      }
    } else {
      const name = namedOf(n);
      if (
        name !== undefined &&
        (n.of === "typeNode" ||
          hidden.length === 0 ||
          !hiddenAt(hidden, spanStart(n), headOf(name)))
      ) {
        const given = withHead(name, to(headOf(name)));
        if (given !== name) edits.names.set(id as usize, given);
      }
    }
    const params = typeParamsOf(n);
    if (params !== undefined) {
      for (const p of params) {
        const given = withHead(p.name, to(headOf(p.name)));
        if (given !== p.name) edits.names.set(p.id, given);
      }
    }
    return true;
  });
  rebuiltStmts(statements, edits);
}

// A qualified name's first part, which a rename renames.
export function headOf(name: string): string {
  const dot = name.indexOf(".");
  return dot < 0 ? name : name.slice(0, dot);
}

// `name` with its first part renamed to `given`, when there is one.
export function withHead(name: string, given: string | undefined): string {
  if (given === undefined) return name;
  const dot = name.indexOf(".");
  return dot < 0 ? given : given + name.slice(dot);
}

// The name of a node whose `name` is a binding or a use of one, rather than a property's or a
// label's.
export function namedOf(n: Ref<AnyNode>): string | undefined {
  if (n.of === "typeNode") {
    const t = n.node;
    if (
      t.kind === "ref" ||
      t.kind === "infer" ||
      t.kind === "mapped" ||
      t.kind === "predicate"
    )
      return t.name;
    return undefined;
  }
  if (n.of === "expr") {
    const e = n.node;
    if (e.kind === "ident") return e.name;
    if (e.kind === "function" || e.kind === "class") return e.name;
    return undefined;
  }
  if (n.of === "stmt") {
    const s = n.node;
    if (
      s.kind === "function" ||
      s.kind === "enum" ||
      s.kind === "typeAlias" ||
      s.kind === "interface"
    )
      return s.name;
    if (s.kind === "class") return s.name;
    return undefined;
  }
  if (n.of === "pattern") {
    const p = n.node;
    if (p.kind === "ident" || p.kind === "variant") return p.name;
    return undefined;
  }
  if (n.of === "typeAlias") return n.node.name;
  if (n.of === "interface") return n.node.name;
  if (n.of === "func") return n.node.name;
  return undefined;
}

// The type parameters a node declares.
export function typeParamsOf(n: Ref<AnyNode>): Ref<TypeParam[]> | undefined {
  if (n.of === "typeNode") {
    const t = n.node;
    if (t.kind === "function") return t.typeParams;
    return undefined;
  }
  if (n.of === "expr") {
    const e = n.node;
    if (e.kind === "function") return e.typeParams;
    if (e.kind === "arrow") return e.typeParams;
    if (e.kind === "class") return e.typeParams;
    return undefined;
  }
  if (n.of === "stmt") {
    const s = n.node;
    if (s.kind === "function") return s.typeParams;
    if (s.kind === "enum") return s.typeParams;
    if (s.kind === "typeAlias") return s.typeParams;
    if (s.kind === "interface") return s.typeParams;
    if (s.kind === "class") return s.typeParams;
    return undefined;
  }
  if (n.of === "typeMember") {
    const m = n.node;
    if (m.kind === "method") return m.typeParams;
    if (m.kind === "call" || m.kind === "construct") return m.typeParams;
    return undefined;
  }
  if (n.of === "objectProp") {
    const p = n.node;
    if (p.kind === "method") return p.typeParams;
    return undefined;
  }
  if (n.of === "classMember") {
    const m = n.node;
    if (m.kind === "method") return m.typeParams;
    return undefined;
  }
  if (n.of === "classNode") return n.node.typeParams;
  if (n.of === "typeAlias") return n.node.typeParams;
  if (n.of === "interface") return n.node.typeParams;
  if (n.of === "func") return n.node.typeParams;
  return undefined;
}

// Changes made to a tree in place as it is rebuilt, by node id: names given, shorthand properties
// written out, an argument dropped from a call and the encoding dropped from an options object.
export class Edits implements Replacements {
  names: Map<usize, string> = new Map<usize, string>();
  shorthands: Map<usize, { name: string; id: usize }> = new Map<
    usize,
    { name: string; id: usize }
  >();
  dropped: Map<usize, usize> = new Map<usize, usize>();
  unencoded: Set<usize> = new Set<usize>();

  isEmpty(): boolean {
    return (
      this.names.size === 0 &&
      this.shorthands.size === 0 &&
      this.dropped.size === 0 &&
      this.unencoded.size === 0
    );
  }

  current(node: Expr): Expr {
    let n = node;
    const name = this.names.get(n.id);
    if (name !== undefined) {
      if (n.kind === "ident") n.name = name;
      else if (n.kind === "function") n.name = name;
      else if (n.kind === "class") n.name = name;
    }
    const at = this.dropped.get(n.id);
    if (at !== undefined && n.kind === "call") n.args.splice(at as i64, 1);
    if (this.unencoded.has(n.id) && n.kind === "object") {
      let props = n.props.splice(0);
      props.reverse();
      while (props.length > 0) {
        const p = props.pop()!;
        if (!isEncoding(p)) n.props.push(p);
      }
    }
    return n;
  }

  currentStmt(node: Stmt): Stmt {
    let n = node;
    const name = this.names.get(n.id);
    if (name !== undefined) {
      if (n.kind === "function") n.name = name;
      else if (n.kind === "enum") n.name = name;
      else if (n.kind === "typeAlias") n.name = name;
      else if (n.kind === "interface") n.name = name;
      else if (n.kind === "class") n.name = name;
    }
    return n;
  }

  currentTypeNode(node: TypeNode): TypeNode {
    let n = node;
    const name = this.names.get(n.id);
    if (name !== undefined) {
      if (n.kind === "ref") n.name = name;
      else if (n.kind === "infer") n.name = name;
      else if (n.kind === "mapped") n.name = name;
      else if (n.kind === "predicate") n.name = name;
    }
    return n;
  }

  currentPattern(node: Pattern): Pattern {
    let n = node;
    const name = this.names.get(n.id);
    if (name !== undefined) {
      if (n.kind === "ident") n.name = name;
      else if (n.kind === "variant") n.name = name;
    }
    return n;
  }

  currentObjectProp(node: ObjectProp): ObjectProp {
    if (node.kind !== "shorthand") return node;
    const made = this.shorthands.get(node.id);
    if (made === undefined) return node;
    return {
      id: node.id,
      kind: "property",
      key: node.name,
      value: {
        id: made.id,
        kind: "ident",
        name: made.name,
        start: node.start,
        end: node.end,
      },
      start: node.start,
      end: node.end,
    };
  }

  currentTypeParam(node: TypeParam): TypeParam {
    let n = node;
    const name = this.names.get(n.id);
    if (name !== undefined) n.name = name;
    return n;
  }

  currentClassNode(node: ClassNode): ClassNode {
    let n = node;
    const name = this.names.get(n.id);
    if (name !== undefined) n.name = name;
    return n;
  }

  currentTypeAlias(node: TypeAlias): TypeAlias {
    let n = node;
    const name = this.names.get(n.id);
    if (name !== undefined) n.name = name;
    return n;
  }

  currentInterface(node: Interface): Interface {
    let n = node;
    const name = this.names.get(n.id);
    if (name !== undefined) n.name = name;
    return n;
  }

  currentFunc(node: Func): Func {
    let n = node;
    const name = this.names.get(n.id);
    if (name !== undefined) n.name = name;
    return n;
  }

  currentTupleElement(node: TupleElement): TupleElement {
    return node;
  }

  currentTypeMember(node: TypeMember): TypeMember {
    return node;
  }

  currentClassMember(node: ClassMember): ClassMember {
    return node;
  }

  currentParam(node: Param): Param {
    return node;
  }

  currentMatchArm(node: MatchArm): MatchArm {
    return node;
  }

  currentPatternProp(node: PatternProp): PatternProp {
    return node;
  }

  currentSpecifier(node: Specifier): Specifier {
    return node;
  }

  currentEnumMember(node: EnumMember): EnumMember {
    return node;
  }

  currentSwitchCase(node: SwitchCase): SwitchCase {
    return node;
  }

  currentDeclarator(node: Declarator): Declarator {
    return node;
  }

  currentList(_owner: usize, _field: string): Stmt[] | undefined {
    return undefined;
  }
}
