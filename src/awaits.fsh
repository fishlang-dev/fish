import type { Expr, Span, Stmt } from "./parser.fsh";
import {
  forEachChild,
  pausesHere,
  walk,
  walkWhile,
  type AnyNode,
} from "./nodes.fsh";
import { innerOf, partOf } from "./places.fsh";
import { cloneExpr } from "./rebuild.fsh";
import { assignedIn, namesOwn } from "./flow.fsh";

// The pauses inside a statement's expressions, awaits in an async function and yields in a
// generator, that can run as statements of their own just before it, inner and earlier ones first.
// Each is reached on every run of the statement, so none sits past a `&&`, `||`, `??`, `?:` or `?.`,
// in a loop's condition or in a function; and nothing the statement runs before it has an effect, a
// call or an assignment, that pausing first would put after it. A pause the state machine already
// stops at, one making up a whole statement, initializer or `=` assignment's value, or a return's
// await, stays where it is.
//
// JavaScript reads what is written before a pause first, so a read the pause could change is given
// too, in its place among the pauses, for its value to be kept across them.
//
// A pipe whose right side pauses is given as a pause, since it runs as a declaration of its own,
// which `pipeOf` then finds. `topics` are the copies of a pipe's value written in the statement for
// `%`: the pipe read that value first of all, so each written past a pause is read before it.

// How what is read before a pause is used after it: as a `value`; for an object's parts, a
// `whole`, as a template reads one; as the `fields` or the `elements` a spread copies; as what is
// `picked`, for a choice such as `a ?? b` given to a call or reached into; as the `object` a call, or
// a longer path a pause is in, reaches into, `method` naming the one called on it; as what a
// compound assignment updates; as the `callee`, a function called by name; or as the `topic`, what a
// pipe was given, which is a `value` read before all else in the pipe.
export type ReadUse =
  | "value"
  | "whole"
  | "fields"
  | "elements"
  | "picked"
  | "object"
  | "update"
  | "callee"
  | "topic";

// A variable, a path of fields and elements, a choice such as `a ?? b`, or a test such as
// `a === b`, read before a pause. `within` is the assignment updating it, or the object literal it
// is a shorthand property of, `names` every variable the pauses after it name, with `this`, and
// `assigned` those they assign. The last of those pauses is `last`, written at `pause`.
export type EarlyRead = {
  kind: "read";
  e: Expr;
  use: ReadUse;
  within?: Expr;
  method?: string;
  names: Set<string>;
  assigned: Set<string>;
  assignedFields: Set<string>;
  last: usize;
  pause: Span;
};
export type Early = { kind: "pause"; e: Expr } | EarlyRead;

type Found = {
  early: Early[];
  effects: boolean;
  awaits: boolean;
  yields: boolean;
  stopping: Set<usize>;
};

export function pausesBefore(
  s: Ref<Stmt>,
  awaits: boolean,
  yields: boolean,
  topics: Ref<Expr[]>,
  stopping: Ref<Set<usize>>,
): Early[] {
  if (pipeOf(s) !== undefined) return [];
  let found: Found = {
    early: [],
    effects: false,
    awaits,
    yields,
    stopping: stopping.clone(),
  };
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
  const out = beforePauses(found.early);
  let first: Early[] = [];
  for (const t of topics) {
    let before: Found = {
      early: [],
      effects: false,
      awaits,
      yields,
      stopping: stopping.clone(),
    };
    reads(before, t, "topic");
    for (const x of out)
      if (x.kind === "pause" && x.e.end <= t.start)
        before.early.push({ kind: "pause", e: cloneExpr(x.e) });
    if (before.early.length > 1) {
      let read = beforePauses(before.early);
      first.push(read.shift()!);
    }
  }
  if (first.length === 0) return out;
  const kept = new Set<usize>(first.map((x) => x.e.id));
  for (const x of out)
    if (x.kind === "pause" || !kept.has(x.e.id)) first.push(copyOf(x));
  return first;
}

function copyOf(x: Ref<Early>): Early {
  return x.kind === "pause"
    ? { kind: "pause", e: cloneExpr(x.e) }
    : copyEarly(x);
}

export function copyEarly(x: Ref<EarlyRead>): EarlyRead {
  return {
    kind: "read",
    e: cloneExpr(x.e),
    use: x.use,
    within: x.within === undefined ? undefined : cloneExpr(x.within),
    method: x.method,
    names: new Set([...x.names]),
    assigned: new Set([...x.assigned]),
    assignedFields: new Set([...x.assignedFields]),
    last: x.last,
    pause: { start: x.pause.start, end: x.pause.end },
  };
}

export type Pipe = Extract<Expr, { kind: "pipe" }>;

// The pipe whose right side pauses that is all of what a statement runs, declares or returns.
export function pipeOf(s: Ref<Stmt>): Pipe | undefined {
  let e: Expr | undefined = undefined;
  if (s.kind === "expr" && s.expr.kind === "pipe") e = cloneExpr(s.expr);
  else if (s.kind === "return" && s.value?.kind === "pipe")
    e = cloneExpr(s.value!);
  else if (
    s.kind === "let" &&
    s.declarations.length === 1 &&
    s.declarations[0]!.init?.kind === "pipe"
  )
    e = cloneExpr(s.declarations[0]!.init!);
  if (e === undefined || e.kind !== "pipe" || !pausesInside(e.body))
    return undefined;
  return e;
}

// Whether `e` pauses, outside the functions written in it.
function pausesInside(e: Ref<Expr>): boolean {
  let found = false;
  walkWhile({ of: "expr", node: e }, (n) => {
    if (n.of === "stmt" && n.node.kind === "function") return false;
    if (
      n.of === "expr" &&
      (n.node.kind === "arrow" ||
        n.node.kind === "function" ||
        n.node.kind === "class")
    )
      return false;
    if (pausesHere(n)) found = true;
    return !found;
  });
  return found;
}

// Those of `early` that come before its last pause, each read knowing the pauses after it.
function beforePauses(early: Ref<Early[]>): Early[] {
  let out: Early[] = [];
  let names = new Set<string>();
  let assigned = new Set<string>();
  let assignedFields = new Set<string>();
  let last: usize | undefined = undefined;
  let pause: Span = { start: 0, end: 0 };
  for (let k = early.length; k > 0; k--) {
    const x: Ref<Early> = early[k - 1]!;
    if (x.kind === "pause") {
      if (last === undefined) {
        last = x.e.id;
        pause = { start: x.e.start, end: x.e.end };
      }
      let used = new Set<string>();
      let declared = new Set<string>();
      walk({ of: "expr", node: x.e }, (n) => {
        if (n.of === "pattern" && n.node.kind === "ident")
          declared.add(n.node.name);
        if (n.of === "stmt" && n.node.kind === "function")
          declared.add(n.node.name);
        if (n.of === "objectProp" && n.node.kind === "shorthand")
          used.add(n.node.name);
        if (n.of !== "expr") return;
        if (n.node.kind === "ident") used.add(n.node.name);
        if (n.node.kind === "this" || n.node.kind === "super")
          names.add("this");
        if (n.node.kind === "assign" && n.node.target.kind === "member") {
          const root = memberRoot(n.node.target.object);
          if (root !== "") assignedFields.add(`${root}.${n.node.target.name}`);
        }
      });
      // A closure's own variable may share its name with one outside it.
      for (const name of used)
        if (!declared.has(name) || namesOwn(x.e, name)) names.add(name);
      // What a destructuring assigns is named in its pattern alone.
      for (const name of assignedIn(x.e)) {
        names.add(name);
        assigned.add(name);
      }
      out.push({ kind: "pause", e: cloneExpr(x.e) });
    } else if (last !== undefined) {
      out.push({
        kind: "read",
        e: cloneExpr(x.e),
        use: x.use,
        within: x.within === undefined ? undefined : cloneExpr(x.within),
        method: x.method,
        names: new Set([...names]),
        assigned: new Set([...assigned]),
        assignedFields: new Set([...assignedFields]),
        last,
        pause: { start: pause.start, end: pause.end },
      });
    }
  }
  out.reverse();
  return out;
}

// Whether reading `e` runs nothing and waits for nothing, but for a getter.
function pure(e: Ref<Expr>, stopping: Ref<Set<usize>>): boolean {
  switch (e.kind) {
    case "ident":
    case "this":
    case "int":
    case "float":
    case "string":
    case "bool":
    case "null":
      return true;
    case "unary":
      return (
        e.op !== "await" && e.op !== "delete" && pure(e.operand, stopping)
      );
    case "member":
      return pure(e.object, stopping);
    case "index":
      return pure(e.object, stopping) && pure(e.index, stopping);
    case "as":
      return !stopping.has(e.id) && pure(e.expr, stopping);
    case "nonNull":
    case "satisfies":
      return pure(e.expr, stopping);
    case "binary":
      return pure(e.left, stopping) && pure(e.right, stopping);
    default:
      return false;
  }
}

function reads(
  found: Mut<Found>,
  e: Ref<Expr>,
  use: ReadUse,
  within?: Expr,
  method?: string,
): void {
  found.early.push({
    kind: "read",
    e: cloneExpr(e),
    use,
    within,
    method,
    names: new Set<string>(),
    assigned: new Set<string>(),
    assignedFields: new Set<string>(),
    last: 0,
    pause: { start: 0, end: 0 },
  });
}

// Whether an expression pauses in a part of itself.
function pauses(e: Ref<Expr>): boolean {
  let found = false;
  walk({ of: "expr", node: e }, (n) => {
    if (pausesHere(n)) found = true;
  });
  return found;
}

// Whether `e` only tells something about its operands, whose values aren't needed once it has.
function tests(e: Ref<Expr>, stopping: Ref<Set<usize>>): boolean {
  if (e.kind === "unary") return e.op === "typeof" && pure(e, stopping);
  return e.kind === "binary" && TESTS.has(e.op) && pure(e, stopping);
}

const TESTS = new Set<string>([
  "===",
  "!==",
  "==",
  "!=",
  "<",
  ">",
  "<=",
  ">=",
  "in",
  "instanceof",
]);

// A literal takes the type of what it is used with, and never changes.
function fixed(e: Ref<Expr>): boolean {
  switch (e.kind) {
    case "int":
    case "float":
    case "string":
    case "bool":
      return true;
    case "unary":
      return fixed(e.operand);
    case "conditional":
      return fixed(e.then) && fixed(e.else);
    default:
      return false;
  }
}

// What is assigned to is reached before the value is: the object it is in, and an element's index.
function assigned(found: Mut<Found>, e: Ref<Expr>): void {
  if (e.kind === "ident") return;
  // A write goes where the object is, never into a copy of it.
  const use: ReadUse =
    e.kind === "member" || e.kind === "index"
      ? picks(e.object, found.stopping)
        ? "object"
        : "update"
      : "value";
  if (e.kind === "member") visitExpr(found, e.object, use);
  else if (e.kind === "index") {
    visitExpr(found, e.object, use);
    visitExpr(found, e.index, "value");
  } else if (e.kind === "nonNull") assigned(found, e.expr);
  else if (e.kind === "as") {
    assigned(found, e.expr);
    if (found.stopping.has(e.id)) found.effects = true;
  } else if (e.kind === "satisfies") assigned(found, e.expr);
  else visitExpr(found, e, "value");
}

function visitExpr(
  found: Mut<Found>,
  e: Ref<Expr>,
  use: ReadUse,
  method?: string,
): void {
  if (use !== "value" && picks(e, found.stopping)) reads(found, e, pickedAs(use));
  else if ((e.kind === "member" || e.kind === "index") && pure(e, found.stopping)) {
    indexes(found, e);
    reads(found, e, use, undefined, method);
  } else if (e.kind === "ident") reads(found, e, use, undefined, method);
  else if (e.kind === "nonNull") visitExpr(found, e.expr, use, method);
  else if (e.kind === "as") {
    if (found.stopping.has(e.id))
      visit(found, { of: "expr", node: e }, undefined);
    else visitExpr(found, e.expr, use, method);
  } else if (e.kind === "satisfies") visitExpr(found, e.expr, use, method);
  else visit(found, { of: "expr", node: e }, undefined);
}

// The indexes a path is read with, each before what it is read from is used: a pause may change one
// while what it named stays where it is.
function indexes(found: Mut<Found>, e: Ref<Expr>): void {
  const inner = unwrapped(e, found.stopping);
  if (inner.kind !== "member" && inner.kind !== "index") return;
  indexes(found, inner.object);
  if (inner.kind === "index") visitExpr(found, inner.index, "value");
}

// Whether `e` picks one of the values it names, with no pause in it.
function chooses(e: Ref<Expr>): boolean {
  return (
    (e.kind === "conditional" ||
      e.kind === "match" ||
      (e.kind === "binary" && e.op === "??")) &&
    !pauses(e)
  );
}

// How a choice is used where a value used as `use` is: what a call or a longer path reaches into is
// a copy of what it picks.
function pickedAs(use: ReadUse): ReadUse {
  return use === "object" ? "picked" : use;
}

// What `!`, `as` and `satisfies` are written on, or `e` itself.
function unwrapped<A extends Lifetime>(
  e: Ref<Expr, A>,
  stopping: Ref<Set<usize>>,
): Ref<Expr, A> {
  if (e.kind === "nonNull") return unwrapped(e.expr, stopping);
  if (e.kind === "as" && stopping.has(e.id)) return e;
  const inner = innerOf(e);
  return inner.id === e.id ? e : unwrapped(inner, stopping);
}

// Whether `e` is a choice, or a path from one that only reads places.
function picks(e: Ref<Expr>, stopping: Ref<Set<usize>>): boolean {
  const inner = unwrapped(e, stopping);
  if (chooses(inner)) return true;
  if (inner.kind !== "member" && inner.kind !== "index") return false;
  if (inner.kind === "index" && !pure(inner.index, stopping)) return false;
  return picks(inner.object, stopping);
}

// A call borrows a copy of what a choice picks, but for `c ? a : b`, which lends it `a` or `b`.
function argument(found: Mut<Found>, e: Ref<Expr>): void {
  if (unwrapped(e, found.stopping).kind !== "conditional" && picks(e, found.stopping))
    reads(found, e, "picked");
  else visit(found, { of: "expr", node: e }, undefined);
}

// An expression statement: `x = await e` stops where it is, as a bare `await e` does.
function statementExpr(found: Mut<Found>, e: Ref<Expr>): void {
  if (
    e.kind === "assign" &&
    e.op === "=" &&
    pause(found, e.value) &&
    rooted(e.target)
  ) {
    assigned(found, e.target);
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
  if (n.of === "objectProp" && n.node.kind === "spread") {
    visitExpr(found, n.node.value, "fields");
    return;
  }
  if (n.of !== "expr") {
    forEachChild(n, (c) => visit(found, c, undefined));
    return;
  }
  const e = n.node;
  switch (e.kind) {
    case "function":
    case "arrow":
    case "class":
    case "comptime":
      return;
    case "match":
      if (!pauses(e)) reads(found, e, "value");
      return;
    case "unary":
    case "yield":
      if (!pause(found, e)) {
        if (tests(e, found.stopping)) {
          reads(found, e, "value");
          return;
        }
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
      const outside = found.early.length;
      forEachChild(n, (c) => visit(found, c, undefined));
      // What it reads itself, after any pause inside it, is read as it starts.
      while (
        found.early.length > outside &&
        found.early[found.early.length - 1]!.kind === "read"
      )
        found.early.pop();
      found.early.push({ kind: "pause", e: cloneExpr(e) });
      found.effects = false;
      return;
    case "binary":
      if (tests(e, found.stopping)) {
        reads(found, e, "value");
        return;
      }
      if (e.op !== "&&" && e.op !== "||" && e.op !== "??") break;
      if (!pauses(e)) reads(found, e, "value");
      else visit(found, { of: "expr", node: e.left }, undefined);
      return;
    case "conditional":
      if (!(fixed(e.then) && fixed(e.else)) && !pauses(e))
        reads(found, e, "value");
      else visit(found, { of: "expr", node: e.cond }, undefined);
      return;
    case "pipe":
      if (!pausesInside(e.body)) break;
      if (found.effects) return;
      found.early.push({ kind: "pause", e: cloneExpr(e) });
      return;
    case "ident":
      reads(found, e, "value");
      return;
    case "as":
      visit(found, { of: "expr", node: e.expr }, undefined);
      if (found.stopping.has(e.id)) found.effects = true;
      return;
    case "member":
      if (picks(e, found.stopping)) reads(found, e, "value");
      else if (pure(e, found.stopping)) visitExpr(found, e, "value");
      else visitExpr(found, e.object, "object");
      return;
    case "index":
      if (picks(e, found.stopping)) {
        reads(found, e, "value");
        return;
      }
      if (pure(e, found.stopping)) {
        visitExpr(found, e, "value");
        return;
      }
      visitExpr(found, e.object, "object");
      if (!chained(e)) visit(found, { of: "expr", node: e.index }, undefined);
      return;
    case "spread":
      visitExpr(found, e.value, "elements");
      return;
    case "template":
      for (const x of e.exprs) visitExpr(found, x, "whole");
      return;
    case "object":
      for (const p of e.props) {
        if (p.kind === "shorthand")
          reads(
            found,
            {
              id: p.id,
              kind: "ident",
              name: p.name,
              start: p.start,
              end: p.end,
            },
            "value",
            cloneExpr(e),
          );
        else visit(found, { of: "objectProp", node: p }, undefined);
      }
      return;
    case "call":
      // A function called by name isn't kept, so it is read only to see whether a pause gives
      // the name another. A method's object is reached as it is.
      if (e.callee.kind === "member") {
        visitExpr(found, e.callee.object, "object", e.callee.name);
        if (pure(e.callee, found.stopping)) reads(found, e.callee, "callee");
      } else if (e.callee.kind === "index") assigned(found, e.callee);
      else if (e.callee.kind === "ident") reads(found, e.callee, "callee");
      else visit(found, { of: "expr", node: e.callee }, undefined);
      if (!chained(e)) for (const a of e.args) argument(found, a);
      found.effects = true;
      return;
    case "assign":
      assigned(found, e.target);
      if (e.op !== "&&=" && e.op !== "||=" && e.op !== "??=") {
        if (e.op !== "=") reads(found, e.target, "update", cloneExpr(e));
        visit(found, { of: "expr", node: e.value }, undefined);
      }
      found.effects = true;
      return;
    case "new":
      visit(found, { of: "expr", node: e.callee }, undefined);
      if (e.args !== undefined) for (const a of e.args) argument(found, a);
      found.effects = true;
      return;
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

// The root variable name (or "this") of a member assignment target, or "".
function memberRoot(e: Ref<Expr>): string {
  if (e.kind === "ident") return e.name;
  if (e.kind === "this") return "this";
  if (e.kind === "member") return memberRoot(e.object);
  if (e.kind === "index") return memberRoot(e.object);
  if (e.kind === "nonNull") return memberRoot(e.expr);
  if (e.kind === "as") return memberRoot(e.expr);
  if (e.kind === "satisfies") return memberRoot(e.expr);
  return "";
}
