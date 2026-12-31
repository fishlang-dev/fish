import type { Expr, Pattern, Span, Stmt, TypeNode } from "./parser.fsh";
import {
  forEachChild,
  pausesHere,
  renumberExpr,
  walk,
  walkWhile,
  type AnyNode,
} from "./nodes.fsh";
import { innerOf, partOf } from "./places.fsh";
import { cloneExpr, cloneStmt, cloneTypeNode } from "./rebuild.fsh";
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
export type EarlyEffect = {
  kind: "effect";
  e: Expr;
  discard: boolean;
};
export type EarlyBranch = {
  kind: "branch";
  e: Expr;
  discard: boolean;
};
export type Early =
  { kind: "pause"; e: Expr } | EarlyRead | EarlyEffect | EarlyBranch;

type Found = {
  early: Early[];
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
    awaits,
    yields,
    stopping: stopping.clone(),
  };
  if (s.kind === "expr") statementExpr(found, s.expr);
  else if (s.kind === "let") {
    for (const d of s.declarations) {
      if (d.init === undefined) continue;
      const stays = pause(found, d.init!);
      root(found, d.init!, stays, false);
    }
  } else if (s.kind === "return") {
    if (s.value !== undefined) root(found, s.value!, awaited(s.value!), false);
  } else if (s.kind === "throw") root(found, s.value, false, false);
  else if (s.kind === "if") root(found, s.cond, false, false);
  else if (s.kind === "switch") root(found, s.discriminant, false, false);
  else if (s.kind === "forOf" && !s.await) root(found, s.right, false, false);
  const out = beforePauses(found.early);
  let first: Early[] = [];
  for (const t of topics) {
    let before: Found = {
      early: [],
      awaits,
      yields,
      stopping: stopping.clone(),
    };
    reads(before, t, "topic");
    for (const x of out)
      if ((x.kind === "pause" || x.kind === "branch") && x.e.end <= t.start)
        before.early.push({ kind: "pause", e: cloneExpr(x.e) });
    if (before.early.length > 1) {
      let read = beforePauses(before.early);
      first.push(read.shift()!);
    }
  }
  if (first.length === 0) return out;
  const kept = new Set<usize>(first.map((x) => x.e.id));
  for (const x of out)
    if (x.kind !== "read" || !kept.has(x.e.id)) first.push(copyOf(x));
  return first;
}

function copyOf(x: Ref<Early>): Early {
  if (x.kind === "pause") return { kind: "pause", e: cloneExpr(x.e) };
  if (x.kind === "effect")
    return { kind: "effect", e: cloneExpr(x.e), discard: x.discard };
  if (x.kind === "branch")
    return { kind: "branch", e: cloneExpr(x.e), discard: x.discard };
  return copyEarly(x);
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

// Whether `e` has an await (when `awaits`) or a non-delegating yield (when `yields`), outside
// nested functions, arrows, classes and comptime blocks.
export function hasPause(
  e: Ref<Expr>,
  awaits: boolean,
  yields: boolean,
): boolean {
  let found = false;
  walkWhile({ of: "expr", node: e }, (n) => {
    if (n.of === "stmt" && n.node.kind === "function") return false;
    if (
      n.of === "expr" &&
      (n.node.kind === "arrow" ||
        n.node.kind === "function" ||
        n.node.kind === "class" ||
        n.node.kind === "comptime")
    )
      return false;
    if (
      n.of === "expr" &&
      ((awaits && n.node.kind === "unary" && n.node.op === "await") ||
        (yields && n.node.kind === "yield" && !n.node.delegate))
    )
      found = true;
    return !found;
  });
  return found;
}

function stmtHasPause(s: Ref<Stmt>, awaits: boolean, yields: boolean): boolean {
  let found = false;
  walkWhile({ of: "stmt", node: s }, (n) => {
    if (n.of === "stmt" && n.node.kind === "function") return false;
    if (
      n.of === "expr" &&
      (n.node.kind === "arrow" ||
        n.node.kind === "function" ||
        n.node.kind === "class" ||
        n.node.kind === "comptime")
    )
      return false;
    if (
      n.of === "expr" &&
      ((awaits && n.node.kind === "unary" && n.node.op === "await") ||
        (yields && n.node.kind === "yield" && !n.node.delegate))
    )
      found = true;
    return !found;
  });
  return found;
}

// Lowers a `while`, `do ... while`, or `for` loop (optionally labeled) whose head, condition, or
// update contains a pause into `while (true)` with the condition/update inside the loop body so
// `pausesApart` can split them while preserving `break`, `continue`, and labels.
export function lowerPausingLoop(
  s: Ref<Stmt>,
  awaits: boolean,
  yields: boolean,
  freshId: () => usize,
): { stmt: Stmt; assigned: string[] } | undefined {
  let labels: { label: string; start: usize; end: usize }[] = [];
  let cur: Stmt = cloneStmt(s);
  while (cur.kind === "labeled") {
    labels.push({ label: cur.label, start: cur.start, end: cur.end });
    cur = cloneStmt(cur.body);
  }
  const wrapLabels = (inner: Stmt): Stmt => {
    let out = inner;
    for (let k = labels.length; k > 0; k--) {
      const l: Ref<{ label: string; start: usize; end: usize }> =
        labels[k - 1]!;
      out = {
        id: freshId(),
        kind: "labeled",
        label: l.label.clone(),
        body: out,
        start: l.start,
        end: l.end,
      };
    }
    return out;
  };
  const guardBreak = (cond: Ref<Expr>): Stmt => {
    const at = { start: cond.start, end: cond.end };
    const brk: Stmt = {
      id: freshId(),
      kind: "break",
      label: undefined,
      ...at,
    };
    return {
      id: freshId(),
      kind: "if",
      cond: cloneExpr(cond),
      then: [],
      else: [brk],
      ...at,
    };
  };
  const boolLit = (value: boolean, at: Ref<Span>): Expr => ({
    id: freshId(),
    kind: "bool",
    value,
    start: at.start,
    end: at.end,
  });
  const identExpr = (name: string, at: Ref<Span>): Expr => ({
    id: freshId(),
    kind: "ident",
    name,
    start: at.start,
    end: at.end,
  });
  const letDecl = (
    keyword: "let" | "const",
    name: string,
    init: Expr | undefined,
    at: Ref<Span>,
  ): Stmt => {
    const target: Pattern = {
      id: freshId(),
      kind: "ident",
      name,
      start: at.start,
      end: at.end,
    };
    return {
      id: freshId(),
      kind: "let",
      keyword,
      declarations: [
        {
          id: freshId(),
          target,
          type: undefined,
          init,
          start: at.start,
          end: at.end,
        },
      ],
      start: at.start,
      end: at.end,
    };
  };
  const assignStmt = (name: string, value: Expr, at: Ref<Span>): Stmt => ({
    id: freshId(),
    kind: "expr",
    expr: {
      id: freshId(),
      kind: "assign",
      op: "=",
      target: identExpr(name, at),
      value,
      start: at.start,
      end: at.end,
    },
    start: at.start,
    end: at.end,
  });

  if (cur.kind === "while") {
    if (!hasPause(cur.cond, awaits, yields)) return undefined;
    const at = { start: cur.start, end: cur.end };
    let body: Stmt[] = [guardBreak(cur.cond)];
    for (const b of cur.body) body.push(cloneStmt(b));
    const loop: Stmt = {
      id: freshId(),
      kind: "while",
      cond: boolLit(true, { start: cur.cond.start, end: cur.cond.end }),
      body,
      ...at,
    };
    return { stmt: wrapLabels(loop), assigned: [] };
  }

  if (cur.kind === "doWhile") {
    if (!hasPause(cur.cond, awaits, yields)) return undefined;
    const at = { start: cur.start, end: cur.end };
    const condAt = { start: cur.cond.start, end: cur.cond.end };
    const flag = `first ${cur.id}`;
    const check: Stmt = {
      id: freshId(),
      kind: "if",
      cond: identExpr(flag, condAt),
      then: [assignStmt(flag, boolLit(false, condAt), condAt)],
      else: [guardBreak(cur.cond)],
      ...condAt,
    };
    let innerBody: Stmt[] = [];
    for (const b of cur.body) innerBody.push(cloneStmt(b));
    const bodyBlock: Stmt = {
      id: freshId(),
      kind: "block",
      body: innerBody,
      ...at,
    };
    const loop: Stmt = {
      id: freshId(),
      kind: "while",
      cond: boolLit(true, condAt),
      body: [check, bodyBlock],
      ...at,
    };
    const outer: Stmt = {
      id: freshId(),
      kind: "block",
      body: [letDecl("let", flag, boolLit(true, at), at), wrapLabels(loop)],
      ...at,
    };
    return { stmt: outer, assigned: [flag] };
  }

  if (cur.kind === "for") {
    if (
      cur.init !== undefined &&
      cur.init.kind === "let" &&
      (cur.init.keyword === "using" || cur.init.keyword === "await using")
    )
      return undefined;
    const initPauses =
      cur.init !== undefined && stmtHasPause(cur.init, awaits, yields);
    const testPauses =
      cur.test !== undefined && hasPause(cur.test, awaits, yields);
    const updatePauses =
      cur.update !== undefined && hasPause(cur.update, awaits, yields);
    if (!initPauses && !testPauses && !updatePauses) return undefined;
    const at = { start: cur.start, end: cur.end };
    let outerBody: Stmt[] = [];
    let assigned: string[] = [];
    if (cur.init !== undefined) outerBody.push(cloneStmt(cur.init));
    let loopBody: Stmt[] = [];
    if (cur.update !== undefined) {
      const updAt = { start: cur.update.start, end: cur.update.end };
      const flag = `first ${cur.id}`;
      assigned.push(flag);
      outerBody.push(letDecl("let", flag, boolLit(true, updAt), updAt));
      let updStmts: Stmt[] = [];
      if (cur.update.kind === "sequence") {
        for (const part of cur.update.exprs) {
          updStmts.push({
            id: freshId(),
            kind: "expr",
            expr: cloneExpr(part),
            start: part.start,
            end: part.end,
          });
        }
      } else {
        updStmts.push({
          id: freshId(),
          kind: "expr",
          expr: cloneExpr(cur.update),
          ...updAt,
        });
      }
      loopBody.push({
        id: freshId(),
        kind: "if",
        cond: identExpr(flag, updAt),
        then: [assignStmt(flag, boolLit(false, updAt), updAt)],
        else: updStmts,
        ...updAt,
      });
    }
    if (cur.test !== undefined) loopBody.push(guardBreak(cur.test));
    let innerBody: Stmt[] = [];
    for (const b of cur.body) innerBody.push(cloneStmt(b));
    loopBody.push({
      id: freshId(),
      kind: "block",
      body: innerBody,
      ...at,
    });
    const loop: Stmt = {
      id: freshId(),
      kind: "while",
      cond: boolLit(true, at),
      body: loopBody,
      ...at,
    };
    outerBody.push(wrapLabels(loop));
    const outer: Stmt = {
      id: freshId(),
      kind: "block",
      body: outerBody,
      ...at,
    };
    return { stmt: outer, assigned };
  }

  return undefined;
}

// Lowers a short-circuiting expression (`&&`, `||`, `??`, `?:`, optional chain `?.`, or logical
// assignment `&&=`, `||=`, `??=`) whose conditional/right part pauses into `if`/`else` statements
// so the pausing part runs only when reached.
export function lowerBranch(
  e: Ref<Expr>,
  discard: boolean,
  freshId: () => usize,
): {
  stmts: Stmt[];
  result: string | undefined;
  assigned: string[];
  madeUp: [string, string][];
} {
  const at = { start: e.start, end: e.end };
  const identExpr = (name: string, span: Ref<Span>): Expr => ({
    id: freshId(),
    kind: "ident",
    name,
    start: span.start,
    end: span.end,
  });
  const letDecl = (
    keyword: "let" | "const",
    name: string,
    init: Expr | undefined,
    span: Ref<Span>,
  ): Stmt => {
    const target: Pattern = {
      id: freshId(),
      kind: "ident",
      name,
      start: span.start,
      end: span.end,
    };
    return {
      id: freshId(),
      kind: "let",
      keyword,
      declarations: [
        {
          id: freshId(),
          target,
          type: undefined,
          init,
          start: span.start,
          end: span.end,
        },
      ],
      start: span.start,
      end: span.end,
    };
  };
  const exprStmt = (expr: Expr, span: Ref<Span>): Stmt => ({
    id: freshId(),
    kind: "expr",
    expr,
    start: span.start,
    end: span.end,
  });
  const assignChoice = (name: string, value: Expr, span: Ref<Span>): Stmt =>
    exprStmt(
      {
        id: freshId(),
        kind: "assign",
        op: "=",
        target: identExpr(name, span),
        value,
        start: span.start,
        end: span.end,
      },
      span,
    );
  const notNullCond = (expr: Expr, span: Ref<Span>): Expr => ({
    id: freshId(),
    kind: "binary",
    op: "!==",
    left: expr,
    right: { id: freshId(), kind: "null", start: span.start, end: span.end },
    start: span.start,
    end: span.end,
  });
  const freshCopy = (expr: Ref<Expr>): Expr =>
    renumberExpr(cloneExpr(expr), () => freshId());

  const choiceName = `choice ${e.id}`;
  let stmts: Stmt[] = [];
  let assigned: string[] = [];
  let madeUp: [string, string][] = [];

  if (e.kind === "binary" && (e.op === "&&" || e.op === "||")) {
    const rightAt = { start: e.right.start, end: e.right.end };
    const isAnd = e.op === "&&";
    if (discard) {
      let thenBody: Stmt[] = [];
      let elseBody: Stmt[] | undefined = undefined;
      if (isAnd) thenBody.push(exprStmt(cloneExpr(e.right), rightAt));
      else elseBody = [exprStmt(cloneExpr(e.right), rightAt)];
      stmts.push({
        id: freshId(),
        kind: "if",
        cond: cloneExpr(e.left),
        then: thenBody,
        else: elseBody,
        ...at,
      });
      return { stmts, result: undefined, assigned, madeUp };
    }
    const initBool: Expr = {
      id: freshId(),
      kind: "bool",
      value: e.op === "||",
      ...at,
    };
    stmts.push(letDecl("let", choiceName, initBool, at));
    assigned.push(choiceName);
    madeUp.push([choiceName, "this expression"]);
    let thenBody: Stmt[] = [];
    let elseBody: Stmt[] | undefined = undefined;
    if (isAnd)
      thenBody.push(assignChoice(choiceName, cloneExpr(e.right), rightAt));
    else elseBody = [assignChoice(choiceName, cloneExpr(e.right), rightAt)];
    stmts.push({
      id: freshId(),
      kind: "if",
      cond: cloneExpr(e.left),
      then: thenBody,
      else: elseBody,
      ...at,
    });
    return { stmts, result: choiceName, assigned, madeUp };
  }

  if (e.kind === "binary" && e.op === "??") {
    const leftAt = { start: e.left.start, end: e.left.end };
    const rightAt = { start: e.right.start, end: e.right.end };
    const reuse = purePlace(e.left);
    const leftName = `left ${e.id}`;
    if (!reuse) {
      stmts.push(letDecl("const", leftName, cloneExpr(e.left), leftAt));
      madeUp.push([leftName, "this expression"]);
    }
    const leftRef = () =>
      reuse ? freshCopy(e.left) : identExpr(leftName, leftAt);
    if (discard) {
      stmts.push({
        id: freshId(),
        kind: "if",
        cond: notNullCond(leftRef(), leftAt),
        then: [],
        else: [exprStmt(cloneExpr(e.right), rightAt)],
        ...at,
      });
      return { stmts, result: undefined, assigned, madeUp };
    }
    stmts.push(letDecl("let", choiceName, undefined, at));
    assigned.push(choiceName);
    madeUp.push([choiceName, "this expression"]);
    stmts.push({
      id: freshId(),
      kind: "if",
      cond: notNullCond(leftRef(), leftAt),
      then: [assignChoice(choiceName, leftRef(), leftAt)],
      else: [assignChoice(choiceName, cloneExpr(e.right), rightAt)],
      ...at,
    });
    return { stmts, result: choiceName, assigned, madeUp };
  }

  if (e.kind === "conditional") {
    const thenAt = { start: e.then.start, end: e.then.end };
    const elseAt = { start: e.else.start, end: e.else.end };
    if (discard) {
      stmts.push({
        id: freshId(),
        kind: "if",
        cond: cloneExpr(e.cond),
        then: [exprStmt(cloneExpr(e.then), thenAt)],
        else: [exprStmt(cloneExpr(e.else), elseAt)],
        ...at,
      });
      return { stmts, result: undefined, assigned, madeUp };
    }
    stmts.push(letDecl("let", choiceName, undefined, at));
    assigned.push(choiceName);
    madeUp.push([choiceName, "this expression"]);
    stmts.push({
      id: freshId(),
      kind: "if",
      cond: cloneExpr(e.cond),
      then: [assignChoice(choiceName, cloneExpr(e.then), thenAt)],
      else: [assignChoice(choiceName, cloneExpr(e.else), elseAt)],
      ...at,
    });
    return { stmts, result: choiceName, assigned, madeUp };
  }

  if (
    e.kind === "assign" &&
    (e.op === "&&=" || e.op === "||=" || e.op === "??=")
  ) {
    const targetAt = { start: e.target.start, end: e.target.end };
    const makeAssign = (): Stmt =>
      exprStmt(
        {
          id: freshId(),
          kind: "assign",
          op: "=",
          target: freshCopy(e.target),
          value: cloneExpr(e.value),
          ...at,
        },
        at,
      );
    const cond: Expr =
      e.op === "??="
        ? notNullCond(freshCopy(e.target), targetAt)
        : freshCopy(e.target);
    const isAnd = e.op === "&&=";
    if (discard) {
      let thenBody: Stmt[] = [];
      let elseBody: Stmt[] | undefined = undefined;
      if (isAnd) thenBody.push(makeAssign());
      else elseBody = [makeAssign()];
      stmts.push({
        id: freshId(),
        kind: "if",
        cond,
        then: thenBody,
        else: elseBody,
        ...at,
      });
      return { stmts, result: undefined, assigned, madeUp };
    }
    stmts.push(letDecl("let", choiceName, undefined, at));
    assigned.push(choiceName);
    madeUp.push([choiceName, "this expression"]);
    const makeRead = (): Stmt =>
      assignChoice(choiceName, freshCopy(e.target), targetAt);
    stmts.push({
      id: freshId(),
      kind: "if",
      cond,
      then: isAnd ? [makeAssign(), makeRead()] : [makeRead()],
      else: isAnd ? [makeRead()] : [makeAssign(), makeRead()],
      ...at,
    });
    return { stmts, result: choiceName, assigned, madeUp };
  }

  // Optional chain (`?.`): peel the leftmost optional link.
  const base = splitOptionalBase(e);
  const baseAt = { start: base.start, end: base.end };
  const reuse = purePlace(base);
  const baseName = `base ${e.id}`;
  if (!reuse) {
    stmts.push(letDecl("const", baseName, cloneExpr(base), baseAt));
    madeUp.push([baseName, "this expression"]);
  }
  const baseRef = () => (reuse ? freshCopy(base) : identExpr(baseName, baseAt));
  const tail = stripFirstOptional(e, baseRef(), () => freshId());
  if (discard) {
    stmts.push({
      id: freshId(),
      kind: "if",
      cond: notNullCond(baseRef(), baseAt),
      then: [exprStmt(tail, at)],
      else: undefined,
      ...at,
    });
    return { stmts, result: undefined, assigned, madeUp };
  }
  stmts.push(letDecl("let", choiceName, undefined, at));
  assigned.push(choiceName);
  madeUp.push([choiceName, "this expression"]);
  stmts.push({
    id: freshId(),
    kind: "if",
    cond: notNullCond(baseRef(), baseAt),
    then: [assignChoice(choiceName, tail, at)],
    else: [assignChoice(choiceName, identExpr("undefined", at), at)],
    ...at,
  });
  return { stmts, result: choiceName, assigned, madeUp };
}

// Whether `e` is a simple variable or non-optional member chain on one, so testing it directly
// narrows it without moving out of it.
function purePlace(e: Ref<Expr>): boolean {
  if (e.kind === "ident" || e.kind === "this") return true;
  if (e.kind === "member" && !e.optional) return purePlace(e.object);
  return false;
}

// Collects the names, assignments, and assigned fields referenced inside an expression.
function collectEffects(
  e: Ref<Expr>,
  names: Mut<Set<string>>,
  assigned: Mut<Set<string>>,
  assignedFields: Mut<Set<string>>,
): void {
  let used = new Set<string>();
  let declared = new Set<string>();
  walk({ of: "expr", node: e }, (n) => {
    if (n.of === "pattern" && n.node.kind === "ident")
      declared.add(n.node.name);
    if (n.of === "stmt" && n.node.kind === "function")
      declared.add(n.node.name);
    if (n.of === "objectProp" && n.node.kind === "shorthand")
      used.add(n.node.name);
    if (n.of !== "expr") return;
    if (n.node.kind === "ident") used.add(n.node.name);
    if (n.node.kind === "this" || n.node.kind === "super") names.add("this");
    if (n.node.kind === "assign" && n.node.target.kind === "member") {
      const root = memberRoot(n.node.target.object);
      if (root !== "") assignedFields.add(`${root}.${n.node.target.name}`);
    }
  });
  // A closure's own variable may share its name with one outside it.
  for (const name of used)
    if (!declared.has(name) || namesOwn(e, name)) names.add(name);
  // What a destructuring assigns is named in its pattern alone.
  for (const name of assignedIn(e)) {
    names.add(name);
    assigned.add(name);
  }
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
    if (x.kind === "pause" || x.kind === "branch") {
      if (last === undefined) {
        last = x.e.id;
        pause = { start: x.e.start, end: x.e.end };
      }
      collectEffects(x.e, names, assigned, assignedFields);
      out.push(copyOf(x));
    } else if (x.kind === "effect") {
      if (last !== undefined) {
        collectEffects(x.e, names, assigned, assignedFields);
        out.push(copyOf(x));
      }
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
      return e.op !== "await" && e.op !== "delete" && pure(e.operand, stopping);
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
    if (found.stopping.has(e.id))
      found.early.push({ kind: "effect", e: cloneExpr(e), discard: false });
  } else if (e.kind === "satisfies") assigned(found, e.expr);
  else visitExpr(found, e, "value");
}

function visitExpr(
  found: Mut<Found>,
  e: Ref<Expr>,
  use: ReadUse,
  method?: string,
): void {
  if (use !== "value" && picks(e, found.stopping))
    reads(found, e, pickedAs(use));
  else if (
    (e.kind === "member" || e.kind === "index") &&
    pure(e, found.stopping)
  ) {
    indexes(found, e);
    reads(found, e, use, undefined, method);
  } else if (e.kind === "ident") reads(found, e, use, undefined, method);
  else if (e.kind === "nonNull") visitExpr(found, e.expr, use, method);
  else if (e.kind === "as") {
    if (found.stopping.has(e.id))
      visit(found, { of: "expr", node: e }, undefined, false);
    else visitExpr(found, e.expr, use, method);
  } else if (e.kind === "satisfies") visitExpr(found, e.expr, use, method);
  else visit(found, { of: "expr", node: e }, undefined, false);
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
  if (
    unwrapped(e, found.stopping).kind !== "conditional" &&
    picks(e, found.stopping)
  )
    reads(found, e, "picked");
  else visit(found, { of: "expr", node: e }, undefined, false);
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
    root(found, e.value, true, false);
  } else {
    const stays = pause(found, e);
    root(found, e, stays, true);
  }
}

function root(
  found: Mut<Found>,
  e: Ref<Expr>,
  stays: boolean,
  discard: boolean,
): void {
  visit(found, { of: "expr", node: e }, stays ? e.id : undefined, discard);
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

// Whether an optional chain has a pause in any link at or after its leftmost `?.` (excluding the
// base evaluated before that `?.`).
function chainPausesAfterOptional(
  e: Ref<Expr>,
  awaits: boolean,
  yields: boolean,
): boolean {
  let chain: Ref<Expr>[] = [];
  let cur: Ref<Expr> | undefined = e;
  while (cur !== undefined) {
    const link: Ref<Expr> = cur!;
    chain.push(link);
    if (
      link.kind !== "member" &&
      link.kind !== "index" &&
      link.kind !== "call" &&
      link.kind !== "nonNull"
    )
      break;
    cur = linkOf(link);
  }
  // Walk from innermost to outermost; once we hit the first `?.`, check index/args on it and all
  // outer links.
  let pastOpt = false;
  for (let k = chain.length; k > 0; k--) {
    const link = chain[k - 1]!;
    if (optional(link)) pastOpt = true;
    if (!pastOpt) continue;
    if (link.kind === "index" && hasPause(link.index, awaits, yields))
      return true;
    if (link.kind === "call") {
      for (const a of link.args) if (hasPause(a, awaits, yields)) return true;
    }
  }
  return false;
}

// The base expression immediately before the leftmost `?.` in an optional chain.
function splitOptionalBase<A extends Lifetime>(e: Ref<Expr, A>): Ref<Expr, A> {
  const next = linkOf(e);
  if (next !== undefined && chained(next)) return splitOptionalBase(next);
  return linkOf(e)!;
}

// Rebuilds an optional chain with its leftmost `?.` turned into a non-optional link whose base is
// replaced by `base`.
function stripFirstOptional(
  e: Ref<Expr>,
  base: Expr,
  freshId: () => usize,
): Expr {
  const next = linkOf(e);
  const deeper = next !== undefined && chained(next);
  if (e.kind === "member") {
    return {
      id: freshId(),
      kind: "member",
      object: deeper ? stripFirstOptional(e.object, base, freshId) : base,
      name: e.name,
      optional: deeper ? e.optional : false,
      start: e.start,
      end: e.end,
    };
  }
  if (e.kind === "index") {
    return {
      id: freshId(),
      kind: "index",
      object: deeper ? stripFirstOptional(e.object, base, freshId) : base,
      index: cloneExpr(e.index),
      optional: deeper ? e.optional : false,
      start: e.start,
      end: e.end,
    };
  }
  if (e.kind === "call") {
    let typeArgs: TypeNode[] = [];
    for (const t of e.typeArgs) typeArgs.push(cloneTypeNode(t));
    let args: Expr[] = [];
    for (const a of e.args) args.push(cloneExpr(a));
    return {
      id: freshId(),
      kind: "call",
      callee: deeper ? stripFirstOptional(e.callee, base, freshId) : base,
      typeArgs,
      args,
      optional: deeper ? e.optional : false,
      start: e.start,
      end: e.end,
    };
  }
  if (e.kind === "nonNull") {
    return {
      id: freshId(),
      kind: "nonNull",
      expr: deeper ? stripFirstOptional(e.expr, base, freshId) : base,
      start: e.start,
      end: e.end,
    };
  }
  return base;
}

function visit(
  found: Mut<Found>,
  n: AnyNode,
  stays: usize | undefined,
  topDiscard: boolean,
): void {
  if (n.of === "stmt" || n.of === "stmts") return;
  if (n.of === "objectProp" && n.node.kind === "spread") {
    visitExpr(found, n.node.value, "fields");
    return;
  }
  if (n.of !== "expr") {
    forEachChild(n, (c) => visit(found, c, undefined, false));
    return;
  }
  const e = n.node;
  if (
    (e.kind === "member" ||
      e.kind === "index" ||
      e.kind === "call" ||
      e.kind === "nonNull") &&
    chained(e) &&
    chainPausesAfterOptional(e, found.awaits, found.yields)
  ) {
    found.early.push({
      kind: "branch",
      e: cloneExpr(e),
      discard: topDiscard,
    });
    return;
  }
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
        forEachChild(n, (c) => visit(found, c, undefined, false));
        found.early.push({ kind: "effect", e: cloneExpr(e), discard: false });
        return;
      }
      if (e.id === stays) {
        forEachChild(n, (c) => visit(found, c, undefined, false));
        return;
      }
      const outside = found.early.length;
      forEachChild(n, (c) => visit(found, c, undefined, false));
      // What it reads or runs itself, after any pause inside it, runs as it starts.
      while (
        found.early.length > outside &&
        (found.early[found.early.length - 1]!.kind === "read" ||
          found.early[found.early.length - 1]!.kind === "effect")
      )
        found.early.pop();
      found.early.push({ kind: "pause", e: cloneExpr(e) });
      return;
    case "binary":
      if (tests(e, found.stopping)) {
        reads(found, e, "value");
        return;
      }
      if (e.op !== "&&" && e.op !== "||" && e.op !== "??") break;
      if (hasPause(e.right, found.awaits, found.yields)) {
        found.early.push({
          kind: "branch",
          e: cloneExpr(e),
          discard: topDiscard,
        });
        return;
      }
      if (!pauses(e)) reads(found, e, "value");
      else visit(found, { of: "expr", node: e.left }, undefined, false);
      return;
    case "conditional":
      if (
        hasPause(e.then, found.awaits, found.yields) ||
        hasPause(e.else, found.awaits, found.yields)
      ) {
        found.early.push({
          kind: "branch",
          e: cloneExpr(e),
          discard: topDiscard,
        });
        return;
      }
      if (!(fixed(e.then) && fixed(e.else)) && !pauses(e))
        reads(found, e, "value");
      else visit(found, { of: "expr", node: e.cond }, undefined, false);
      return;
    case "pipe":
      if (!pausesInside(e.body)) break;
      found.early.push({ kind: "pause", e: cloneExpr(e) });
      return;
    case "ident":
      reads(found, e, "value");
      return;
    case "as":
      if (
        found.stopping.has(e.id) &&
        !hasPause(e, found.awaits, found.yields)
      ) {
        found.early.push({ kind: "effect", e: cloneExpr(e), discard: false });
        return;
      }
      visit(found, { of: "expr", node: e.expr }, undefined, false);
      if (found.stopping.has(e.id))
        found.early.push({ kind: "effect", e: cloneExpr(e), discard: false });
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
      if (!chained(e))
        visit(found, { of: "expr", node: e.index }, undefined, false);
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
        else visit(found, { of: "objectProp", node: p }, undefined, false);
      }
      return;
    case "call":
      if (!hasPause(e, found.awaits, found.yields)) {
        found.early.push({ kind: "effect", e: cloneExpr(e), discard: false });
        return;
      }
      // A function called by name isn't kept, so it is read only to see whether a pause gives
      // the name another. A method's object is reached as it is.
      if (e.callee.kind === "member") {
        visitExpr(found, e.callee.object, "object", e.callee.name);
        if (pure(e.callee, found.stopping)) reads(found, e.callee, "callee");
      } else if (e.callee.kind === "index") assigned(found, e.callee);
      else if (e.callee.kind === "ident") reads(found, e.callee, "callee");
      else visit(found, { of: "expr", node: e.callee }, undefined, false);
      if (!chained(e)) for (const a of e.args) argument(found, a);
      found.early.push({ kind: "effect", e: cloneExpr(e), discard: false });
      return;
    case "assign":
      if (
        (e.op === "&&=" || e.op === "||=" || e.op === "??=") &&
        hasPause(e.value, found.awaits, found.yields)
      ) {
        assigned(found, e.target);
        found.early.push({
          kind: "branch",
          e: cloneExpr(e),
          discard: topDiscard,
        });
        return;
      }
      if (!hasPause(e, found.awaits, found.yields)) {
        found.early.push({ kind: "effect", e: cloneExpr(e), discard: false });
        return;
      }
      assigned(found, e.target);
      if (e.op !== "&&=" && e.op !== "||=" && e.op !== "??=") {
        if (e.op !== "=") reads(found, e.target, "update", cloneExpr(e));
        visit(found, { of: "expr", node: e.value }, undefined, false);
      }
      found.early.push({ kind: "effect", e: cloneExpr(e), discard: false });
      return;
    case "new":
      if (!hasPause(e, found.awaits, found.yields)) {
        found.early.push({ kind: "effect", e: cloneExpr(e), discard: false });
        return;
      }
      visit(found, { of: "expr", node: e.callee }, undefined, false);
      if (e.args !== undefined) for (const a of e.args) argument(found, a);
      found.early.push({ kind: "effect", e: cloneExpr(e), discard: false });
      return;
    case "tagged":
    case "update":
    case "destructure":
      if (!hasPause(e, found.awaits, found.yields)) {
        found.early.push({ kind: "effect", e: cloneExpr(e), discard: false });
        return;
      }
      forEachChild(n, (c) => visit(found, c, undefined, false));
      found.early.push({ kind: "effect", e: cloneExpr(e), discard: false });
      return;
    case "sequence":
      for (let idx: usize = 0; idx < e.exprs.length; idx++) {
        const part: Ref<Expr> = e.exprs[idx]!;
        if (idx + 1 < e.exprs.length) {
          if (!hasPause(part, found.awaits, found.yields))
            found.early.push({
              kind: "effect",
              e: cloneExpr(part),
              discard: true,
            });
          else visit(found, { of: "expr", node: part }, undefined, true);
        } else {
          visit(found, { of: "expr", node: part }, undefined, topDiscard);
        }
      }
      return;
    default:
      break;
  }
  forEachChild(n, (c) => visit(found, c, undefined, false));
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
