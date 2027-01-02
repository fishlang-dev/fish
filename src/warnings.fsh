import {
  bodyOf,
  statementsOf,
  type Arenas,
  type BodyId,
  type InstanceId,
  type LocalId,
  type Instance,
  type Body,
} from "./arenas.fsh";
import { bodyWritten } from "./context.fsh";
import type { Tables } from "./compilation.fsh";
import type { Type } from "./typing.fsh";
import { isBlockingInstance, type EffectTable } from "./effects.fsh";
import { cancelHazards } from "./cancels.fsh";
import { deadStores } from "./deadstores.fsh";
import { deepCopies } from "./deepcopies.fsh";
import { intDivisions } from "./intdivision.fsh";
import { lostCopies } from "./lostcopies.fsh";
import { sequentialPromises } from "./seqpromise.fsh";
import { staleCopies } from "./stalecopies.fsh";
import { catalogued, CompileError, noted } from "./diag.fsh";
import { isTrue } from "./flow.fsh";
import { useful } from "./match.fsh";
import { walk, type AnyNode, type MacroSite, type NodeSet } from "./nodes.fsh";
import { cloneExpr, clonePattern } from "./rebuild.fsh";
import { forEachChild, nodeIdOf } from "./walk.fsh";
import type {
  Declarator,
  Expr,
  ObjectProp,
  Param,
  Pattern,
  Span,
  Stmt,
} from "./parser.fsh";
import { stdModuleAt, textAt, writtenAt } from "./program.fsh";
import { STD_BASE } from "./std.fsh";
import { externalDateWarnings, isQueryCall } from "./taint.fsh";

// What the compiler reports without failing the build: variables and parameters nothing reads,
// `let`s nothing changes, values overwritten before anything reads them, copies of a Map's values whose changes are lost, statements control can never reach, calls that block an async function's
// thread, database queries run once per row of another query, and state an await's cancellation
// could leave half-changed.

// Marks every node of a tree a macro made as `generated`, which no warning points into: their
// author can't change them. Given the site that applied the macro and the span of the declaration
// it was applied to, each span a node has outside that declaration, or the site's own, is held
// with the site, so an error raised there can name the macro and where it was applied.
export function markGenerated(
  generated: Mut<Tables["generated"]>,
  root: AnyNode,
  from?: { site: MacroSite; own: Span },
) {
  const site: i64 =
    from !== undefined ? (generated.site(from!.site) as i64) : -1;
  const own: Span =
    from !== undefined
      ? { start: from!.own.start, end: from!.own.end }
      : { start: 0, end: 0 };
  const at: Span =
    from !== undefined
      ? { start: from!.site.start, end: from!.site.end }
      : { start: 0, end: 0 };
  walk(root, (n) => {
    const id = nodeIdOf(n);
    if (id >= 0) generated.addId(id as usize);
    if (site < 0) return;
    const span = spanOfNode(n);
    if (span === undefined) return;
    const atSite = span.start === at.start && span.end === at.end;
    if (atSite || span.start < own.start || span.end > own.end)
      generated.at(span.start, span.end, site as usize);
  });
}

// The span of a node an error can point at.
function spanOfNode(n: Ref<AnyNode>): Span | undefined {
  if (n.of === "expr") return { start: n.node.start, end: n.node.end };
  if (n.of === "stmt") return { start: n.node.start, end: n.node.end };
  if (n.of === "typeNode") return { start: n.node.start, end: n.node.end };
  if (n.of === "classMember") return { start: n.node.start, end: n.node.end };
  if (n.of === "func") return { start: n.node.start, end: n.node.end };
  if (n.of === "param") return { start: n.node.start, end: n.node.end };
  if (n.of === "pattern") return { start: n.node.start, end: n.node.end };
  if (n.of === "declarator") return { start: n.node.start, end: n.node.end };
  if (n.of === "objectProp") return { start: n.node.start, end: n.node.end };
  return undefined;
}

// The warnings for a checked program, in source order. `required` says whether a body's parameters
// are a signature's to decide, as an export's, an override's or an interface method's are.
// `declarations` are the `let` statements and parameters that declare a name, as the checker met
// them; every other node an instance's `locals` holds is a use of one. `broken`, `continued` and
// `exhaustive` are the checker's: the targets a `break` leaves, the loops a `continue` repeats and
// the switches whose cases cover what they test.
export function warnings(
  tables: Mut<Tables>,
  compiled: Ref<InstanceId[]>,
  required: (b: Ref<Body>) => boolean,
  signed: (b: Ref<Body>) => boolean,
  mustUse: (t: Type) => string | undefined,
  broken: Ref<NodeSet<Stmt>>,
  continued: Ref<NodeSet<Stmt>>,
  exhaustive: Ref<NodeSet<Stmt>>,
  effects: Ref<EffectTable>,
): CompileError[] {
  let used = new Set<LocalId>();
  for (const l of tables.nestedUsed) used.add(l);
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    for (const at of i.locals.ids())
      if (!tables.declarations.has(at)) used.add(i.locals.getById(at)!);
    if (i.captures !== undefined)
      for (const from of i.captures.values())
        if (from !== "this") used.add(from);
    if (i.envs !== undefined)
      for (const e of i.envs.values()) for (const l of e.env) used.add(l);
    if (i.made !== undefined) {
      const lists = [...i.made.values()];
      for (const list of lists)
        for (const e of list) for (const l of e.env) used.add(l);
    }
  }
  // By where the name is written, since a generic body's instances, and a body checked again,
  // each declare it anew: it is unused only when no declaration of it is used.
  // A `let` could be a `const` when no declaration of it is changed and `const` could declare each.
  let found = new Map<
    usize,
    { name: string; param: boolean; used: boolean; constable: boolean }
  >();
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    const b = bodyOf(tables.arenas, i);
    if (i.retired === true || inStd(tables, b.start) || tables.generated.has(b))
      continue;
    for (const [node, lid] of i.locals) {
      if (!tables.declarations.has(node.id)) continue;
      const l = tables.arenas.localOf(lid);
      // A `using` binding holds its value to the end of its scope, which is its use.
      if (l.using === true) continue;
      // A parameter with a default is bound by the body's first statements, under its name.
      const param = l.param || tables.prologues.hasId(node.id);
      if (param && required(b)) continue;
      const at = l.param ? paramPattern(node) : variable(node);
      if (
        at === undefined ||
        at.kind !== "ident" ||
        tables.generated.has(at) ||
        tables.generated.hasId(node.id) ||
        !warnable(at.name)
      )
        continue;
      const seen = found.get(at.start);
      let entry =
        seen !== undefined
          ? seen
          : { name: at.name, param, used: false, constable: !param };
      entry.used = entry.used || used.has(lid);
      entry.constable =
        entry.constable &&
        tables.constable.has(lid) &&
        !tables.changed.has(lid);
      found.set(at.start, entry);
    }
  }
  let unreachable = new Map<usize, CompileError>();
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    const b = bodyOf(tables.arenas, i);
    if (!inStd(tables, b.start) && !tables.generated.has(b))
      unreachableIn(
        tables,
        statementsOf(tables.arenas, i),
        i,
        broken,
        continued,
        exhaustive,
        unreachable,
      );
  }
  let all: CompileError[] = [];
  for (const [start, e] of found) {
    if (!e.used)
      all.push(
        catalogued(
          "W0001",
          e.param ? "warnings.unusedParameter" : "warnings.unusedVariable",
          [e.name],
          start,
          start + e.name.length,
        ),
      );
    else if (e.constable)
      all.push(
        catalogued(
          "W0014",
          "warnings.couldBeConst",
          [e.name],
          start,
          start + e.name.length,
        ),
      );
  }
  all = all.concat([...unreachable.values()]);
  all = all.concat(unreachableArms(tables, compiled));
  all = all.concat(constantPatterns(tables, compiled));
  all = all.concat(blockingCalls(tables, compiled, effects));
  all = all.concat(deprecatedCalls(tables, compiled));
  all = all.concat(queriesInLoops(tables, compiled));
  all = all.concat(unusedThrows(tables, compiled, signed));
  all = all.concat(unusedResults(tables, compiled, mustUse));
  all = all.concat(rustBorrows(tables, compiled));
  all = all.concat(cancelHazards(tables, compiled));
  all = all.concat(deadStores(tables, compiled));
  all = all.concat(deepCopies(tables, compiled));
  all = all.concat(intDivisions(tables, compiled));
  all = all.concat(sequentialPromises(tables, compiled));
  all = all.concat(lostCopies(tables, compiled));
  all = all.concat(staleCopies(tables, compiled));
  all = all.concat(externalDateWarnings(tables, compiled));
  all.sort((a, b) => (a.start < b.start ? -1 : a.start > b.start ? 1 : 0));
  return all;
}

// A name `_` starts is meant to go unused, as in Rust and TypeScript; one that isn't an
// identifier is a variable the compiler made.
function warnable(name: string): boolean {
  return /^[A-Za-z$][\w$]*$/.test(name) && name !== "this";
}

// The pattern a parameter declares: of the nodes a name is declared by, only a parameter has no kind.
function paramPattern(
  node: Ref<Expr | Stmt | Param | ObjectProp>,
): Ref<Pattern> | undefined {
  return "kind" in node ? undefined : node.pattern;
}

// The name a `let` declares. A nested function is a `const` of the arrow it became, spanning the
// whole function, and is no variable.
function variable(
  s: Ref<Expr | Stmt | Param | ObjectProp>,
): Ref<Pattern> | undefined {
  if (!("kind" in s) || s.kind !== "let") return undefined;
  const d: Ref<Declarator> = s.declarations[0]!;
  if (
    d.init !== undefined &&
    d.init.kind === "arrow" &&
    d.init.start === d.target.start
  )
    return undefined;
  return d.target;
}

// What the warnings read of the node a binding is declared by, for a build that keeps nothing else
// of it: a parameter, or a `let` without its initializers. A loop, a `try` or a nested function
// names no variable here and would hold its whole body.
export function declaringName(
  node: Stmt | Param | Expr,
): Stmt | Param | undefined {
  if (!("kind" in node)) return node;
  if (node.kind !== "let" || variable(node) === undefined) return undefined;
  let kept = node;
  for (let i: usize = 0; i < kept.declarations.length; i++)
    kept.declarations[i]!.init = undefined;
  return kept;
}

// Reports the first statement after one control never passes, once per such run, in these
// statements and the blocks inside them.
function unreachableIn(
  tables: Ref<Tables>,
  stmts: Ref<Stmt[]>,
  i: Ref<Instance>,
  broken: Ref<NodeSet<Stmt>>,
  continued: Ref<NodeSet<Stmt>>,
  exhaustive: Ref<NodeSet<Stmt>>,
  out: Mut<Map<usize, CompileError>>,
) {
  for (let k: usize = 0; k < stmts.length; k++) {
    const s: Ref<Stmt> = stmts[k]!;
    unreachableInBlocks(tables, s, i, broken, continued, exhaustive, out);
    const why = leaves(tables.arenas, s, i, broken, continued, exhaustive);
    if (why === undefined) continue;
    for (let j = k + 1; j < stmts.length; j++) {
      const x: Ref<Stmt> = stmts[j]!;
      if (
        HOISTED.has(x.kind) ||
        (x.kind === "let" && variable(x) === undefined) ||
        tables.generated.has(x)
      )
        continue;
      if (x.start < STD_BASE)
        out.set(
          x.start,
          JUMPS.has(why)
            ? catalogued(
                "W0002",
                "warnings.unreachableAfterJump",
                [why],
                x.start,
                x.end,
              )
            : catalogued(
                "W0002",
                `warnings.unreachableAfter${why}`,
                [],
                x.start,
                x.end,
              ),
        );
      break;
    }
    return;
  }
}

const JUMPS = new Set(["return", "throw", "break", "continue"]);

// Declarations that stand anywhere in their block, as TypeScript's hoisting allows.
const HOISTED = new Set([
  "empty",
  "function",
  "typeAlias",
  "interface",
  "class",
  "enum",
  "declare",
]);

// What leaves a statement for good: a jump, by its keyword, or else, by the end of the key of the
// message saying so, a call typed `never` or a compound statement every path of which leaves, as
// `alwaysReturns` in flow.fsh decides but with `break` and `continue` leaving too, since neither
// falls through to the next statement. A `break` of the statement
// itself, as of a loop or a labeled block, lets control reach what follows.
function leaves(
  arenas: Ref<Arenas>,
  s: Ref<Stmt>,
  i: Ref<Instance>,
  broken: Ref<NodeSet<Stmt>>,
  continued: Ref<NodeSet<Stmt>>,
  exhaustive: Ref<NodeSet<Stmt>>,
): string | undefined {
  switch (s.kind) {
    case "return":
    case "throw":
    case "break":
    case "continue":
      return s.kind;
    case "expr": {
      if (s.expr.kind !== "call") return undefined;
      const t = i.types.get(s.expr);
      const callee = arenas.instanceOf(i.calls.get(s.expr));
      const returns =
        t !== undefined ? t : callee !== undefined ? callee.returns : undefined;
      return returns === "never" ? "Call" : undefined;
    }
    case "if":
      if (s.else === undefined) return undefined;
      return listLeaves(arenas, s.then, i, broken, continued, exhaustive) !==
        undefined &&
        listLeaves(arenas, s.else, i, broken, continued, exhaustive) !==
          undefined
        ? "If"
        : undefined;
    case "block":
    case "unsafe":
      return listLeaves(arenas, s.body, i, broken, continued, exhaustive);
    case "labeled":
      return broken.has(s)
        ? undefined
        : leaves(arenas, s.body, i, broken, continued, exhaustive);
    case "try": {
      const block =
        listLeaves(arenas, s.block, i, broken, continued, exhaustive) !==
          undefined &&
        (s.handler === undefined ||
          listLeaves(arenas, s.handler, i, broken, continued, exhaustive) !==
            undefined);
      return block ||
        (s.finalizer !== undefined &&
          listLeaves(arenas, s.finalizer, i, broken, continued, exhaustive) !==
            undefined)
        ? "Try"
        : undefined;
    }
    case "while":
      return isTrue(s.cond) && !broken.has(s) ? LOOP : undefined;
    case "for":
      return (s.test === undefined || isTrue(s.test)) && !broken.has(s)
        ? LOOP
        : undefined;
    case "doWhile":
      // A `continue` skips the rest of the body to test the condition.
      return !broken.has(s) &&
        (isTrue(s.cond) ||
          (listLeaves(arenas, s.body, i, broken, continued, exhaustive) !==
            undefined &&
            !continued.has(s)))
        ? LOOP
        : undefined;
    case "switch":
      // Every case falls through to the last body, so it decides, provided some case runs.
      if (
        s.cases.length === 0 ||
        broken.has(s) ||
        !(s.cases.some((c) => c.test === undefined) || exhaustive.has(s))
      )
        return undefined;
      return listLeaves(
        arenas,
        s.cases[s.cases.length - 1]!.body,
        i,
        broken,
        continued,
        exhaustive,
      ) !== undefined
        ? "Switch"
        : undefined;
    default:
      return undefined;
  }
}

const LOOP = "Loop";

// What leaves the first statement of these that leaves, after which the rest can't run.
function listLeaves(
  arenas: Ref<Arenas>,
  stmts: Ref<Stmt[]>,
  i: Ref<Instance>,
  broken: Ref<NodeSet<Stmt>>,
  continued: Ref<NodeSet<Stmt>>,
  exhaustive: Ref<NodeSet<Stmt>>,
): string | undefined {
  for (const s of stmts) {
    const why = leaves(arenas, s, i, broken, continued, exhaustive);
    if (why !== undefined) return why;
  }
  return undefined;
}

// Reports unreachable code in the statement lists directly inside a statement.
function unreachableInBlocks(
  tables: Ref<Tables>,
  s: Ref<Stmt>,
  i: Ref<Instance>,
  broken: Ref<NodeSet<Stmt>>,
  continued: Ref<NodeSet<Stmt>>,
  exhaustive: Ref<NodeSet<Stmt>>,
  out: Mut<Map<usize, CompileError>>,
): void {
  switch (s.kind) {
    case "if":
      unreachableIn(tables, s.then, i, broken, continued, exhaustive, out);
      if (s.else !== undefined)
        unreachableIn(tables, s.else, i, broken, continued, exhaustive, out);
      return;
    case "block":
    case "unsafe":
    case "comptime":
    case "while":
    case "doWhile":
    case "for":
    case "forOf":
    case "forIn":
      unreachableIn(tables, s.body, i, broken, continued, exhaustive, out);
      return;
    case "labeled":
      unreachableInBlocks(
        tables,
        s.body,
        i,
        broken,
        continued,
        exhaustive,
        out,
      );
      return;
    case "try":
      unreachableIn(tables, s.block, i, broken, continued, exhaustive, out);
      if (s.handler !== undefined)
        unreachableIn(tables, s.handler, i, broken, continued, exhaustive, out);
      if (s.finalizer !== undefined)
        unreachableIn(
          tables,
          s.finalizer,
          i,
          broken,
          continued,
          exhaustive,
          out,
        );
      return;
    case "switch":
      for (const c of s.cases)
        unreachableIn(tables, c.body, i, broken, continued, exhaustive, out);
      return;
    default:
      return;
  }
}

// Each call a user's async function or async arrow makes that blocks the thread it runs on, by
// where the call is written: of a function `@blocking` marks, or of sync functions that reach one.
// An async `main`'s own calls of a marked function are left out.
function blockingCalls(
  tables: Ref<Tables>,
  compiled: Ref<InstanceId[]>,
  effects: Ref<EffectTable>,
): CompileError[] {
  // Each instance's chain of calls to a blocking function; empty for none, and while being found.
  let chains = new Map<InstanceId, string[]>();
  let out = new Map<usize, CompileError>();
  for (const id of compiled) {
    const b = bodyOf(tables.arenas, tables.arenas.instanceOf(id));
    if (
      b.async !== true ||
      inStd(tables, b.start) ||
      tables.generated.has(b) ||
      tables.blockingTasks.has(b.start) ||
      // Written sync: only the checker runs it as async, so that the program's timers fire.
      tables.timerMains.hasId(b.id)
    )
      continue;
    // A program's async `main` blocks nothing else by calling a blocking function itself, as it
    // starts before any other task; what it calls that blocks still warns.
    const entry =
      b.name === "main" && b.closure === undefined && b.owner === undefined;
    blockingIn(tables, id, entry, effects, chains, out);
  }
  return [...out.values()];
}

// The blocking calls an async body makes, and those of the sync closures written in it.
function blockingIn(
  tables: Ref<Tables>,
  id: InstanceId,
  entry: boolean,
  effects: Ref<EffectTable>,
  chains: Mut<Map<InstanceId, string[]>>,
  out: Mut<Map<usize, CompileError>>,
): void {
  const i = tables.arenas.instanceOf(id);
  for (const at of i.calls.ids()) {
    const callee = i.calls.getById(at)!;
    // A closure written here is looked into on its own, at its calls.
    const called = bodyOf(tables.arenas, tables.arenas.instanceOf(callee));
    const span = i.calls.spanById(at);
    if (
      called.closure?.parent === id &&
      (called.blocking !== true || makes(called, span))
    )
      continue;
    if (!isBlockingInstance(effects, callee)) continue;
    let chain = chainOf(tables, callee, chains);
    if (
      chain.length === 0 ||
      (entry && chain.length === 1) ||
      span === undefined ||
      inStd(tables, span.start) ||
      tables.generated.hasId(at)
    )
      continue;
    // Named as written: std may run a call by another name, as `readFileSync(p, "utf8")` runs
    // `readFileSyncText`.
    const written = /^[\w$.]+(?=\s*(<.*>)?\s*\()/.exec(
      textAt(tables.files, span),
    );
    if (written !== null) chain[0] = written[0];
    out.set(
      span.start,
      chain.length === 1
        ? catalogued(
            "W0004",
            "warnings.blocking",
            [chain[0]!],
            span.start,
            span.end,
          )
        : catalogued(
            "W0004",
            "warnings.blockingThrough",
            [chain[0]!, chain[chain.length - 1]!, chain.join(" -> ")],
            span.start,
            span.end,
          ),
    );
  }
  for (const c of inlineClosures(tables, id))
    blockingIn(tables, c, entry, effects, chains, out);
}

// Whether what a body records at `at` only makes the closure `b`, where it is written.
function makes(b: Ref<Body>, at: Ref<Span | undefined>): boolean {
  return (
    b.closure !== undefined &&
    at !== undefined &&
    at.start === b.start &&
    at.end === b.end
  );
}

// The calls by which running an instance reaches a blocking function, from its own name to that
// function's. Empty when it reaches none, and for an async function or a generator, whose call
// only makes a future or a generator.
function chainOf(
  tables: Ref<Tables>,
  id: InstanceId,
  chains: Mut<Map<InstanceId, string[]>>,
): string[] {
  const known = chains.get(id);
  if (known !== undefined) return [...known];
  const b = bodyOf(tables.arenas, tables.arenas.instanceOf(id));
  if (b.blocking === true) {
    chains.set(id, [bodyWritten(b)]);
    return [bodyWritten(b)];
  }
  chains.set(id, []);
  if (
    b.async === true ||
    b.generator === true ||
    tables.blockingTasks.has(b.start)
  )
    return [];
  // std marks what of its own blocks: a sync std function that isn't marked, like 'Bun.spawn'
  // looking a command up on PATH, blocks only as briefly as any call does. Its overload
  // signatures, lowered to functions named with a space, are looked through to the implementation.
  if (inStd(tables, b.start) && !b.name.includes(" ")) return [];
  const i = tables.arenas.instanceOf(id);
  let found: string[] = [];
  for (const at of i.calls.ids()) {
    const callee = i.calls.getById(at)!;
    const called = bodyOf(tables.arenas, tables.arenas.instanceOf(callee));
    if (
      found.length === 0 &&
      !(called.blocking === true && makes(called, i.calls.spanById(at)))
    )
      found = chainOf(tables, callee, chains);
  }
  for (const c of inlineClosures(tables, id)) {
    if (found.length === 0) found = chainOf(tables, c, chains);
  }
  // A closure is named for the function it is written in, which the chain already names, and an
  // overload signature lowered to a function of its own, by a name with a space, for its
  // implementation.
  if (found.length > 0 && b.closure === undefined && !b.name.includes(" "))
    found.unshift(b.name);
  chains.set(id, [...found]);
  return found;
}

// The sync closures written directly in a body, which run on its thread unless `spawnBlocking`
// runs them, or `@blocking` marks them, whose calls warn.
function inlineClosures(tables: Ref<Tables>, id: InstanceId): InstanceId[] {
  let out: InstanceId[] = [];
  const i = tables.arenas.instanceOf(id);
  if (i.inner === undefined) return out;
  for (const c of i.inner) {
    const x = tables.arenas.instanceOf(c);
    const b = bodyOf(tables.arenas, x);
    if (
      x.retired === true ||
      b.closure === undefined ||
      b.closure.parent !== id
    )
      continue;
    if (
      b.async !== true &&
      b.generator !== true &&
      b.blocking !== true &&
      !tables.blockingTasks.has(b.start)
    )
      out.push(c);
  }
  return out;
}

// Each call, `new`, accessor read and setter write of a function, method, constructor or accessor
// a JSDoc `@deprecated` tag marks, by where it is written, outside std and what macros made.
function deprecatedCalls(
  tables: Ref<Tables>,
  compiled: Ref<InstanceId[]>,
): CompileError[] {
  let out = new Map<usize, CompileError>();
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    for (const at of i.calls.ids()) {
      const span = i.calls.spanById(at);
      if (span !== undefined && !tables.generated.hasId(at))
        deprecatedUse(tables, i.calls.getById(at)!, span, out);
    }
    for (const [e, callee] of i.setters) {
      const written: Ref<Expr> = e;
      if (!tables.generated.has(written))
        deprecatedUse(
          tables,
          callee,
          { start: written.start, end: written.end },
          out,
        );
    }
  }
  return [...out.values()];
}

// Refuses the first call, `new`, accessor read or setter write of an `@unstable` declaration from
// a package other than the one declaring it, std's included, unless the using package enables the
// feature in its fish.toml. std's own uses, and what macros made, are std's and the macro's.
/** @throws {CompileError} */
export function refuseUnstable(
  tables: Ref<Tables>,
  compiled: Ref<InstanceId[]>,
): void {
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    for (const at of i.calls.ids()) {
      const span = i.calls.spanById(at);
      if (span !== undefined && !tables.generated.hasId(at))
        unstableUse(tables, i.calls.getById(at)!, span);
    }
    for (const [e, callee] of i.setters) {
      const written: Ref<Expr> = e;
      if (!tables.generated.has(written))
        unstableUse(tables, callee, { start: written.start, end: written.end });
    }
  }
}

/** @throws {CompileError} */
function unstableUse(tables: Ref<Tables>, callee: InstanceId, at: Span): void {
  const b = bodyOf(tables.arenas, tables.arenas.instanceOf(callee));
  if (b.unstable === undefined || inStd(tables, at.start)) return;
  const used = writtenAt(tables.files, at.start);
  const declared = writtenAt(tables.files, b.start);
  const user = tables.files.findLast((f) => used >= f.base);
  const owner = inStd(tables, b.start)
    ? undefined
    : tables.files.findLast((f) => declared >= f.base);
  if (user === undefined || (owner !== undefined && owner!.pkg === user!.pkg))
    return;
  const { name, feature, note } = b.unstable;
  if (user!.unstable !== undefined && user!.unstable!.includes(feature)) return;
  let e =
    note !== ""
      ? catalogued(
          "E0912",
          "warnings.unstableNote",
          [name, note, feature],
          at.start,
          at.end,
        )
      : catalogued(
          "E0912",
          "warnings.unstable",
          [name, feature],
          at.start,
          at.end,
        );
  e.notes.push(noted("warnings.unstableHere", [name], b.start, b.end));
  throw e;
}

function deprecatedUse(
  tables: Ref<Tables>,
  callee: InstanceId,
  at: Span,
  out: Mut<Map<usize, CompileError>>,
): void {
  const b = bodyOf(tables.arenas, tables.arenas.instanceOf(callee));
  if (b.deprecated === undefined || inStd(tables, at.start)) return;
  const { name, note } = b.deprecated;
  let w =
    note !== ""
      ? catalogued(
          "W0006",
          "warnings.deprecatedNote",
          [name, note],
          at.start,
          at.end,
        )
      : catalogued("W0006", "warnings.deprecated", [name], at.start, at.end);
  w.notes.push(noted("warnings.deprecatedHere", [name], b.start, b.end));
  out.set(at.start, w);
}

// Each `throws` clause, or JSDoc `@throws` tag, of a function no instance of which raises an error
// to its caller. One `signed` says others must match keeps its clause: an export's, an interface
// method's, an override's and an overridden method's, as Java's IDEs leave those alone.
function unusedThrows(
  tables: Ref<Tables>,
  compiled: Ref<InstanceId[]>,
  signed: (b: Ref<Body>) => boolean,
): CompileError[] {
  // By where the clause is written, since a generic body's instances and a class's copies share it.
  let found = new Map<
    usize,
    { name: string; at: Span; doc: boolean; raises: boolean }
  >();
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    const b = bodyOf(tables.arenas, i);
    if (
      b.throws === undefined ||
      i.throws === undefined ||
      inStd(tables, b.start) ||
      tables.generated.has(b)
    )
      continue;
    if (
      b.foreign === true ||
      b.js !== undefined ||
      b.rust !== undefined ||
      b.comptime !== undefined ||
      b.abstract === true ||
      b.signature === true
    )
      continue;
    if ((b.closure !== undefined && b.closure!.made === true) || signed(b))
      continue;
    const [start, end] = [b.throws!.start, b.throws!.end];
    const seen = found.get(start);
    const name =
      b.closure !== undefined && b.closure!.self === undefined ? "" : b.name;
    let entry =
      seen !== undefined
        ? seen
        : { name, at: { start, end }, doc: start < b.start, raises: false };
    entry.raises = entry.raises || i.raises.size > 0;
    found.set(start, entry);
  }
  let out: CompileError[] = [];
  for (const e of found.values()) {
    if (e.raises) continue;
    const key = `warnings.throwsUnused${e.name === "" ? "Closure" : ""}${e.doc ? "Doc" : ""}`;
    out.push(
      catalogued(
        "W0007",
        key,
        e.name === "" ? [] : [e.name],
        e.at.start,
        e.at.end,
      ),
    );
  }
  return out;
}

// Each expression statement whose call, `new` or awaited call gives what `@mustUse` marks, as a
// function, method or class, and drops it. `void` before it drops it on purpose, as in TypeScript.
function unusedResults(
  tables: Ref<Tables>,
  compiled: Ref<InstanceId[]>,
  mustUse: (t: Type) => string | undefined,
): CompileError[] {
  let out = new Map<usize, CompileError>();
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    const b = bodyOf(tables.arenas, i);
    if (i.retired === true || inStd(tables, b.start) || tables.generated.has(b))
      continue;
    walk({ of: "stmts", node: statementsOf(tables.arenas, i) }, (n) => {
      if (
        n.of !== "stmt" ||
        n.node.kind !== "expr" ||
        tables.discarded.has(n.node) ||
        tables.generated.has(n.node)
      )
        return;
      const awaited =
        n.node.expr.kind === "unary" && n.node.expr.op === "await";
      const e: Ref<Expr> =
        n.node.expr.kind === "unary" && n.node.expr.op === "await"
          ? n.node.expr.operand
          : n.node.expr;
      if (e.kind !== "call" && e.kind !== "new") return;
      // A closure's calls are its own instance's, looked into on their own.
      const callee = tables.arenas.instanceOf(i.calls.get(e));
      if (callee === undefined) return;
      const called = bodyOf(tables.arenas, callee);
      const gives = awaited
        ? callee.returns
        : (i.types.get(e) ?? callee.returns);
      const typeNote = mustUse(gives);
      const note = called.mustUse ?? typeNote;
      if (note === undefined) return;
      const what =
        called.mustUse !== undefined
          ? "Result"
          : e.kind === "new"
            ? "New"
            : "Given";
      let args =
        called.mustUse !== undefined
          ? [bodyWritten(called)]
          : e.kind === "new"
            ? [tables.typing.show(gives)]
            : [tables.typing.show(gives), bodyWritten(called)];
      if (note !== "") args.push(note);
      out.set(
        e.start,
        catalogued(
          "W0008",
          `warnings.mustUse${what}${note !== "" ? "Note" : ""}`,
          args,
          e.start,
          e.end,
        ),
      );
    });
  }
  return [...out.values()];
}

// A parameter typed like Rust's `&T`: TypeScript reads the leading '&' as an intersection of one
// type, so the parameter takes its argument owned, which shows only at the caller's next use.
function rustBorrows(
  tables: Ref<Tables>,
  compiled: Ref<InstanceId[]>,
): CompileError[] {
  let out = new Map<usize, CompileError>();
  for (const id of compiled) {
    const b = bodyOf(tables.arenas, tables.arenas.instanceOf(id));
    if (inStd(tables, b.start) || tables.generated.has(b)) continue;
    for (const p of b.params) {
      if (p.type === undefined || out.has(p.type.start)) continue;
      const before = textAt(tables.files, {
        start: p.pattern.end,
        end: p.type.start,
      });
      if (!before.trimEnd().endsWith("&")) continue;
      const amp = p.pattern.end + (before.lastIndexOf("&") as usize);
      const written = textAt(tables.files, {
        start: p.type.start,
        end: p.type.end,
      });
      out.set(
        p.type.start,
        catalogued("W0011", "warnings.rustBorrow", [written], amp, p.type.end),
      );
    }
  }
  return [...out.values()];
}

// Whether an offset is in std: its prelude, or one of its modules.
function inStd(tables: Ref<Tables>, offset: usize): boolean {
  return offset >= STD_BASE || stdModuleAt(tables.files, offset) !== undefined;
}

// Each database query a function makes inside a loop over the rows of another query, by where it
// is written: an N+1 pattern, one round trip per row where one query could fetch them all. A loop
// is a `for...of` over query results, a counting `for` whose test reads them, or a callback given
// to one of their array methods. A query a function called from the loop makes isn't followed.
function queriesInLoops(
  tables: Ref<Tables>,
  compiled: Ref<InstanceId[]>,
): CompileError[] {
  let queries = new Set<InstanceId>();
  for (const id of compiled) if (isQueryCall(tables, id)) queries.add(id);
  if (queries.size === 0) return [];
  let out = new Map<usize, CompileError>();
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    const b = bodyOf(tables.arenas, i);
    if (i.retired === true || inStd(tables, b.start) || tables.generated.has(b))
      continue;
    let made: Span[] = [];
    queriesIn(tables, queries, id, b.start, b.end, made);
    if (made.length === 0) continue;
    const rows = rowLocals(tables, id, made);
    loopsIn(
      tables,
      id,
      made,
      rows,
      { of: "stmts", node: statementsOf(tables.arenas, i) },
      out,
    );
  }
  return [...out.values()];
}

// Array methods that call their callback once per element.
const EACH = new Set([
  "forEach",
  "map",
  "flatMap",
  "filter",
  "reduce",
  "some",
  "every",
  "find",
  "findIndex",
]);

// Warns on any `match` arm whose pattern is already covered by earlier unguarded arms.
function unreachableArms(
  tables: Mut<Tables>,
  compiled: Ref<InstanceId[]>,
): CompileError[] {
  let seen = new Map<usize, { end: usize; reachable: boolean }>();
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    const b = bodyOf(tables.arenas, i);
    if (i.retired === true || inStd(tables, b.start) || tables.generated.has(b))
      continue;
    let matches: Extract<Expr, { kind: "match" }>[] = [];
    for (const s of statementsOf(tables.arenas, i))
      collectMatches({ of: "stmt", node: s }, matches);
    for (const m of matches) {
      if (m.arms.length < 2) continue;
      const patterns = tables.arenas.instanceOf(id).patterns.clone();
      const first = patterns.get(m.arms[0]!.pattern);
      if (first === undefined) continue;
      const subject = first.type;
      let rows: Pattern[][] = [];
      for (const arm of m.arms) {
        if (!tables.generated.has(arm.pattern)) {
          const hit =
            rows.length === 0 ||
            useful(
              tables.typing,
              tables.ids,
              rows,
              [clonePattern(arm.pattern)],
              [subject],
              tables.arenas.instanceOf(id).patterns,
            );
          const prev = seen.get(arm.pattern.start);
          seen.set(arm.pattern.start, {
            end: arm.pattern.end,
            reachable: (prev?.reachable ?? false) || hit,
          });
        }
        if (arm.guard === undefined) rows.push([clonePattern(arm.pattern)]);
      }
    }
  }
  let out: CompileError[] = [];
  for (const [start, entry] of seen) {
    if (!entry.reachable)
      out.push(
        catalogued("W0002", "warnings.unreachableArm", [], start, entry.end),
      );
  }
  return out;
}

// Warns when an identifier pattern in a `match` arm binds a new variable instead of matching a
// constant of the same name already in scope (top-level `const`, `NaN`, or `Infinity`).
function constantPatterns(
  tables: Ref<Tables>,
  compiled: Ref<InstanceId[]>,
): CompileError[] {
  let fileConsts = new Map<usize, Set<string>>();
  for (let bi: usize = 1; bi <= tables.arenas.bodyCount(); bi++) {
    const b = tables.arenas.bodyOf(bi as BodyId);
    if (b.comptime !== "const" || inStd(tables, b.start)) continue;
    if (!b.name.startsWith("const ") || b.name.startsWith("const {")) continue;
    const name = b.name.slice("const ".length as i64).replace(/-fsh\d+$/, "");
    const placed = writtenAt(tables.files, b.start);
    const f = tables.files.findLast((file) => placed >= file.base);
    if (f === undefined) continue;
    let set = fileConsts.get(f.base) ?? new Set<string>();
    set.add(name);
    fileConsts.set(f.base, set);
  }
  let out = new Map<usize, CompileError>();
  for (const id of compiled) {
    const i = tables.arenas.instanceOf(id);
    const b = bodyOf(tables.arenas, i);
    if (i.retired === true || inStd(tables, b.start) || tables.generated.has(b))
      continue;
    const placed = writtenAt(tables.files, b.start);
    const f = tables.files.findLast((file) => placed >= file.base);
    const consts = f !== undefined ? fileConsts.get(f.base) : undefined;
    let matches: Extract<Expr, { kind: "match" }>[] = [];
    for (const s of statementsOf(tables.arenas, i))
      collectMatches({ of: "stmt", node: s }, matches);
    for (const m of matches)
      for (const arm of m.arms)
        warnConstantPattern(tables, i, consts, arm.pattern, out);
  }
  return [...out.values()];
}

function warnConstantPattern(
  tables: Ref<Tables>,
  i: Ref<Instance>,
  consts: Ref<Set<string> | undefined>,
  p: Ref<Pattern>,
  out: Mut<Map<usize, CompileError>>,
): void {
  switch (p.kind) {
    case "ident": {
      if (tables.generated.has(p) || out.has(p.start)) return;
      const info = i.patterns.get(p);
      if (info === undefined || info.kind !== "any") return;
      const isConst =
        p.name === "NaN" ||
        p.name === "Infinity" ||
        (consts !== undefined && consts.has(p.name));
      if (!isConst) return;
      out.set(
        p.start,
        new CompileError(
          "W0002",
          `pattern '${p.name}' binds a new variable and matches every value rather than comparing against '${p.name}'; use a guard like 'case x if x === ${p.name}' or a literal`,
          p.start,
          p.end,
        ),
      );
      return;
    }
    case "or":
      for (const sub of p.patterns)
        warnConstantPattern(tables, i, consts, sub, out);
      return;
    case "variant":
      if (p.args !== undefined)
        for (const a of p.args) warnConstantPattern(tables, i, consts, a, out);
      return;
    case "object":
      for (const prop of p.props)
        warnConstantPattern(tables, i, consts, prop.value, out);
      return;
    case "array":
      for (const e of p.elements)
        if (e !== undefined) warnConstantPattern(tables, i, consts, e, out);
      return;
    case "at":
      warnConstantPattern(tables, i, consts, p.pattern, out);
      return;
    default:
      return;
  }
}

function collectMatches(
  n: AnyNode,
  out: Mut<Extract<Expr, { kind: "match" }>[]>,
): void {
  if (n.of === "expr") {
    const e = n.node;
    if (e.kind === "arrow" || e.kind === "function" || e.kind === "class")
      return;
    if (e.kind === "match") {
      const copy = cloneExpr(e);
      if (copy.kind === "match") out.push(copy);
    }
  } else if (n.of === "stmt") {
    const s = n.node;
    if (s.kind === "function" || s.kind === "class") return;
  }
  forEachChild(n, (c) => collectMatches(c, out));
}

// Finds the loops over query results under `n`; `made` are the queries the instance makes.
function loopsIn(
  tables: Ref<Tables>,
  id: InstanceId,
  made: Ref<Span[]>,
  rows: Ref<Set<LocalId>>,
  n: AnyNode,
  out: Mut<Map<usize, CompileError>>,
): void {
  if (n.of === "expr") {
    const e = n.node;
    // A closure is looked into as an instance of its own.
    if (e.kind === "arrow" || e.kind === "function" || e.kind === "class")
      return;
    if (
      e.kind === "call" &&
      e.callee.kind === "member" &&
      EACH.has(e.callee.name) &&
      e.args.length > 0 &&
      fromRows(tables, id, made, rows, e.callee.object)
    )
      perRow(made, e.callee.object, e.args[0]!.start, e.end, out);
  } else if (n.of === "stmt") {
    const s = n.node;
    if (s.kind === "function" || s.kind === "class") return;
    if (s.kind === "forOf" && fromRows(tables, id, made, rows, s.right))
      perRow(made, s.right, s.right.end, s.end, out);
    if (
      s.kind === "for" &&
      s.test !== undefined &&
      fromRows(tables, id, made, rows, s.test)
    )
      perRow(made, s.test, s.test.end, s.end, out);
  }
  forEachChild(n, (c) => loopsIn(tables, id, made, rows, c, out));
}

// Warns at each query made between `start` and `end`, which runs once per row of `over`.
function perRow(
  made: Ref<Span[]>,
  over: Ref<Expr>,
  start: usize,
  end: usize,
  out: Mut<Map<usize, CompileError>>,
): void {
  for (const at of made) {
    if (at.start < start || at.end > end || out.has(at.start)) continue;
    let w = catalogued("W0020", "warnings.queryInLoop", [], at.start, at.end);
    w.notes.push(noted("warnings.loopOverQuery", [], over.start, over.end));
    out.set(at.start, w);
  }
}

// The query calls written between `start` and `end` in an instance, and in the closures written there.
function queriesIn(
  tables: Ref<Tables>,
  queries: Ref<Set<InstanceId>>,
  id: InstanceId,
  start: usize,
  end: usize,
  found: Mut<Span[]>,
): void {
  const i = tables.arenas.instanceOf(id);
  for (const at of i.calls.ids()) {
    if (!queries.has(i.calls.getById(at)!) || tables.generated.hasId(at))
      continue;
    const span = i.calls.spanById(at);
    if (span !== undefined && span.start >= start && span.end <= end)
      found.push(span);
  }
  if (i.inner === undefined) return;
  for (const c of i.inner) {
    const x = tables.arenas.instanceOf(c);
    const b = bodyOf(tables.arenas, x);
    if (
      x.retired !== true &&
      b.closure !== undefined &&
      b.closure.parent === id &&
      b.start >= start &&
      b.end <= end
    )
      queriesIn(tables, queries, c, b.start, b.end, found);
  }
}

// The locals a `let` binds to query results, or to values read from them, as `rows.filter(...)`.
function rowLocals(
  tables: Ref<Tables>,
  id: InstanceId,
  made: Ref<Span[]>,
): Set<LocalId> {
  const i = tables.arenas.instanceOf(id);
  let rows = new Set<LocalId>();
  let grew = true;
  while (grew) {
    grew = false;
    // From the body, since a plain build's table holds no initializers.
    walk({ of: "stmts", node: statementsOf(tables.arenas, i) }, (n) => {
      if (n.of !== "stmt") return;
      const lid = i.locals.getById(n.node.id);
      if (lid === undefined || rows.has(lid)) return;
      if (letFromRows(tables, id, made, rows, n.node)) {
        rows.add(lid);
        grew = true;
      }
    });
  }
  return rows;
}

// Whether an expression gives query results: it makes a query, or reads a local holding them.
function fromRows(
  tables: Ref<Tables>,
  id: InstanceId,
  made: Ref<Span[]>,
  rows: Ref<Set<LocalId>>,
  e: Ref<Expr>,
): boolean {
  if (e.kind === "binary")
    return (
      fromRows(tables, id, made, rows, e.left) ||
      fromRows(tables, id, made, rows, e.right)
    );
  if (made.some((q) => q.start >= e.start && q.end <= e.end)) return true;
  const local = rootLocal(tables.arenas.instanceOf(id), e);
  return local !== undefined && rows.has(local);
}

// Whether a node is a `let` initialized with query results.
function letFromRows(
  tables: Ref<Tables>,
  id: InstanceId,
  made: Ref<Span[]>,
  rows: Ref<Set<LocalId>>,
  s: Ref<Expr | Stmt | Param | ObjectProp>,
): boolean {
  if (!("kind" in s) || s.kind !== "let") return false;
  const d: Ref<Declarator> = s.declarations[0]!;
  return d.init !== undefined && fromRows(tables, id, made, rows, d.init);
}

// The local a chain of awaits, member reads, indexes and method calls starts from.
function rootLocal(i: Ref<Instance>, e: Ref<Expr>): LocalId | undefined {
  if (e.kind === "unary" && e.op === "await") return rootLocal(i, e.operand);
  if (e.kind === "nonNull" || e.kind === "as" || e.kind === "satisfies")
    return rootLocal(i, e.expr);
  if (e.kind === "member" || e.kind === "index") return rootLocal(i, e.object);
  if (e.kind === "call" && e.callee.kind === "member")
    return rootLocal(i, e.callee.object);
  return e.kind === "ident" ? i.locals.get(e) : undefined;
}
