// Node ids, and the tables keyed by them. Fish's `Map` and `Set` key on strings and integers,
// not objects, so the compiler's per-node tables key on each node's `id`.

import assert from "std:assert";
import type { Id } from "./ids.fsh";
import { IdMap } from "./idmap.fsh";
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
  Span,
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
  cloneClassMember,
  cloneDeclarator,
  cloneExpr,
  cloneObjectProp,
  cloneParam,
  clonePattern,
  clonePatternProp,
  cloneStmt,
  cloneTypeMember,
  cloneTypeNode,
  idOfClassMember,
  idOfClassNode,
  idOfDeclarator,
  idOfEnumMember,
  idOfExpr,
  idOfFunc,
  idOfInterface,
  idOfMatchArm,
  idOfObjectProp,
  idOfParam,
  idOfPattern,
  idOfPatternProp,
  idOfSpecifier,
  idOfStmt,
  idOfSwitchCase,
  idOfTupleElement,
  idOfTypeAlias,
  idOfTypeMember,
  idOfTypeNode,
  idOfTypeParam,
  markClassMember,
  markClassNode,
  markDeclarator,
  markEnumMember,
  markExpr,
  markFunc,
  markInterface,
  markMatchArm,
  markObjectProp,
  markParam,
  markPattern,
  markPatternProp,
  markSpecifier,
  markStmt,
  markSwitchCase,
  markTupleElement,
  markTypeAlias,
  markTypeMember,
  markTypeNode,
  markTypeParam,
  rebuiltClassMember,
  rebuiltExpr,
  rebuiltFunc,
  rebuiltParam,
  rebuiltStmt,
  rebuiltStmts,
  rebuiltTypeNode,
  rebuiltTypeParam,
  withIdClassMember,
  withIdClassNode,
  withIdDeclarator,
  withIdEnumMember,
  withIdExpr,
  withIdFunc,
  withIdInterface,
  withIdMatchArm,
  withIdObjectProp,
  withIdParam,
  withIdPattern,
  withIdPatternProp,
  withIdSpecifier,
  withIdStmt,
  withIdSwitchCase,
  withIdTupleElement,
  withIdTypeAlias,
  withIdTypeMember,
  withIdTypeNode,
  withIdTypeParam,
  type Replacements,
} from "./rebuild.fsh";
import {
  collectIdsNode,
  forEachChild,
  nodeIdOf,
  visitFrom,
  type AnyNode,
  type NodeTypes,
} from "./walk.fsh";

export { nextId, type Id, type Ids } from "./ids.fsh";
export { forEachChild, nodeIdOf, type AnyNode } from "./walk.fsh";

export type NodeOf<K extends keyof NodeTypes> = NodeTypes[K];
// The node types a walk can start from: nodes, or arrays of them.
export type RootKind = Exclude<keyof NodeTypes, "stmts">;

// Reborrows `root` so `visitFrom` can be called repeatedly in a loop.
export function reborrowNode(root: Ref<AnyNode>): AnyNode {
  if (root.of === "typeNode") return { of: "typeNode", node: root.node };
  if (root.of === "expr") return { of: "expr", node: root.node };
  if (root.of === "stmt") return { of: "stmt", node: root.node };
  if (root.of === "tupleElement")
    return { of: "tupleElement", node: root.node };
  if (root.of === "typeMember") return { of: "typeMember", node: root.node };
  if (root.of === "objectProp") return { of: "objectProp", node: root.node };
  if (root.of === "classNode") return { of: "classNode", node: root.node };
  if (root.of === "classMember") return { of: "classMember", node: root.node };
  if (root.of === "param") return { of: "param", node: root.node };
  if (root.of === "pattern") return { of: "pattern", node: root.node };
  if (root.of === "matchArm") return { of: "matchArm", node: root.node };
  if (root.of === "patternProp") return { of: "patternProp", node: root.node };
  if (root.of === "specifier") return { of: "specifier", node: root.node };
  if (root.of === "enumMember") return { of: "enumMember", node: root.node };
  if (root.of === "switchCase") return { of: "switchCase", node: root.node };
  if (root.of === "declarator") return { of: "declarator", node: root.node };
  if (root.of === "typeParam") return { of: "typeParam", node: root.node };
  if (root.of === "typeAlias") return { of: "typeAlias", node: root.node };
  if (root.of === "interface") return { of: "interface", node: root.node };
  if (root.of === "jsName") return { of: "jsName", node: root.node };
  if (root.of === "func") return { of: "func", node: root.node };
  return { of: "stmts", node: root.node };
}

// Calls `each` on `root` and every node under it, each node before those it holds; `each`
// returning false skips those. Lists of statements are walked through, not given.
export function walkWhile(root: AnyNode, each: (n: AnyNode) => boolean): void {
  let steps: usize[] = [];
  // A walk's calls nest as it moves on, so it starts again from the root now and then. Going at
  // least as far each time as the way down is long keeps that from costing more than the walk.
  let more = true;
  while (more) {
    const moves = steps.length + 64;
    more = visitFrom(reborrowNode(root), steps, moves, (n) => each(n));
  }
}

// Calls `each` on `root` and every node under it, each node before those it holds. Lists of
// statements are walked through, not given.
export function walk(root: AnyNode, each: (n: AnyNode) => void): void {
  walkWhile(root, (n) => {
    each(n);
    return true;
  });
}

// Whether `found` picks out a node under `root`, itself included.
export function someNode(
  root: AnyNode,
  found: (n: AnyNode) => boolean,
): boolean {
  let hit = false;
  walkWhile(root, (n) => {
    if (found(n)) hit = true;
    return !hit;
  });
  return hit;
}

// Gives two owned handles to `x`: a copy in Fish, and the same object reference in JS so node
// identity checks in `tests/unit/nodes.fsh` see one object.
export function dup<T>(x: T): [T, T] {
  let m = new Map<usize, T>();
  m.set(0, x);
  return [m.get(0)!, m.get(0)!];
}

// Collects every distinct node id under `root` in pre-order, refusing two different nodes that
// share one id.
function collectIds(root: AnyNode): [Map<usize, usize>, usize[], boolean] {
  let seen = new Map<usize, usize>();
  let order: usize[] = [];
  let shared = new Set<usize>();
  collectIdsNode(root, seen, order, shared);
  return [seen, order, shared.size > 0];
}

class Applier implements Replacements {
  seen: Map<usize, usize>;
  assigned: Map<usize, usize>;
  hasShared: boolean;
  renumber: boolean;
  by: i64;
  at: [usize, usize] | undefined;
  // The span of each node by its id, for a tree whose nodes each take their own.
  spans: Map<usize, [usize, usize]> | undefined;
  constructor(
    seen: Map<usize, usize>,
    assigned: Map<usize, usize>,
    hasShared: boolean,
    renumber: boolean,
    by: i64,
    at?: [usize, usize],
    spans?: Map<usize, [usize, usize]>,
  ) {
    this.seen = seen;
    this.assigned = assigned;
    this.hasShared = hasShared;
    this.renumber = renumber;
    this.by = by;
    this.at = at;
    this.spans = spans;
  }
  spanFor(id: usize): [usize, usize] | undefined {
    return this.spans === undefined ? this.at : this.spans!.get(id);
  }
  isEmpty(): boolean {
    return false;
  }
  currentList(_owner: usize, _field: string): Stmt[] | undefined {
    return undefined;
  }
  current(n: Expr): Expr {
    if (!this.hasShared) {
      const id = idOfExpr(n);
      return withIdExpr(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    }
    const [id, mark] = markExpr(n);
    if (this.seen.get(id) === mark)
      return withIdExpr(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    return n;
  }
  currentStmt(n: Stmt): Stmt {
    if (!this.hasShared) {
      const id = idOfStmt(n);
      return withIdStmt(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    }
    const [id, mark] = markStmt(n);
    if (this.seen.get(id) === mark)
      return withIdStmt(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    return n;
  }
  currentTypeNode(n: TypeNode): TypeNode {
    if (!this.hasShared) {
      const id = idOfTypeNode(n);
      return withIdTypeNode(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    }
    const [id, mark] = markTypeNode(n);
    if (this.seen.get(id) === mark)
      return withIdTypeNode(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    return n;
  }
  currentTupleElement(n: TupleElement): TupleElement {
    if (!this.hasShared) {
      const id = idOfTupleElement(n);
      return withIdTupleElement(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    }
    const [id, mark] = markTupleElement(n);
    if (this.seen.get(id) === mark)
      return withIdTupleElement(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    return n;
  }
  currentTypeMember(n: TypeMember): TypeMember {
    if (!this.hasShared) {
      const id = idOfTypeMember(n);
      return withIdTypeMember(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    }
    const [id, mark] = markTypeMember(n);
    if (this.seen.get(id) === mark)
      return withIdTypeMember(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    return n;
  }
  currentObjectProp(n: ObjectProp): ObjectProp {
    if (!this.hasShared) {
      const id = idOfObjectProp(n);
      return withIdObjectProp(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    }
    const [id, mark] = markObjectProp(n);
    if (this.seen.get(id) === mark)
      return withIdObjectProp(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    return n;
  }
  currentClassNode(n: ClassNode): ClassNode {
    if (!this.hasShared) {
      const id = idOfClassNode(n);
      return withIdClassNode(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    }
    const [id, mark] = markClassNode(n);
    if (this.seen.get(id) === mark)
      return withIdClassNode(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    return n;
  }
  currentClassMember(n: ClassMember): ClassMember {
    if (!this.hasShared) {
      const id = idOfClassMember(n);
      return withIdClassMember(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    }
    const [id, mark] = markClassMember(n);
    if (this.seen.get(id) === mark)
      return withIdClassMember(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    return n;
  }
  currentParam(n: Param): Param {
    if (!this.hasShared) {
      const id = idOfParam(n);
      return withIdParam(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    }
    const [id, mark] = markParam(n);
    if (this.seen.get(id) === mark)
      return withIdParam(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    return n;
  }
  currentPattern(n: Pattern): Pattern {
    if (!this.hasShared) {
      const id = idOfPattern(n);
      return withIdPattern(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    }
    const [id, mark] = markPattern(n);
    if (this.seen.get(id) === mark)
      return withIdPattern(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    return n;
  }
  currentMatchArm(n: MatchArm): MatchArm {
    if (!this.hasShared) {
      const id = idOfMatchArm(n);
      return withIdMatchArm(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    }
    const [id, mark] = markMatchArm(n);
    if (this.seen.get(id) === mark)
      return withIdMatchArm(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    return n;
  }
  currentPatternProp(n: PatternProp): PatternProp {
    if (!this.hasShared) {
      const id = idOfPatternProp(n);
      return withIdPatternProp(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    }
    const [id, mark] = markPatternProp(n);
    if (this.seen.get(id) === mark)
      return withIdPatternProp(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    return n;
  }
  currentSpecifier(n: Specifier): Specifier {
    if (!this.hasShared) {
      const id = idOfSpecifier(n);
      return withIdSpecifier(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    }
    const [id, mark] = markSpecifier(n);
    if (this.seen.get(id) === mark)
      return withIdSpecifier(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    return n;
  }
  currentEnumMember(n: EnumMember): EnumMember {
    if (!this.hasShared) {
      const id = idOfEnumMember(n);
      return withIdEnumMember(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    }
    const [id, mark] = markEnumMember(n);
    if (this.seen.get(id) === mark)
      return withIdEnumMember(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    return n;
  }
  currentSwitchCase(n: SwitchCase): SwitchCase {
    if (!this.hasShared) {
      const id = idOfSwitchCase(n);
      return withIdSwitchCase(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    }
    const [id, mark] = markSwitchCase(n);
    if (this.seen.get(id) === mark)
      return withIdSwitchCase(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    return n;
  }
  currentDeclarator(n: Declarator): Declarator {
    if (!this.hasShared) {
      const id = idOfDeclarator(n);
      return withIdDeclarator(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    }
    const [id, mark] = markDeclarator(n);
    if (this.seen.get(id) === mark)
      return withIdDeclarator(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    return n;
  }
  currentTypeParam(n: TypeParam): TypeParam {
    if (!this.hasShared) {
      const id = idOfTypeParam(n);
      return withIdTypeParam(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    }
    const [id, mark] = markTypeParam(n);
    if (this.seen.get(id) === mark)
      return withIdTypeParam(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    return n;
  }
  currentTypeAlias(n: TypeAlias): TypeAlias {
    if (!this.hasShared) {
      const id = idOfTypeAlias(n);
      return withIdTypeAlias(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    }
    const [id, mark] = markTypeAlias(n);
    if (this.seen.get(id) === mark)
      return withIdTypeAlias(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    return n;
  }
  currentInterface(n: Interface): Interface {
    if (!this.hasShared) {
      const id = idOfInterface(n);
      return withIdInterface(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    }
    const [id, mark] = markInterface(n);
    if (this.seen.get(id) === mark)
      return withIdInterface(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    return n;
  }
  currentFunc(n: Func): Func {
    if (!this.hasShared) {
      const id = idOfFunc(n);
      return withIdFunc(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    }
    const [id, mark] = markFunc(n);
    if (this.seen.get(id) === mark)
      return withIdFunc(
        n,
        this.renumber ? this.assigned.get(id)! : id,
        this.by,
        this.spanFor(id),
      );
    return n;
  }
}

function makeRenumber(
  root: AnyNode,
  next: () => usize,
  by: usize = 0,
): Applier {
  const [seen, order, hasShared] = collectIds(root);
  let assigned = new Map<usize, usize>();
  for (const id of order) assigned.set(id, next());
  return new Applier(seen, assigned, hasShared, true, by as i64);
}

function makeShift(root: AnyNode, by: i64): Applier {
  const [seen, _order, hasShared] = collectIds(root);
  return new Applier(seen, new Map<usize, usize>(), hasShared, false, by);
}

function makeRespan(root: AnyNode, at: Ref<Span>): Applier {
  const [seen, _order, hasShared] = collectIds(root);
  return new Applier(seen, new Map<usize, usize>(), hasShared, false, 0, [
    at.start,
    at.end,
  ]);
}

function makePlacing(
  root: AnyNode,
  spans: Map<usize, [usize, usize]>,
): Applier {
  const [seen, _order, hasShared] = collectIds(root);
  return new Applier(
    seen,
    new Map<usize, usize>(),
    hasShared,
    false,
    0,
    undefined,
    spans,
  );
}

// Gives each node in `tree` the span `spans` holds under its id.
export function placeStmt(tree: Stmt, spans: Map<usize, [usize, usize]>): Stmt {
  const a = makePlacing({ of: "stmt", node: tree }, spans);
  return rebuiltStmt(tree, a);
}

export function placeClassMember(
  tree: ClassMember,
  spans: Map<usize, [usize, usize]>,
): ClassMember {
  const a = makePlacing({ of: "classMember", node: tree }, spans);
  return rebuiltClassMember(tree, a);
}

// Gives every node in `tree` a fresh id. A node reached twice, as a shared object, keeps the
// first one it got: nodes are told apart by their ids, which are all found before any changes, as
// a fresh id could equal an old one. `next` gives the ids.
export function renumberExpr(tree: Expr, next: () => usize): Expr {
  const a = makeRenumber({ of: "expr", node: tree }, next);
  return rebuiltExpr(tree, a);
}

export function renumberStmt(tree: Stmt, next: () => usize): Stmt {
  const a = makeRenumber({ of: "stmt", node: tree }, next);
  return rebuiltStmt(tree, a);
}

export function renumberStmts(
  tree: Stmt[],
  next: () => usize,
  by: usize = 0,
): Stmt[] {
  const a = makeRenumber({ of: "stmts", node: tree }, next, by);
  rebuiltStmts(tree, a);
  return tree;
}

// As `renumberStmts`, giving each node's fresh id by the one it had as well.
export function renumberWithIds(
  tree: Stmt[],
  next: () => usize,
): { tree: Stmt[]; ids: Map<usize, usize> } {
  let given = tree;
  const a = makeRenumber({ of: "stmts", node: given }, next);
  rebuiltStmts(given, a);
  return { tree: given, ids: new Map<usize, usize>([...a.assigned]) };
}

export function renumberParam(tree: Param, next: () => usize): Param {
  const a = makeRenumber({ of: "param", node: tree }, next);
  return rebuiltParam(tree, a);
}

export function renumberTypeNode(tree: TypeNode, next: () => usize): TypeNode {
  const a = makeRenumber({ of: "typeNode", node: tree }, next);
  return rebuiltTypeNode(tree, a);
}

// Moves every span in a parsed tree by `by`, for a source placed past others in one program.
export function shiftSpansExpr(tree: Expr, by: usize): Expr {
  return movedExpr(tree, by as i64);
}

export function shiftSpansStmt(tree: Stmt, by: usize): Stmt {
  return movedStmt(tree, by as i64);
}

export function shiftSpansStmts(tree: Mut<Stmt[]>, by: usize): void {
  const a = makeShift({ of: "stmts", node: tree }, by as i64);
  rebuiltStmts(tree, a);
}

// Every node in a tree moved by `by`, earlier when it is below 0.
export function movedExpr(tree: Expr, by: i64): Expr {
  const a = makeShift({ of: "expr", node: tree }, by);
  return rebuiltExpr(tree, a);
}

export function movedStmt(tree: Stmt, by: i64): Stmt {
  const a = makeShift({ of: "stmt", node: tree }, by);
  return rebuiltStmt(tree, a);
}

export function movedTypeNode(tree: TypeNode, by: i64): TypeNode {
  const a = makeShift({ of: "typeNode", node: tree }, by);
  return rebuiltTypeNode(tree, a);
}

export function movedParam(tree: Param, by: i64): Param {
  const a = makeShift({ of: "param", node: tree }, by);
  return rebuiltParam(tree, a);
}

export function movedTypeParam(tree: TypeParam, by: i64): TypeParam {
  const a = makeShift({ of: "typeParam", node: tree }, by);
  return rebuiltTypeParam(tree, a);
}

// Gives every node in `tree` the span `at`.
export function respanExpr(tree: Expr, at: Ref<Span>): Expr {
  const a = makeRespan({ of: "expr", node: tree }, at);
  return rebuiltExpr(tree, a);
}

export function respanStmt(tree: Stmt, at: Ref<Span>): Stmt {
  const a = makeRespan({ of: "stmt", node: tree }, at);
  return rebuiltStmt(tree, a);
}

export function respanFunc(tree: Func, at: Ref<Span>): Func {
  const a = makeRespan({ of: "func", node: tree }, at);
  return rebuiltFunc(tree, a);
}

export function respanClassMember(
  tree: ClassMember,
  at: Ref<Span>,
): ClassMember {
  const a = makeRespan({ of: "classMember", node: tree }, at);
  return rebuiltClassMember(tree, a);
}

// A node's id, which every table keys it by: a node and the replacement lowering made for it share
// one, so a table reads one entry for either.
function idOf(node: Ref<Id>): usize {
  const id = node.id;
  assert(typeof id === "number", "internal error: node has no id");
  return id;
}

// A `Map` from nodes, keyed by their ids, holding each node as a `Map` holds its keys. Iterating
// gives each node as it was first stored, not a replacement lowering made for it since. A value
// stored by `setId` has no node: `keys`, `entries`, `forEach` and iteration pass it over, and
// every read by node or id finds it.
export class NodeMap<K extends Id, V> {
  // Each node and its value under the node's id, apart so a value can change while the node
  // stored for it stays. Each is made on its first write, the values' in an array of one: an
  // instance holds many of these tables and fills few.
  private nodes: Map<usize, K> | undefined = undefined;
  private nodeValues: IdMap<V>[] = [];

  constructor(entries?: [K, V][]) {
    if (entries !== undefined) {
      let a = entries!;
      a.reverse();
      while (a.length > 0) {
        const [node, value] = a.pop()!;
        this.set(node, value);
      }
    }
  }

  get size(): usize {
    return this.nodeValues.length > 0 ? this.nodeValues[0]!.size : 0;
  }

  get(node: Ref<K>): V | undefined {
    return this.getById(idOf(node));
  }

  has(node: Ref<K>): boolean {
    return this.nodeValues.length > 0 && this.nodeValues[0]!.has(idOf(node));
  }

  // The value for a node by its id, for a reader holding a node of a wider type than `K`.
  getById(id: usize): V | undefined {
    if (this.nodeValues.length === 0) return undefined;
    return this.nodeValues[0]!.get(id);
  }

  set(this: Mut<this>, node: K, value: V): Mut<this> {
    const id = idOf(node);
    if (this.nodes === undefined) this.nodes = new Map<usize, K>();
    if (this.nodes !== undefined) this.nodes.set(id, node);
    this.setId(id, value);
    return this;
  }

  // A value under a node's id, with no copy of the node kept.
  setId(this: Mut<this>, id: usize, value: V): void {
    if (this.nodeValues.length === 0) this.nodeValues = [new IdMap<V>()];
    this.nodeValues[0]!.set(id, value);
  }

  // Gives each node of a renumbered tree, by the id it had, what its old id holds.
  carry(this: Mut<this>, ids: Ref<Map<usize, usize>>): void {
    if (this.size === 0) return;
    for (const [from, to] of ids) {
      const value = this.getById(from);
      if (value !== undefined) this.setId(to, value);
    }
  }

  // The ids held, in the order they were first stored.
  ids(): usize[] {
    return this.nodeValues.length > 0 ? this.nodeValues[0]!.ids() : [];
  }

  // Gives the id `id`, if it is held, a new value, keeping the node stored for it.
  setValueById(this: Mut<this>, id: usize, value: V): void {
    if (this.nodeValues.length > 0 && this.nodeValues[0]!.has(id))
      this.nodeValues[0]!.set(id, value);
  }

  delete(this: Mut<this>, node: Ref<K>): boolean {
    return this.deleteId(idOf(node));
  }

  deleteId(this: Mut<this>, id: usize): boolean {
    if (this.nodes !== undefined) this.nodes.delete(id);
    return this.nodeValues.length > 0 && this.nodeValues[0]!.delete(id);
  }

  clear(this: Mut<this>): void {
    this.nodes = undefined;
    this.nodeValues = [];
  }

  *keys(): IterableIterator<K> {
    if (this.nodes !== undefined)
      for (const k of this.nodes.keys()) yield this.nodes.get(k)!;
  }

  *values(): IterableIterator<V> {
    for (const id of this.ids()) yield this.getById(id)!;
  }

  *entries(): IterableIterator<[K, V]> {
    if (this.nodes !== undefined)
      for (const k of this.nodes.keys())
        yield [this.nodes.get(k)!, this.getById(k)!];
  }

  [Symbol.iterator](): IterableIterator<[K, V]> {
    return this.entries();
  }

  forEach(each: (value: V, node: K) => void): void {
    if (this.nodes !== undefined)
      for (const k of this.nodes.keys())
        each(this.getById(k)!, this.nodes.get(k)!);
  }

  copy(): NodeMap<K, V> {
    // The pairs are gathered by hand: spreading this class's own generator here isn't compiled
    // natively yet.
    let pairs: [K, V][] = [];
    if (this.nodes !== undefined)
      for (const k of this.nodes.keys())
        pairs.push([this.nodes.get(k)!, this.getById(k)!]);
    return new NodeMap<K, V>(pairs);
  }
}

// A `Set` of nodes, keyed by their ids, holding each node as a `Set` holds its members. Iterating
// gives each node as it was first added, not a replacement lowering made for it since. An id
// added by `addId` has no node: iteration passes it over, and `has`, `hasId`, `size` and `ids`
// count it.
export class NodeSet<K extends Id> {
  private table = new Map<usize, K>();
  private bare: Set<usize> | undefined = undefined;

  constructor(nodes?: K[]) {
    if (nodes !== undefined) {
      let a = nodes!;
      a.reverse();
      while (a.length > 0) this.add(a.pop()!);
    }
  }

  get size(): usize {
    return this.table.size + (this.bare !== undefined ? this.bare.size : 0);
  }

  has(node: Ref<K>): boolean {
    return this.hasId(idOf(node));
  }
  // Whether a node of this id is in the set, for a node of a type the set doesn't hold.
  hasId(id: usize): boolean {
    return this.table.has(id) || (this.bare !== undefined && this.bare.has(id));
  }

  add(this: Mut<this>, node: K): Mut<this> {
    const id = idOf(node);
    if (this.bare !== undefined) this.bare.delete(id);
    this.table.set(id, node);
    return this;
  }

  // A node's id, with no copy of the node kept.
  addId(this: Mut<this>, id: usize): void {
    if (this.table.has(id)) return;
    if (this.bare === undefined) this.bare = new Set<usize>();
    if (this.bare !== undefined) this.bare.add(id);
  }

  // Marks each node of a renumbered tree whose old id is held.
  carry(this: Mut<this>, ids: Ref<Map<usize, usize>>): void {
    if (this.size === 0) return;
    for (const [from, to] of ids) if (this.hasId(from)) this.addId(to);
  }

  delete(this: Mut<this>, node: Ref<K>): boolean {
    const id = idOf(node);
    const bare = this.bare !== undefined && this.bare.delete(id);
    return this.table.delete(id) || bare;
  }

  clear(this: Mut<this>): void {
    this.table.clear();
    this.bare = undefined;
  }

  *values(): IterableIterator<K> {
    for (const k of this.table.keys()) yield this.table.get(k)!;
  }

  [Symbol.iterator](): IterableIterator<K> {
    return this.values();
  }

  forEach(each: (node: K) => void): void {
    for (const k of this.table.keys()) each(this.table.get(k)!);
  }

  items(): K[] {
    let out: K[] = [];
    for (const k of this.table.keys()) out.push(this.table.get(k)!);
    return out;
  }

  // Every id held, those `addId` added included.
  ids(): usize[] {
    let out: usize[] = [];
    for (const k of this.table.keys()) out.push(k);
    if (this.bare !== undefined) for (const id of this.bare) out.push(id);
    return out;
  }

  copy(): NodeSet<K> {
    let out = new NodeSet<K>(this.items());
    if (this.bare !== undefined) for (const id of this.bare) out.addId(id);
    return out;
  }
}

// Where a macro, derive or decorator was applied: the name an error shows for it, as written at
// the site, and the span of the decorator.
export type MacroSite = { macro: string; start: usize; end: usize };

// The nodes macros made, by id, which no warning points into: their author can't change them. A
// node made at a site is held with the site, under its span, unless what the user wrote at the
// site holds the span, so an error raised at the span can say which macro made the code and where
// it was applied. A macro's quote gives every node it makes the quote's span, so one span can
// stand for each place that macro was applied.
export class Generated {
  private nodes = new Set<usize>();
  private sites: MacroSite[] = [];
  private spans = new Map<string, usize[]>();

  has<K extends Id>(node: Ref<K>): boolean {
    return this.nodes.has(idOf(node));
  }

  hasId(id: usize): boolean {
    return this.nodes.has(id);
  }

  addId(this: Mut<this>, id: usize): void {
    this.nodes.add(id);
  }

  // Marks each node of a renumbered tree whose old id is held.
  carry(this: Mut<this>, ids: Ref<Map<usize, usize>>): void {
    if (this.nodes.size === 0) return;
    for (const [from, to] of ids) if (this.hasId(from)) this.addId(to);
  }

  // Registers `site`, giving the number `at` takes for it.
  site(this: Mut<this>, site: Ref<MacroSite>): usize {
    this.sites.push({ macro: site.macro, start: site.start, end: site.end });
    return this.sites.length - 1;
  }

  // Holds the site numbered `site` under the span of a node it made.
  at(this: Mut<this>, start: usize, end: usize, site: usize): void {
    const key = `${start}:${end}`;
    const held = this.spans.get(key);
    if (held === undefined) this.spans.set(key, [site]);
    else if (!held.includes(site)) this.spans.set(key, [...held, site]);
  }

  // The sites whose macros made a node spanning exactly `start` to `end`, each place once, in the
  // order applied.
  sitesAt(start: usize, end: usize): MacroSite[] {
    const held = this.spans.get(`${start}:${end}`);
    if (held === undefined) return [];
    let out: MacroSite[] = [];
    for (const i of held) {
      const s: Ref<MacroSite> = this.sites[i]!;
      if (!out.some((o) => o.start === s.start && o.end === s.end))
        out.push({ macro: s.macro, start: s.start, end: s.end });
    }
    return out;
  }

  copy(): Generated {
    let out = new Generated();
    for (const id of this.nodes) out.nodes.add(id);
    for (const s of this.sites)
      out.sites.push({ macro: s.macro, start: s.start, end: s.end });
    for (const [k, v] of this.spans) out.spans.set(k, [...v]);
    return out;
  }
}

// The nodes lowering replaced, each under the id of the node it replaced, which the replacement
// takes, so every table keyed by node reads the same entry for either. A tree reads a replacement
// through `current` until a rebuild puts it in place: after a body's check, or at the end of a
// pass that lowers the tree before checking.
// A replacement as a rebuilt body holds it, copied out for its table.
type Refreshed =
  | { of: "stmt"; node: Stmt }
  | { of: "expr"; node: Expr }
  | { of: "declarator"; node: Declarator }
  | { of: "param"; node: Param }
  | { of: "pattern"; node: Pattern }
  | { of: "typeNode"; node: TypeNode }
  | { of: "objectProp"; node: ObjectProp }
  | { of: "classMember"; node: ClassMember }
  | { of: "typeMember"; node: TypeMember }
  | { of: "patternProp"; node: PatternProp };

export class Rewrites implements Replacements {
  private exprs: Map<usize, Expr> = new Map<usize, Expr>();
  private stmts = new Map<usize, Stmt>();
  // Statement lists checking edited, keyed by the body they are in, their owner's id and field:
  // each copy of a generic class's body edits its own. A rebuild reads those of `rebuilding`.
  private lists = new Map<string, Stmt[]>();
  // The keys of `lists` by body, in the order they were first recorded.
  private listKeys = new Map<usize, string[]>();
  rebuilding: usize | undefined = undefined;
  private funcs = new Map<usize, Func>();
  private typeAliases = new Map<usize, TypeAlias>();
  private interfaces = new Map<usize, Interface>();
  private declarators = new Map<usize, Declarator>();
  private params = new Map<usize, Param>();
  private patterns = new Map<usize, Pattern>();
  private typeNodes = new Map<usize, TypeNode>();
  private objectProps = new Map<usize, ObjectProp>();
  private classMembers = new Map<usize, ClassMember>();
  private typeMembers = new Map<usize, TypeMember>();
  private patternProps = new Map<usize, PatternProp>();
  private hasChanges: boolean = false;

  isEmpty(): boolean {
    return !this.hasChanges;
  }

  // Records `by`, a node made for the purpose, as `node`'s replacement, and gives it.
  replace(this: Mut<this>, node: Ref<Id>, by: Expr): Expr {
    return this.replaceAt(node.id, by);
  }

  // Records `by` as the replacement of the node of id `id`, for a caller holding a node whose
  // type has no `id` field of its own, as a union of nodes has none.
  replaceAt(this: Mut<this>, id: usize, by: Expr): Expr {
    this.hasChanges = true;
    this.stamp(id);
    this.exprs.set(id, withIdExpr(by, id, 0));
    return this.exprs.get(id)!;
  }

  // Instances may share a body. Its tree is rebuilt once, by the first check of it to finish,
  // and holds what had been replaced by then; nothing writes to it after. A replacement made
  // later is in this table alone, where every later check of the body reads it, and an instance
  // whose check read one is compiled from a copy of the body rebuilt as that check read it.
  // How many replacements have been made, how many when each node and each list was last
  // replaced, and how many when each body's tree was rebuilt.
  private made: usize = 0;
  private madeAt = new Map<usize, usize>();
  private listAt = new Map<string, usize>();
  private loweredAt = new Map<usize, usize>();
  // The body each check in progress is of, innermost last, and whether that check has read or
  // made a replacement its body's tree doesn't hold. A closure's check is part of the check of
  // the body it is written in. An atomic, since reading a replacement changes nothing else.
  private checking: usize[] = [];
  private late = new Atomic<i64>(0);
  private lates: i64[] = [];

  startCheck(this: Mut<this>, body: usize): void {
    this.checking.push(body);
    this.lates.push(this.late.load());
    this.late.store(0);
  }

  endCheck(this: Mut<this>): void {
    this.checking.pop();
    this.late.store(this.lates.pop() ?? 0);
  }

  // Whether `body`'s tree has been rebuilt, after which nothing writes to it.
  lowered(body: usize): boolean {
    return this.loweredAt.has(body);
  }

  // Whether a check of `body` is in progress.
  inCheck(body: usize): boolean {
    return this.checking.includes(body);
  }

  // Forgets the lists checking edited in `body`, and that its tree was rebuilt, once other
  // statements take the place of those it held.
  startOver(this: Mut<this>, body: usize): void {
    this.loweredAt.delete(body);
    const keys = this.listKeys.get(body);
    if (keys === undefined) return;
    for (const k of keys.slice()) {
      this.lists.delete(k);
      this.listAt.delete(k);
    }
    this.listKeys.delete(body);
  }

  // Whether the check in progress read its body other than as the body's tree holds it.
  sawLate(): boolean {
    return this.late.load() === 1;
  }

  // Notes a replacement the check in progress read or made that its body's tree doesn't hold.
  private seen(id: usize): void {
    if (this.checking.length === 0) return;
    const at = this.loweredAt.get(this.checking[this.checking.length - 1]!);
    if (at !== undefined && (this.madeAt.get(id) ?? 0) > at) this.late.store(1);
  }

  private stamp(this: Mut<this>, id: usize): void {
    this.made++;
    this.madeAt.set(id, this.made);
    this.seen(id);
  }

  // Starts a rebuild: of a body's own tree, by the first check of it to finish, or of the copy
  // of it one instance is compiled from. Either takes every replacement the table holds, which
  // is how a check reads them.
  startRebuild(this: Mut<this>, body: usize): void {
    this.rebuilding = body;
  }

  // Ends the rebuild of an instance's copy, which leaves the table and the body's tree as they are.
  endApart(this: Mut<this>): void {
    this.rebuilding = undefined;
  }

  // Each replacement as it stands in a rebuilt body: a later check of the body reads replacements
  // through this table, and the body holds rebuilt copies of them, not the table's own.
  refresh(this: Mut<this>, body: Ref<Stmt[]>): void {
    if (!this.hasChanges) return;
    let found: Refreshed[] = [];
    for (const s of body) {
      walk({ of: "stmt", node: s }, (n) => {
        if (!this.holds(reborrowNode(n))) return;
        if (n.of === "stmt")
          found.push({ of: "stmt", node: cloneStmt(n.node) });
        else if (n.of === "expr")
          found.push({ of: "expr", node: cloneExpr(n.node) });
        else if (n.of === "declarator")
          found.push({ of: "declarator", node: cloneDeclarator(n.node) });
        else if (n.of === "param")
          found.push({ of: "param", node: cloneParam(n.node) });
        else if (n.of === "pattern")
          found.push({ of: "pattern", node: clonePattern(n.node) });
        else if (n.of === "typeNode")
          found.push({ of: "typeNode", node: cloneTypeNode(n.node) });
        else if (n.of === "objectProp")
          found.push({ of: "objectProp", node: cloneObjectProp(n.node) });
        else if (n.of === "classMember")
          found.push({ of: "classMember", node: cloneClassMember(n.node) });
        else if (n.of === "typeMember")
          found.push({ of: "typeMember", node: cloneTypeMember(n.node) });
        else if (n.of === "patternProp")
          found.push({ of: "patternProp", node: clonePatternProp(n.node) });
      });
    }
    while (found.length > 0) {
      const n = found.pop()!;
      switch (n.of) {
        case "stmt":
          this.stmts.set(idOfStmt(n.node), n.node);
          break;
        case "expr":
          this.exprs.set(idOfExpr(n.node), n.node);
          break;
        case "declarator":
          this.declarators.set(idOfDeclarator(n.node), n.node);
          break;
        case "param":
          this.params.set(idOfParam(n.node), n.node);
          break;
        case "pattern":
          this.patterns.set(idOfPattern(n.node), n.node);
          break;
        case "typeNode":
          this.typeNodes.set(idOfTypeNode(n.node), n.node);
          break;
        case "objectProp":
          this.objectProps.set(idOfObjectProp(n.node), n.node);
          break;
        case "classMember":
          this.classMembers.set(idOfClassMember(n.node), n.node);
          break;
        case "typeMember":
          this.typeMembers.set(idOfTypeMember(n.node), n.node);
          break;
        case "patternProp":
          this.patternProps.set(idOfPatternProp(n.node), n.node);
          break;
      }
    }
  }

  // Whether the table holds a replacement for `n`.
  private holds(n: Ref<AnyNode>): boolean {
    const raw = nodeIdOf(n);
    if (raw < 0) return false;
    const id = raw as usize;
    switch (n.of) {
      case "stmt":
        return this.stmts.has(id);
      case "expr":
        return this.exprs.has(id);
      case "declarator":
        return this.declarators.has(id);
      case "param":
        return this.params.has(id);
      case "pattern":
        return this.patterns.has(id);
      case "typeNode":
        return this.typeNodes.has(id);
      case "objectProp":
        return this.objectProps.has(id);
      case "classMember":
        return this.classMembers.has(id);
      case "typeMember":
        return this.typeMembers.has(id);
      case "patternProp":
        return this.patternProps.has(id);
      default:
        return false;
    }
  }

  endRebuild(this: Mut<this>): void {
    // A later check of the body starts from the lists checking edited, so they are rebuilt too:
    // the body holds copies of them, not the lists themselves.
    let keys: string[] = [];
    if (this.rebuilding !== undefined) {
      const of = this.listKeys.get(this.rebuilding);
      if (of !== undefined) keys = of.slice();
    }
    for (const k of keys) {
      let list = this.lists.get(k)!.slice();
      rebuiltStmts(list, this);
      this.lists.set(k, list);
    }
    if (this.rebuilding !== undefined && !this.loweredAt.has(this.rebuilding))
      this.loweredAt.set(this.rebuilding, this.made);
    this.rebuilding = undefined;
  }

  current(node: Expr): Expr {
    if (this.exprs.size === 0) return node;
    const id = idOfExpr(node);
    const now = this.exprs.get(id);
    if (now === undefined) return node;
    this.seen(id);
    return now;
  }

  // The node replacing `node`, if one does; for a caller holding `node` by reference, which keeps
  // reading `node` itself when this gives nothing.
  rewritten(node: Ref<Expr>): Expr | undefined {
    if (this.exprs.size === 0) return undefined;
    const id = idOfExpr(node);
    const now = this.exprs.get(id);
    if (now !== undefined) this.seen(id);
    return now;
  }

  replaceStmt(this: Mut<this>, node: Ref<Stmt>, by: Stmt): Stmt {
    this.hasChanges = true;
    const id = idOfStmt(node);
    this.stamp(id);
    const [s, copy] = dup(withIdStmt(by, id, 0));
    this.stmts.set(id, s);
    if (copy.kind === "function") this.funcs.set(id, copy);
    else if (copy.kind === "typeAlias") this.typeAliases.set(id, copy);
    else if (copy.kind === "interface") this.interfaces.set(id, copy);
    return this.stmts.get(id)!;
  }

  currentStmt(node: Stmt): Stmt {
    if (this.stmts.size === 0) return node;
    const id = idOfStmt(node);
    const now = this.stmts.get(id);
    if (now === undefined) return node;
    this.seen(id);
    return now;
  }

  // Records the list `owner` holds in `field`, in the body `body`, once checking has edited it.
  replaceList(
    this: Mut<this>,
    body: usize,
    owner: usize,
    field: string,
    list: Stmt[],
  ): void {
    this.hasChanges = true;
    const key = `${body} ${owner} ${field}`;
    this.made++;
    this.listAt.set(key, this.made);
    if (this.checking.length > 0 && this.loweredAt.has(body))
      this.late.store(1);
    if (!this.lists.has(key)) {
      let keys: string[] = [];
      const had = this.listKeys.get(body);
      if (had !== undefined) keys = had.slice();
      keys.push(key);
      this.listKeys.set(body, keys);
    }
    this.lists.set(key, list);
  }

  listIn(body: usize, owner: usize, field: string): Stmt[] | undefined {
    if (this.lists.size === 0) return undefined;
    const key = `${body} ${owner} ${field}`;
    const now = this.lists.get(key);
    if (now === undefined) return undefined;
    const at = this.loweredAt.get(body);
    if (
      this.checking.length > 0 &&
      at !== undefined &&
      (this.listAt.get(key) ?? 0) > at
    )
      this.late.store(1);
    return now;
  }

  currentList(owner: usize, field: string): Stmt[] | undefined {
    return this.rebuilding === undefined
      ? undefined
      : this.listIn(this.rebuilding, owner, field);
  }

  replaceFunc(this: Mut<this>, node: Ref<Id>, by: Func): Func {
    this.hasChanges = true;
    const id = node.id;
    this.stamp(id);
    const [f, copy] = dup(withIdFunc(by, id, 0));
    this.funcs.set(id, f);
    this.stmts.set(id, copy);
    return this.funcs.get(id)!;
  }

  replaceDeclarator(
    this: Mut<this>,
    node: Ref<Id>,
    by: Declarator,
  ): Declarator {
    this.hasChanges = true;
    const id = node.id;
    this.stamp(id);
    this.declarators.set(id, withIdDeclarator(by, id, 0));
    return this.declarators.get(id)!;
  }

  currentDeclarator(node: Declarator): Declarator {
    if (this.declarators.size === 0) return node;
    const id = node.id;
    const now = this.declarators.get(id);
    if (now === undefined) return node;
    this.seen(id);
    return now;
  }

  // The declarator replacing `node`, if one does, for a caller holding `node` by reference.
  rewrittenDeclarator(node: Ref<Declarator>): Declarator | undefined {
    if (this.declarators.size === 0) return undefined;
    const now = this.declarators.get(node.id);
    if (now !== undefined) this.seen(node.id);
    return now;
  }

  replaceParam(this: Mut<this>, node: Ref<Id>, by: Param): Param {
    this.hasChanges = true;
    const id = node.id;
    this.stamp(id);
    this.params.set(id, withIdParam(by, id, 0));
    return this.params.get(id)!;
  }

  currentParam(node: Param): Param {
    if (this.params.size === 0) return node;
    const id = node.id;
    const now = this.params.get(id);
    if (now === undefined) return node;
    this.seen(id);
    return now;
  }

  replacePattern(this: Mut<this>, node: Ref<Id>, by: Pattern): Pattern {
    this.hasChanges = true;
    const id = node.id;
    this.stamp(id);
    this.patterns.set(id, withIdPattern(by, id, 0));
    return this.patterns.get(id)!;
  }

  currentPattern(node: Pattern): Pattern {
    if (this.patterns.size === 0) return node;
    const id = idOfPattern(node);
    const now = this.patterns.get(id);
    if (now === undefined) return node;
    this.seen(id);
    return now;
  }

  replaceTypeNode(this: Mut<this>, node: Ref<Id>, by: TypeNode): TypeNode {
    this.hasChanges = true;
    const id = node.id;
    this.stamp(id);
    this.typeNodes.set(id, withIdTypeNode(by, id, 0));
    return this.typeNodes.get(id)!;
  }

  currentTypeNode(node: TypeNode): TypeNode {
    if (this.typeNodes.size === 0) return node;
    const id = idOfTypeNode(node);
    const now = this.typeNodes.get(id);
    if (now === undefined) return node;
    this.seen(id);
    return now;
  }

  replaceObjectProp(
    this: Mut<this>,
    node: Ref<Id>,
    by: ObjectProp,
  ): ObjectProp {
    this.hasChanges = true;
    const id = node.id;
    this.stamp(id);
    this.objectProps.set(id, withIdObjectProp(by, id, 0));
    return this.objectProps.get(id)!;
  }

  currentObjectProp(node: ObjectProp): ObjectProp {
    if (this.objectProps.size === 0) return node;
    const id = idOfObjectProp(node);
    const now = this.objectProps.get(id);
    if (now === undefined) return node;
    this.seen(id);
    return now;
  }

  replaceClassMember(
    this: Mut<this>,
    node: Ref<Id>,
    by: ClassMember,
  ): ClassMember {
    this.hasChanges = true;
    const id = node.id;
    this.stamp(id);
    this.classMembers.set(id, withIdClassMember(by, id, 0));
    return this.classMembers.get(id)!;
  }

  currentClassMember(node: ClassMember): ClassMember {
    if (this.classMembers.size === 0) return node;
    const id = idOfClassMember(node);
    const now = this.classMembers.get(id);
    if (now === undefined) return node;
    this.seen(id);
    return now;
  }

  replaceTypeMember(
    this: Mut<this>,
    node: Ref<Id>,
    by: TypeMember,
  ): TypeMember {
    this.hasChanges = true;
    const id = node.id;
    this.stamp(id);
    this.typeMembers.set(id, withIdTypeMember(by, id, 0));
    return this.typeMembers.get(id)!;
  }

  currentTypeMember(node: TypeMember): TypeMember {
    if (this.typeMembers.size === 0) return node;
    const id = idOfTypeMember(node);
    const now = this.typeMembers.get(id);
    if (now === undefined) return node;
    this.seen(id);
    return now;
  }

  replacePatternProp(
    this: Mut<this>,
    node: Ref<Id>,
    by: PatternProp,
  ): PatternProp {
    this.hasChanges = true;
    const id = node.id;
    this.stamp(id);
    this.patternProps.set(id, withIdPatternProp(by, id, 0));
    return this.patternProps.get(id)!;
  }

  currentPatternProp(node: PatternProp): PatternProp {
    if (this.patternProps.size === 0) return node;
    const id = node.id;
    const now = this.patternProps.get(id);
    if (now === undefined) return node;
    this.seen(id);
    return now;
  }

  currentTupleElement(node: TupleElement): TupleElement {
    return node;
  }

  currentClassNode(node: ClassNode): ClassNode {
    return node;
  }

  currentMatchArm(node: MatchArm): MatchArm {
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

  currentTypeParam(node: TypeParam): TypeParam {
    return node;
  }

  currentTypeAlias(node: TypeAlias): TypeAlias {
    if (this.typeAliases.size === 0) return node;
    const id = node.id;
    const now = this.typeAliases.get(id);
    if (now === undefined) return node;
    this.seen(id);
    return now;
  }

  currentInterface(node: Interface): Interface {
    if (this.interfaces.size === 0) return node;
    const id = node.id;
    const now = this.interfaces.get(id);
    if (now === undefined) return node;
    this.seen(id);
    return now;
  }

  currentFunc(node: Func): Func {
    if (this.funcs.size === 0) return node;
    const id = node.id;
    const now = this.funcs.get(id);
    if (now === undefined) return node;
    this.seen(id);
    return now;
  }

  evictStmt(this: Mut<this>, id: usize, by: Stmt): void {
    this.hasChanges = true;
    this.stmts.set(id, by);
  }

  getExpr(id: usize): Expr | undefined {
    return this.exprs.get(id);
  }

  getStmt(id: usize): Stmt | undefined {
    return this.stmts.get(id);
  }

  getTypeNode(id: usize): TypeNode | undefined {
    return this.typeNodes.get(id);
  }

  getPattern(id: usize): Pattern | undefined {
    return this.patterns.get(id);
  }
}

// What an instance's tables of expressions keep of each one: its id and span, and the few parts
// their readers look at, rather than the expression itself. A copy of a node holds every node under
// it, and an array of expressions holds each at the size of the largest kind, so the types, calls
// and coercions tables keeping a copy per entry held most of the program's expressions many times
// over: a quarter of what checking the compiler keeps live.
export type Site = {
  id: usize;
  start: usize;
  end: usize;
  kind: Expr["kind"];
  name?: string;
  op?: string;
  object?: { id: usize; end: usize };
  left?: usize;
  right?: usize;
  callee?: Callee;
};

// A call's callee, as a site keeps it: what it is, where, and the name it calls by.
export type Callee = {
  kind: Expr["kind"];
  start: usize;
  end: usize;
  name?: string;
  objectEnd?: usize;
};

// The site of `e`, as a SiteTable keeps it.
export function siteOf(e: Ref<Expr>): Site {
  let s: Site = { id: e.id, start: e.start, end: e.end, kind: e.kind };
  if (e.kind === "ident") s.name = e.name;
  if (e.kind === "member") {
    s.name = e.name;
    s.object = { id: e.object.id, end: e.object.end };
  }
  if (e.kind === "binary") {
    s.op = e.op;
    s.left = e.left.id;
    s.right = e.right.id;
  }
  if (e.kind === "call" || e.kind === "new") {
    const c: Ref<Expr> = e.callee;
    let callee: Callee = { kind: c.kind, start: c.start, end: c.end };
    if (c.kind === "ident") callee.name = c.name;
    if (c.kind === "member") {
      callee.name = c.name;
      callee.objectEnd = c.object.end;
    }
    s.callee = callee;
  }
  return s;
}

// Whether a pass of a build that keeps nothing for a later reader looks at this expression's
// site: a comparison of values, for the `equals` it runs, and `super`, which a closure may not hold.
function siteRead(e: Ref<Expr>): boolean {
  if (e.kind === "super") return true;
  return (
    e.kind === "binary" &&
    (e.op === "===" || e.op === "!==" || e.op === "==" || e.op === "!=")
  );
}

// What a `SiteTable` keeps beside each value: the expression's site; a site only where `siteRead`
// says a reader looks; or only where the expression is written.
export type SitesKept = "all" | "read" | "spans";

// Each expression's value by its id, beside the expression's site: an instance's `types`, `calls`
// and `coercions`. A site is the largest thing an entry holds, so a build that keeps nothing for
// a later reader keeps fewer: `keys`, `entries` and iteration give the entries that hold one.
export class SiteTable<V> {
  // The sites and spans are made on their first write.
  private sites: Map<usize, Site> | undefined = undefined;
  private siteValues = new IdMap<V>();
  private spans: IdMap<Span>[] = [];
  private keep: SitesKept;

  constructor(keep: SitesKept = "all") {
    this.keep = keep;
  }

  get size(): usize {
    return this.siteValues.size;
  }

  get(node: Ref<Expr>): V | undefined {
    return this.siteValues.get(node.id);
  }

  has(node: Ref<Expr>): boolean {
    return this.siteValues.has(node.id);
  }

  getById(id: usize): V | undefined {
    return this.siteValues.get(id);
  }

  // Where the expression of id `id` is written, in a table keeping every site or spans.
  spanById(id: usize): Span | undefined {
    const site = this.sites !== undefined ? this.sites.get(id) : undefined;
    if (site !== undefined) return { start: site.start, end: site.end };
    if (this.spans.length === 0) return undefined;
    return this.spans[0]!.get(id);
  }

  set(this: Mut<this>, node: Ref<Expr>, value: V): Mut<this> {
    const id = node.id;
    if (this.keep === "all" || (this.keep === "read" && siteRead(node))) {
      if (this.sites === undefined) this.sites = new Map<usize, Site>();
      if (this.sites !== undefined && !this.sites.has(id))
        this.sites.set(id, siteOf(node));
    } else if (this.keep === "spans") {
      if (this.spans.length === 0) this.spans = [new IdMap<Span>()];
      if (!this.spans[0]!.has(id))
        this.spans[0]!.set(id, { start: node.start, end: node.end });
    }
    this.siteValues.set(id, value);
    return this;
  }

  ids(): usize[] {
    return this.siteValues.ids();
  }

  setValueById(this: Mut<this>, id: usize, value: V): void {
    if (this.siteValues.has(id)) this.siteValues.set(id, value);
  }

  delete(this: Mut<this>, node: Ref<Expr>): boolean {
    const id = node.id;
    if (this.sites !== undefined) this.sites.delete(id);
    if (this.spans.length > 0) this.spans[0]!.delete(id);
    return this.siteValues.delete(id);
  }

  clear(this: Mut<this>): void {
    this.sites = undefined;
    this.siteValues = new IdMap<V>();
    this.spans = [];
  }

  *keys(): IterableIterator<Site> {
    if (this.sites !== undefined)
      for (const k of this.sites.keys()) yield this.sites.get(k)!;
  }

  *values(): IterableIterator<V> {
    for (const id of this.ids()) yield this.siteValues.get(id)!;
  }

  *entries(): IterableIterator<[Site, V]> {
    if (this.sites !== undefined)
      for (const k of this.sites.keys())
        yield [this.sites.get(k)!, this.siteValues.get(k)!];
  }

  [Symbol.iterator](): IterableIterator<[Site, V]> {
    return this.entries();
  }
}

// Whether a piece of syntax holds a node `found` picks out.
// A node shared by several parents is tried once.
export function holdsNode(
  root: AnyNode | undefined,
  found: (n: AnyNode) => boolean,
): boolean {
  if (root === undefined) return false;
  let seen = new Set<usize>();
  let hit = false;
  walkWhile(root, (n) => {
    if (hit) return false;
    const rawId = nodeIdOf(n);
    if (rawId >= 0) {
      const id = rawId as usize;
      if (seen.has(id)) return false;
      seen.add(id);
    }
    hit = found(n);
    return !hit;
  });
  return hit;
}

// Whether a node waits or yields itself: an `await`, a `yield`, a `for await` loop, or an
// `await using`, which waits as its block ends.
export function pausesHere(n: Ref<AnyNode>): boolean {
  if (n.of === "expr")
    return (
      n.node.kind === "yield" ||
      (n.node.kind === "unary" && n.node.op === "await")
    );
  if (n.of !== "stmt") return false;
  if (n.node.kind === "let") return n.node.keyword === "await using";
  return (n.node.kind === "forOf" || n.node.kind === "forIn") && n.node.await;
}

// Whether a tree holds a pause, in the functions written in it too.
export function holdsPause(at: AnyNode): boolean {
  return holdsNode(at, (n) => pausesHere(n));
}
