import type { Expr, Stmt } from "./parser.fsh";
import { forEachChild, type AnyNode } from "./nodes.fsh";
import { partOf } from "./places.fsh";
import { cloneExpr } from "./rebuild.fsh";

// The pauses inside a statement's expressions, awaits in an async function and yields in a
// generator, that can run as statements of their own just before it, inner and earlier ones first.
// Each is reached on every run of the statement, so none sits past a `&&`, `||`, `??`, `?:` or `?.`,
// in a loop's condition or in a function; and nothing the statement runs before it has an effect, a
// call or an assignment, that pausing first would put after it. A pause the state machine already
// stops at, one making up a whole statement, initializer or `=` assignment's value, or a return's
// await, stays where it is.
type Found = {
  pauses: Expr[];
  effects: boolean;
  awaits: boolean;
  yields: boolean;
};

export function pausesBefore(
  s: Ref<Stmt>,
  awaits: boolean,
  yields: boolean,
): Expr[] {
  let found: Found = { pauses: [], effects: false, awaits, yields };
  if (s.kind === "expr") statementExpr(found, s.expr);
  else if (s.kind === "let") {
    for (const d of s.declarations) {
      if (d.init === undefined) continue;
      const stays = pause(found, d.init!);
      root(found, d.init!, stays);
    }
  } else if (s.kind === "return") {
    if (s.value !== undefined) root(found, s.value!, awaited(s.value!));
  } else if (s.kind === "throw") root(found, s.value, false);
  else if (s.kind === "if") root(found, s.cond, false);
  else if (s.kind === "switch") root(found, s.discriminant, false);
  else if (s.kind === "forOf" && !s.await) root(found, s.right, false);
  return found.pauses;
}

// An expression statement: `x = await e` stops where it is, as a bare `await e` does.
function statementExpr(found: Mut<Found>, e: Ref<Expr>): void {
  if (
    e.kind === "assign" &&
    e.op === "=" &&
    pause(found, e.value) &&
    rooted(e.target)
  ) {
    root(found, e.target, false);
    root(found, e.value, true);
  } else {
    const stays = pause(found, e);
    root(found, e, stays);
  }
}

function root(found: Mut<Found>, e: Ref<Expr>, stays: boolean): void {
  visit(found, { of: "expr", node: e }, stays ? e.id : undefined);
}

const awaited = (e: Ref<Expr>) => e.kind === "unary" && e.op === "await";

function pause(found: Ref<Found>, e: Ref<Expr>): boolean {
  if (e.kind === "yield") return found.yields && !e.delegate;
  return found.awaits && awaited(e);
}

// The target of an `=` an await can be assigned to where it stops: a variable, or a field of one.
function rooted(target: Ref<Expr>): boolean {
  let at: Ref<Expr> = target;
  while (at.kind === "member") at = partOf(at);
  return at.kind === "ident" || at.kind === "this";
}

// Whether a link of the chain ending at `e` is written `?.`, so the rest may not run.
function chained(e: Ref<Expr>): boolean {
  if (optional(e)) return true;
  const next = linkOf(e);
  return next !== undefined && chained(next!);
}

function optional(e: Ref<Expr>): boolean {
  if (e.kind === "member") return e.optional;
  if (e.kind === "index") return e.optional;
  if (e.kind === "call") return e.optional;
  return false;
}

// What a link of a chain reads from, if it is one.
function linkOf(e: Ref<Expr>): Ref<Expr> | undefined {
  if (e.kind === "member") return e.object;
  if (e.kind === "index") return e.object;
  if (e.kind === "call") return e.callee;
  if (e.kind === "nonNull") return e.expr;
  return undefined;
}

function visit(found: Mut<Found>, n: AnyNode, stays: usize | undefined): void {
  if (n.of === "stmt" || n.of === "stmts") return;
  if (n.of !== "expr") {
    forEachChild(n, (c) => visit(found, c, undefined));
    return;
  }
  const e = n.node;
  switch (e.kind) {
    case "function":
    case "arrow":
    case "class":
    case "match":
    case "comptime":
      return;
    case "unary":
    case "yield":
      if (!pause(found, e)) {
        if (e.kind === "unary") break;
        forEachChild(n, (c) => visit(found, c, undefined));
        found.effects = true;
        return;
      }
      if (e.id === stays) {
        forEachChild(n, (c) => visit(found, c, undefined));
        return;
      }
      // Past an effect, pausing first would reorder the statement, so the pause is left to be
      // refused.
      if (found.effects) return;
      forEachChild(n, (c) => visit(found, c, undefined));
      found.pauses.push(cloneExpr(e));
      found.effects = false;
      return;
    case "binary":
      if (e.op !== "&&" && e.op !== "||" && e.op !== "??") break;
      visit(found, { of: "expr", node: e.left }, undefined);
      return;
    case "conditional":
      visit(found, { of: "expr", node: e.cond }, undefined);
      return;
    case "member":
      visit(found, { of: "expr", node: e.object }, undefined);
      return;
    case "index":
      visit(found, { of: "expr", node: e.object }, undefined);
      if (!chained(e)) visit(found, { of: "expr", node: e.index }, undefined);
      return;
    case "call":
      visit(found, { of: "expr", node: e.callee }, undefined);
      if (!chained(e))
        for (const a of e.args)
          visit(found, { of: "expr", node: a }, undefined);
      found.effects = true;
      return;
    case "assign":
      visit(found, { of: "expr", node: e.target }, undefined);
      if (e.op !== "&&=" && e.op !== "||=" && e.op !== "??=")
        visit(found, { of: "expr", node: e.value }, undefined);
      found.effects = true;
      return;
    case "new":
    case "tagged":
    case "update":
    case "destructure":
      forEachChild(n, (c) => visit(found, c, undefined));
      found.effects = true;
      return;
    default:
      break;
  }
  forEachChild(n, (c) => visit(found, c, undefined));
}
