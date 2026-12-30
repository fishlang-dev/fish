import type { Expr, Pattern, Stmt } from "./parser.fsh";
import {
  forEachChild,
  NodeSet,
  walk,
  walkWhile,
  type AnyNode,
} from "./nodes.fsh";
import { cloneExpr } from "./rebuild.fsh";

// The values a match arm's block gives, through its own `return`s, not those of functions in it.
export function armReturns(block: Ref<Stmt>): Expr[] {
  let found: Expr[] = [];
  walkWhile({ of: "stmt", node: block }, (n) => {
    if (
      (n.of === "expr" && n.node.kind === "arrow") ||
      (n.of === "stmt" && n.node.kind === "function")
    )
      return false;
    if (
      n.of === "stmt" &&
      n.node.kind === "return" &&
      n.node.value !== undefined
    )
      found.push(cloneExpr(n.node.value));
    return true;
  });
  return found;
}

// Whether control never reaches the end of these statements. A loop whose condition is
// always true never finishes unless a `break` leaves it, and an exhaustive switch always runs a case.
export function alwaysReturns(
  stmts: Ref<Stmt[]>,
  broken: Ref<NodeSet<Stmt>>,
  continued: Ref<NodeSet<Stmt>>,
  exhaustive: Ref<NodeSet<Stmt>>,
): boolean {
  return stmts.some((s) => alwaysReturnsStmt(s, broken, continued, exhaustive));
}

// Whether control never leaves these statements normally: every path throws, panics, or loops
// forever without executing a `return` in this body.
export function alwaysThrows(
  stmts: Ref<Stmt[]>,
  broken: Ref<NodeSet<Stmt>>,
  continued: Ref<NodeSet<Stmt>>,
  exhaustive: Ref<NodeSet<Stmt>>,
): boolean {
  return (
    !hasReturn(stmts) && alwaysReturns(stmts, broken, continued, exhaustive)
  );
}

function hasReturn(stmts: Ref<Stmt[]>): boolean {
  return stmts.some((s) => hasReturnStmt(s));
}

function hasReturnStmt(s: Ref<Stmt>): boolean {
  switch (s.kind) {
    case "return":
      return true;
    case "if":
      return (
        hasReturn(s.then) || (s.else !== undefined && hasReturn(s.else))
      );
    case "block":
    case "unsafe":
    case "comptime":
    case "while":
    case "doWhile":
    case "for":
    case "forIn":
    case "forOf":
      return hasReturn(s.body);
    case "labeled":
      return hasReturnStmt(s.body);
    case "try":
      return (
        hasReturn(s.block) ||
        (s.handler !== undefined && hasReturn(s.handler)) ||
        (s.finalizer !== undefined && hasReturn(s.finalizer))
      );
    case "switch":
      return s.cases.some((c) => hasReturn(c.body));
    default:
      return false;
  }
}

function alwaysReturnsStmt(
  s: Ref<Stmt>,
  broken: Ref<NodeSet<Stmt>>,
  continued: Ref<NodeSet<Stmt>>,
  exhaustive: Ref<NodeSet<Stmt>>,
): boolean {
  switch (s.kind) {
    case "return":
    case "throw":
      return true;
    // The checker adds an expression statement giving `never`, as a panic does, to the set:
    // control never passes it.
    case "expr":
      return exhaustive.has(s);
    case "if":
      return (
        s.else !== undefined &&
        alwaysReturns(s.then, broken, continued, exhaustive) &&
        alwaysReturns(s.else, broken, continued, exhaustive)
      );
    case "block":
      return alwaysReturns(s.body, broken, continued, exhaustive);
    case "unsafe":
      return alwaysReturns(s.body, broken, continued, exhaustive);
    // Either the block finishes or an error sends control to the catch, so both must leave.
    case "try":
      return (
        (alwaysReturns(s.block, broken, continued, exhaustive) &&
          (s.handler === undefined ||
            alwaysReturns(s.handler, broken, continued, exhaustive))) ||
        (s.finalizer !== undefined &&
          alwaysReturns(s.finalizer, broken, continued, exhaustive))
      );
    case "labeled":
      return (
        !broken.has(s) &&
        alwaysReturnsStmt(s.body, broken, continued, exhaustive)
      );
    case "while":
      return isTrue(s.cond) && !broken.has(s);
    case "for":
      return (s.test === undefined || isTrue(s.test)) && !broken.has(s);
    case "doWhile":
      // A `continue` skips the rest of the body to test the condition.
      return (
        !broken.has(s) &&
        (isTrue(s.cond) ||
          (alwaysReturns(s.body, broken, continued, exhaustive) &&
            !continued.has(s)))
      );
    case "switch":
      // Every case falls through to the last body, so it decides, provided some case runs.
      return (
        (s.cases.some((c) => c.test === undefined) || exhaustive.has(s)) &&
        !broken.has(s) &&
        alwaysReturns(
          s.cases[s.cases.length - 1]!.body,
          broken,
          continued,
          exhaustive,
        )
      );
    default:
      return false;
  }
}

export const isTrue = (e: Ref<Expr>) => e.kind === "bool" && e.value;

function collectAssigned(root: AnyNode): Set<string> {
  let names = new Set<string>();
  walk(root, (item) => {
    // A loop's head without a declaration assigns each name in it.
    if (item.of === "stmt") {
      const s = item.node;
      if (
        (s.kind === "forOf" || s.kind === "forIn") &&
        (s.left.kind === "ident" ||
          s.left.kind === "array" ||
          s.left.kind === "object")
      )
        for (const name of patternNames(s.left)) names.add(name);
      return;
    }
    if (item.of !== "expr") return;
    const n = item.node;
    if (n.kind === "assign" && n.target.kind === "ident")
      names.add(n.target.name);
    if (n.kind === "update" && n.operand.kind === "ident")
      names.add(n.operand.name);
    // A destructuring assignment assigns each name its pattern holds.
    if (n.kind === "destructure")
      for (const name of patternNames(n.pattern)) names.add(name);
  });
  return names;
}

// The names any assignment, `++` or `--` in these statements writes to.
export function assignedNames(body: Ref<Stmt[]> | undefined): Set<string> {
  if (body === undefined) return new Set<string>();
  return collectAssigned({ of: "stmts", node: body });
}

// The variables of the body around it an expression assigns, in a closure it makes or by itself.
export function assignedIn(e: Ref<Expr>): string[] {
  let out = new Set<string>();
  collectFreeAssigned({ of: "expr", node: e }, new Set<string>(), out);
  return [...out];
}

// Whether an expression names the variable `name` of the body around it.
export function namesOwn(e: Ref<Expr>, name: string): boolean {
  return assignsOwnNode({ of: "expr", node: e }, name, true);
}

// The names the closures and nested functions in these statements assign: a check outside them
// can't tell when a call runs them.
export function closureAssigned(body: Ref<Stmt[]> | undefined): Set<string> {
  let names = new Set<string>();
  if (body === undefined) return names;
  walkWhile({ of: "stmts", node: body }, (item) => {
    if (item.of === "expr" && item.node.kind === "arrow") {
      const n = item.node;
      // A name the function takes as a parameter, or declares, is its own.
      let shadowed = new Set<string>();
      for (const p of n.params)
        for (const name of patternNames(p.pattern)) shadowed.add(name);
      if (Array.isArray(n.body))
        collectFreeAssigned({ of: "stmts", node: n.body }, shadowed, names);
      else collectFreeAssigned({ of: "expr", node: n.body }, shadowed, names);
      return false;
    }
    if (item.of === "stmt" && item.node.kind === "function") {
      const n = item.node;
      if (n.body !== undefined) {
        let shadowed = new Set<string>();
        for (const p of n.params)
          for (const name of patternNames(p.pattern)) shadowed.add(name);
        collectFreeAssigned({ of: "stmts", node: n.body }, shadowed, names);
        return false;
      }
    }
    return true;
  });
  return names;
}

function addDeclaredNames(s: Ref<Stmt>, out: Mut<Set<string>>): void {
  if (s.kind === "let") {
    for (const x of s.declarations)
      for (const n of patternNames(x.target)) out.add(n);
  } else if (s.kind === "function") {
    out.add(s.name);
  } else if (s.kind === "class" && s.name !== null) {
    out.add(s.name);
  }
}

function withShadowedNames(
  shadowed: Ref<Set<string>>,
  added: Ref<string[]>,
): Set<string> {
  let next = shadowed.clone();
  for (const n of added) next.add(n);
  return next;
}

function withShadowedSet(
  shadowed: Ref<Set<string>>,
  added: Ref<Set<string>>,
): Set<string> {
  let next = shadowed.clone();
  for (const n of added) next.add(n);
  return next;
}

function collectFreeAssigned(
  item: AnyNode,
  shadowed: Ref<Set<string>>,
  out: Mut<Set<string>>,
): void {
  if (item.of === "stmts") {
    let added = new Set<string>();
    for (const s of item.node) addDeclaredNames(s, added);
    if (added.size > 0) {
      const next = withShadowedSet(shadowed, added);
      for (const s of item.node)
        collectFreeAssigned({ of: "stmt", node: s }, next, out);
      return;
    }
    for (const s of item.node)
      collectFreeAssigned({ of: "stmt", node: s }, shadowed, out);
    return;
  }
  if (item.of === "expr") {
    const e = item.node;
    if (e.kind === "assign" && e.target.kind === "ident") {
      if (!shadowed.has(e.target.name)) out.add(e.target.name);
    } else if (e.kind === "update" && e.operand.kind === "ident") {
      if (!shadowed.has(e.operand.name)) out.add(e.operand.name);
    } else if (e.kind === "destructure") {
      for (const n of patternNames(e.pattern))
        if (!shadowed.has(n)) out.add(n);
    } else if (e.kind === "arrow" || e.kind === "function") {
      let params: string[] = [];
      for (const p of e.params) params.push(...patternNames(p.pattern));
      const next =
        params.length > 0 ? withShadowedNames(shadowed, params) : undefined;
      forEachChild(item, (c) =>
        collectFreeAssigned(c, next !== undefined ? next : shadowed, out),
      );
      return;
    }
  } else if (item.of === "stmt") {
    const s = item.node;
    if (s.kind === "function") {
      let params: string[] = [];
      for (const p of s.params) params.push(...patternNames(p.pattern));
      const next =
        params.length > 0 ? withShadowedNames(shadowed, params) : undefined;
      forEachChild(item, (c) =>
        collectFreeAssigned(c, next !== undefined ? next : shadowed, out),
      );
      return;
    }
    if (s.kind === "for" && s.init !== undefined) {
      let added = new Set<string>();
      addDeclaredNames(s.init, added);
      if (added.size > 0) {
        const next = withShadowedSet(shadowed, added);
        forEachChild(item, (c) => collectFreeAssigned(c, next, out));
        return;
      }
    }
    if (s.kind === "forOf") {
      if (s.left.kind === "let") {
        let added = new Set<string>();
        addDeclaredNames(s.left, added);
        if (added.size > 0) {
          const next = withShadowedSet(shadowed, added);
          forEachChild(item, (c) => collectFreeAssigned(c, next, out));
          return;
        }
      } else if (
        s.left.kind === "ident" ||
        s.left.kind === "array" ||
        s.left.kind === "object"
      ) {
        for (const n of patternNames(s.left)) if (!shadowed.has(n)) out.add(n);
      }
    }
    if (s.kind === "forIn" && s.left.kind === "let") {
      let added = new Set<string>();
      addDeclaredNames(s.left, added);
      if (added.size > 0) {
        const next = withShadowedSet(shadowed, added);
        forEachChild(item, (c) => collectFreeAssigned(c, next, out));
        return;
      }
    }
    if (s.kind === "try" && s.param !== undefined) {
      collectFreeAssigned({ of: "stmts", node: s.block }, shadowed, out);
      if (s.handler !== undefined) {
        const next = withShadowedNames(shadowed, patternNames(s.param));
        collectFreeAssigned({ of: "stmts", node: s.handler }, next, out);
      }
      if (s.finalizer !== undefined)
        collectFreeAssigned({ of: "stmts", node: s.finalizer }, shadowed, out);
      return;
    }
  } else if (item.of === "classMember") {
    const m = item.node;
    if (
      m.kind === "method" ||
      m.kind === "constructor" ||
      m.kind === "set"
    ) {
      let params: string[] = [];
      for (const p of m.params) params.push(...patternNames(p.pattern));
      const next =
        params.length > 0 ? withShadowedNames(shadowed, params) : undefined;
      forEachChild(item, (c) =>
        collectFreeAssigned(c, next !== undefined ? next : shadowed, out),
      );
      return;
    }
  } else if (item.of === "objectProp") {
    const p = item.node;
    if (p.kind === "method" || p.kind === "set") {
      let params: string[] = [];
      for (const q of p.params) params.push(...patternNames(q.pattern));
      const next =
        params.length > 0 ? withShadowedNames(shadowed, params) : undefined;
      forEachChild(item, (c) =>
        collectFreeAssigned(c, next !== undefined ? next : shadowed, out),
      );
      return;
    }
  }
  forEachChild(item, (c) => collectFreeAssigned(c, shadowed, out));
}

// All unshadowed variable names assigned within these statements in a single AST pass.
export function freeAssignedNames(body: Ref<Stmt[]>): Set<string> {
  let out = new Set<string>();
  collectFreeAssigned({ of: "stmts", node: body }, new Set<string>(), out);
  return out;
}

// All unshadowed variable names assigned within one statement in a single AST pass.
export function freeAssignedNamesIn(s: Ref<Stmt>): Set<string> {
  let out = new Set<string>();
  collectFreeAssigned({ of: "stmt", node: s }, new Set<string>(), out);
  return out;
}

function declaresStmt(s: Ref<Stmt>, name: string): boolean {
  if (s.kind === "let")
    return s.declarations.some((x) => patternNames(x.target).includes(name));
  if (s.kind === "function") return s.name === name;
  return s.kind === "class" && s.name === name;
}

function declares(list: Ref<Stmt[]>, name: string): boolean {
  return list.some((s) => declaresStmt(s, name));
}

// Whether a piece of syntax assigns the variable `name` of its own, or for `reads` names it at all.
function assignsOwnNode(item: AnyNode, name: string, reads = false): boolean {
  if (item.of === "stmts") {
    if (declares(item.node, name)) return false;
    return item.node.some((s) =>
      assignsOwnNode({ of: "stmt", node: s }, name, reads),
    );
  }
  if (item.of === "expr") {
    const e = item.node;
    if (reads && e.kind === "ident" && e.name === name) return true;
    if (
      (e.kind === "assign" &&
        e.target.kind === "ident" &&
        e.target.name === name) ||
      (e.kind === "update" &&
        e.operand.kind === "ident" &&
        e.operand.name === name)
    ) {
      return true;
    }
    if (e.kind === "destructure" && patternNames(e.pattern).includes(name)) {
      return true;
    }
    if (
      e.kind === "arrow" &&
      e.params.some((p) => patternNames(p.pattern).includes(name))
    )
      return false;
    if (
      e.kind === "function" &&
      e.params.some((p) => patternNames(p.pattern).includes(name))
    )
      return false;
  } else if (item.of === "stmt") {
    const s = item.node;
    if (
      s.kind === "function" &&
      s.params.some((p) => patternNames(p.pattern).includes(name))
    )
      return false;
    if (s.kind === "for" && s.init !== undefined && declaresStmt(s.init, name))
      return false;
    if (
      s.kind === "forOf" &&
      s.left.kind === "let" &&
      declaresStmt(s.left, name)
    )
      return false;
    if (
      s.kind === "forOf" &&
      (s.left.kind === "ident" ||
        s.left.kind === "array" ||
        s.left.kind === "object") &&
      patternNames(s.left).includes(name)
    )
      return true;
    if (
      s.kind === "forIn" &&
      s.left.kind === "let" &&
      declaresStmt(s.left, name)
    )
      return false;
    if (
      s.kind === "try" &&
      s.param !== undefined &&
      patternNames(s.param).includes(name)
    ) {
      if (
        !declares(s.block, name) &&
        s.block.some((b) =>
          assignsOwnNode({ of: "stmt", node: b }, name, reads),
        )
      )
        return true;
      if (
        s.finalizer !== undefined &&
        !declares(s.finalizer, name) &&
        s.finalizer.some((f) =>
          assignsOwnNode({ of: "stmt", node: f }, name, reads),
        )
      )
        return true;
      return false;
    }
  } else if (item.of === "classMember") {
    const m = item.node;
    if (
      m.kind === "method" &&
      m.params.some((p) => patternNames(p.pattern).includes(name))
    )
      return false;
    if (
      m.kind === "constructor" &&
      m.params.some((p) => patternNames(p.pattern).includes(name))
    )
      return false;
    if (
      m.kind === "set" &&
      m.params.some((p) => patternNames(p.pattern).includes(name))
    )
      return false;
  } else if (item.of === "objectProp") {
    const p = item.node;
    if (reads && p.kind === "shorthand" && p.name === name) return true;
    if (
      p.kind === "method" &&
      p.params.some((q) => patternNames(q.pattern).includes(name))
    )
      return false;
    if (
      p.kind === "set" &&
      p.params.some((q) => patternNames(q.pattern).includes(name))
    )
      return false;
  }
  let hit = false;
  forEachChild(item, (c) => {
    if (!hit && assignsOwnNode(c, name, reads)) hit = true;
  });
  return hit;
}

// Whether these statements assign `name` where it means the binding they start with. A part
// that declares the name again is passed over: a block or function body declaring it, a
// function taking it as a parameter, a loop declaring it in its head, a catch binding it. A
// switch case or other list declaring it is still read whole, which errs toward "assigned".
export function assignsOwn(body: Ref<Stmt[]>, name: string): boolean {
  return assignsOwnNode({ of: "stmts", node: body }, name);
}

// Whether one statement assigns the variable `name` of its own.
export function assignsOwnIn(s: Ref<Stmt>, name: string): boolean {
  return assignsOwnNode({ of: "stmt", node: s }, name);
}

// An expression without the marks around it that only change its type.
function bare(e: Ref<Expr>): Ref<Expr> {
  return e.kind === "nonNull" || e.kind === "as" || e.kind === "satisfies"
    ? bare(e.expr)
    : e;
}

// Whether these statements only read a variable: a field of it, or it itself in an operator, a
// template or an argument lent shared. Anything else could change which member of a union it holds.
// `shared` holds, for each function known to take some parameters as `Ref`, which those are, and
// `console` when it is the global one.
export function onlyReads(
  body: Ref<Stmt[]>,
  name: string,
  shared: Ref<Map<string, boolean[]>>,
): boolean {
  let uses = 0;
  let reads = 0;
  const named = (e: Ref<Expr>) => {
    const x = bare(e);
    return x.kind === "ident" && x.name === name;
  };
  walk({ of: "stmts", node: body }, (n) => {
    if (n.of === "stmt") {
      const s = n.node;
      if (
        (s.kind === "forOf" || s.kind === "forIn") &&
        (s.left.kind === "ident" ||
          s.left.kind === "array" ||
          s.left.kind === "object") &&
        patternNames(s.left).includes(name)
      )
        uses++;
      if (s.kind === "switch" && named(s.discriminant)) reads++;
      return;
    }
    if (n.of !== "expr") return;
    const e: Ref<Expr> = n.node;
    if (e.kind === "ident") {
      if (e.name === name) uses++;
    } else if (e.kind === "destructure") {
      if (patternNames(e.pattern).includes(name)) uses++;
    } else if (e.kind === "member") {
      if (named(e.object)) reads++;
    } else if (e.kind === "binary") {
      // What `??` gives may be the variable itself.
      if (e.op !== "??" && named(e.left)) reads++;
      if (e.op !== "??" && named(e.right)) reads++;
    } else if (e.kind === "template") {
      for (const x of e.exprs) if (named(x)) reads++;
    } else if (e.kind === "spread") {
      if (named(e.value)) reads++;
    } else if (e.kind === "tagged") {
      // The tag is a function its template's values are lent to.
      if (e.template.kind === "template")
        for (const x of e.template.exprs) if (named(x)) uses++;
    } else if (e.kind === "unary") {
      if (e.op === "typeof" && named(e.operand)) reads++;
    } else if (e.kind === "call") {
      if (
        e.callee.kind === "member" &&
        e.callee.object.kind === "ident" &&
        e.callee.object.name === "console" &&
        shared.has("console")
      ) {
        for (const x of e.args) if (named(x)) reads++;
      } else if (e.callee.kind === "ident") {
        const lent = shared.get(e.callee.name);
        if (lent !== undefined && !e.args.some((x) => x.kind === "spread"))
          for (let i: usize = 0; i < e.args.length && i < lent.length; i++)
            if (lent[i]! && named(e.args[i]!)) reads++;
      }
    } else if (e.kind === "object") {
      for (const p of e.props)
        if (p.kind === "shorthand" && p.name === name) uses++;
    }
  });
  return uses === reads;
}

// The variables a destructuring pattern assigns.
export function patternNames(p: Ref<Pattern>): string[] {
  let names: string[] = [];
  collectPatternNames(p, names);
  return names;
}

function collectPatternNames(p: Ref<Pattern>, names: Mut<string[]>): void {
  if (p.kind === "ident") names.push(p.name);
  else if (p.kind === "default") collectPatternNames(p.target, names);
  else if (p.kind === "array") {
    for (const x of p.elements)
      if (x !== undefined) collectPatternNames(x, names);
    if (p.rest !== undefined) collectPatternNames(p.rest, names);
  } else if (p.kind === "object") {
    for (const x of p.props) collectPatternNames(x.value, names);
    if (p.rest !== undefined) collectPatternNames(p.rest, names);
  }
}

function rootName(e: Ref<Expr>): string {
  if (e.kind === "member") return rootName(e.object);
  if (e.kind === "index") return rootName(e.object);
  if (e.kind === "nonNull") return rootName(e.expr);
  return e.kind === "ident" ? e.name : e.kind === "this" ? "this" : "";
}

// The roots of the fields and elements any assignment, `++`, `--` or destructuring in these
// statements writes, `this` among them: a loop writing one may reach a field narrowed before it.
export function fieldRoots(body: Ref<Stmt[]>): Set<string> {
  return fieldRootsOf({ of: "stmts", node: body });
}

// The variables whose fields one statement assigns.
export function fieldRootsIn(s: Ref<Stmt>): Set<string> {
  return fieldRootsOf({ of: "stmt", node: s });
}

function fieldRootsOf(node: AnyNode): Set<string> {
  let roots = new Set<string>();
  const add = (target: Ref<Expr> | undefined) => {
    if (target === undefined) return;
    if (target.kind === "member") roots.add(rootName(target.object));
    else if (target.kind === "index") roots.add(rootName(target.object));
  };
  walk(node, (item) => {
    if (item.of === "expr") {
      if (item.node.kind === "assign") add(item.node.target);
      else if (item.node.kind === "update") add(item.node.operand);
    }
    if (item.of === "pattern" && item.node.kind === "expr") add(item.node.expr);
  });
  return roots;
}
