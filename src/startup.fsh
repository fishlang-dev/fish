import { bodyOf, statementsOf, type Arenas, type Instance } from "./arenas.fsh";
import type { Tables } from "./compilation.fsh";
import { catalogued, noted, type CompileError } from "./diag.fsh";
import type { InstanceId } from "./ids.fsh";
import {
  nextId,
  renumberStmt,
  walkWhile,
  type AnyNode,
  type Ids,
} from "./nodes.fsh";
import type {
  Declarator,
  Expr,
  Func,
  ObjectProp,
  Pattern,
  Span,
  Stmt,
  TypeNode,
} from "./parser.fsh";
import {
  cloneDeclarator,
  cloneExpr,
  cloneStmt,
  cloneTypeNode,
} from "./rebuild.fsh";
import { boundNames } from "./scoping.fsh";
import { stdModuleAt } from "./program.fsh";
import { STD_BASE } from "./std.fsh";
import type { ClassType, Type } from "./typing.fsh";

// A program's top-level statements that do something rather than declare, gathered while its
// files are linked into one function `main` runs first: each file's after those of the files it
// imports, as ES modules evaluate.

// The function holding the program's start-up code, named so no program can write it.
export const START_UP = "start-up";

const RUNS = new Set([
  "expr",
  "if",
  "while",
  "doWhile",
  "switch",
  "labeled",
  "throw",
  "try",
  "for",
  "forIn",
  "forOf",
  "block",
  "unsafe",
  "debugger",
]);

// Whether a top-level statement runs at start-up rather than declaring something.
export function runsAtStartUp(s: Ref<Stmt>): boolean {
  return RUNS.has(s.kind);
}

// An entry file's `main();` or `await main();`, which says only what a native program does anyway.
export function callsMain(s: Ref<Stmt>): boolean {
  if (s.kind !== "expr") return false;
  const e: Ref<Expr> =
    s.expr.kind === "unary" && s.expr.op === "await" ? s.expr.operand : s.expr;
  return (
    e.kind === "call" &&
    e.callee.kind === "ident" &&
    e.callee.name === "main" &&
    e.args.length === 0 &&
    e.typeArgs.length === 0
  );
}

// What a top-level `const` whose value comptime may refuse to compute is made by at start-up, in its
// place among its file's statements: a declaration of the const's own body name, `const <name>`,
// which no program can write. Codegen stores its value in the const's global when comptime
// refuses it, and leaves it out when comptime computed it. A destructuring const's making reads
// the const holding its parts, `{ a, b }`, which makes it there; one that awaits is that const's
// making, as a read can't wait. A const holding a function, a
// `lazy(...)` one, and one of literals alone have none.
export function makings(ids: Mut<Ids>, s: Ref<Stmt>): Stmt[] {
  const d: Ref<Stmt> = s.kind === "export" ? s.body : s;
  if (d.kind === "class") {
    if (d.name === undefined || d.typeParams.length > 0) return [];
    let out: Stmt[] = [];
    for (const m of d.members) {
      if (
        m.kind !== "field" ||
        typeof m.name !== "string" ||
        !m.modifiers.includes("static") ||
        !m.modifiers.includes("readonly") ||
        m.init === undefined ||
        !madeAtStartUp(m.init!)
      )
        continue;
      const target: Pattern = {
        id: 0,
        kind: "ident",
        name: `const ${d.name!}.${m.name!}`,
        start: m.start,
        end: m.end,
      };
      // Placeholder so start-up checks without class scope; makeConst runs the field's own body.
      const placeholder: Expr = {
        id: 0,
        kind: "bool",
        value: false,
        start: m.start,
        end: m.end,
      };
      const declared: Declarator = {
        id: 0,
        target,
        type: undefined,
        init: placeholder,
        start: m.start,
        end: m.end,
      };
      const making: Stmt = {
        id: 0,
        kind: "let",
        keyword: "const",
        declarations: [declared],
        start: m.start,
        end: m.end,
      };
      out.push(renumberStmt(making, () => nextId(ids)));
    }
    return out;
  }
  if (d.kind !== "let" || d.keyword !== "const") return [];
  let out: Stmt[] = [];
  for (const one of d.declarations) {
    const init: Ref<Expr | undefined> = one.init;
    if (init === undefined || !madeAtStartUp(init)) continue;
    let bound: { name: string; start: usize; end: usize }[] = [];
    boundNames(one.target, bound);
    const whole = `{ ${bound.map((b) => b.name).join(", ")} }`;
    const destructures = one.target.kind !== "ident";
    const target: Pattern = {
      id: 0,
      kind: "ident",
      name: `const ${destructures ? whole : bound[0]!.name}`,
      start: one.target.start,
      end: one.target.end,
    };
    const parts: Expr = {
      id: 0,
      kind: "ident",
      name: whole,
      start: one.target.start,
      end: one.target.end,
    };
    let type: TypeNode | undefined = undefined;
    if (one.type !== undefined && !destructures)
      type = cloneTypeNode(one.type!);
    const declared: Declarator = {
      id: 0,
      target,
      type,
      init: !destructures
        ? cloneExpr(init)
        : awaitsIn(init)
          ? partsAwaited(ids, one)
          : parts,
      start: one.start,
      end: one.end,
    };
    const making: Stmt = {
      id: 0,
      kind: "let",
      keyword: "const",
      declarations: [declared],
      start: one.start,
      end: one.end,
    };
    out.push(renumberStmt(making, () => nextId(ids)));
  }
  return out;
}

// The parts a destructuring declaration that awaits binds, as an object holding them by place:
// `await (async () => { const [a, b] = init; return { v0: a, v1: b }; })()`, one expression, so its
// const is made at start-up as any that awaits is.
export function partsAwaited(ids: Mut<Ids>, d: Ref<Declarator>): Expr {
  const at: Span = { start: d.start, end: d.end };
  let bound: { name: string; start: usize; end: usize }[] = [];
  boundNames(d.target, bound);
  const declared: Stmt = {
    id: nextId(ids),
    kind: "let",
    keyword: "const",
    declarations: [cloneDeclarator(d)],
    ...at,
  };
  const giving: Stmt = {
    id: nextId(ids),
    kind: "return",
    value: partsObject(ids, bound, at),
    ...at,
  };
  const arrow: Expr = {
    id: nextId(ids),
    kind: "arrow",
    move: false,
    async: true,
    typeParams: [],
    params: [],
    returnType: undefined,
    body: [renumberStmt(declared, () => nextId(ids)), giving],
    ...at,
  };
  const call: Expr = {
    id: nextId(ids),
    kind: "call",
    callee: arrow,
    typeArgs: [],
    args: [],
    optional: false,
    ...at,
  };
  return { id: nextId(ids), kind: "unary", op: "await", operand: call, ...at };
}

// `{ v0: a, v1: b }` for the names a pattern binds.
export function partsObject(
  ids: Mut<Ids>,
  bound: Ref<{ name: string; start: usize; end: usize }[]>,
  at: Ref<Span>,
): Expr {
  let props: ObjectProp[] = [];
  for (let i: usize = 0; i < bound.length; i++) {
    const { name, start, end } = bound[i]!.clone();
    props.push({
      id: nextId(ids),
      kind: "property",
      key: `v${i}`,
      value: { id: nextId(ids), kind: "ident", name, start, end },
      start,
      end,
    });
  }
  return {
    id: nextId(ids),
    kind: "object",
    props,
    start: at.start,
    end: at.end,
  };
}

// Whether a top-level statement declares a const start-up may make.
export function makesAny(s: Ref<Stmt>): boolean {
  const d: Ref<Stmt> = s.kind === "export" ? s.body : s;
  if (d.kind === "class")
    return (
      d.name !== undefined &&
      d.typeParams.length === 0 &&
      d.members.some(
        (m) =>
          m.kind === "field" &&
          typeof m.name === "string" &&
          m.modifiers.includes("static") &&
          m.modifiers.includes("readonly") &&
          m.init !== undefined &&
          madeAtStartUp(m.init!),
      )
    );
  return (
    d.kind === "let" &&
    d.keyword === "const" &&
    d.declarations.some(
      (one) => one.init !== undefined && madeAtStartUp(one.init!),
    )
  );
}

function madeAtStartUp(init: Ref<Expr>): boolean {
  if (
    init.kind === "call" &&
    init.callee.kind === "ident" &&
    init.callee.name === "lazy"
  )
    return false;
  return mayRun(init);
}

// The const body a start-up making makes, as `const <name>`, or undefined for another statement.
export function madeConst(s: Ref<Stmt>): string | undefined {
  if (s.kind !== "let" || s.declarations.length !== 1) return undefined;
  return constNamed(s.declarations[0]!.target);
}

function constNamed(target: Ref<Pattern>): string | undefined {
  return target.kind === "ident" && target.name.startsWith("const ")
    ? target.name
    : undefined;
}

const MAY_RUN = new Set([
  "call",
  "new",
  "tagged",
  "ident",
  "yield",
  "this",
  "super",
  "meta",
  "update",
  "assign",
  "destructure",
]);

// Whether an initializer does more than put literals together, outside the functions it holds, so
// comptime may refuse it.
function mayRun(init: Ref<Expr>): boolean {
  let hit = false;
  walkWhile({ of: "expr", node: init }, (n) => {
    if (hit || n.of === "classNode" || n.of === "func" || n.of === "typeNode")
      return false;
    if (n.of !== "expr") return true;
    const e = n.node;
    if (e.kind === "arrow" || e.kind === "function" || e.kind === "class")
      return false;
    if (e.kind === "ident" && ["undefined", "NaN", "Infinity"].includes(e.name))
      return false;
    if (MAY_RUN.has(e.kind) || (e.kind === "unary" && e.op === "await"))
      hit = true;
    return !hit;
  });
  return hit;
}

// The first read the start-up code makes of a const made at start-up, `made`, before making it,
// whatever path it takes: directly, through a function it calls, through the disposer of a variable
// its scope drops, each file's code running before the files importing it, or by a const made on that
// read, `lazily`. A read some path may skip, or code run with no call to follow, as a temporary's
// disposer, a Dyn's method and an `equals` are, isn't found here: the read itself panics, as
// `Codegen.startUpRead` has it do.
export function readBeforeMade(
  tables: Ref<Tables>,
  startUp: InstanceId,
  made: Ref<Map<string, InstanceId>>,
  lazily: Ref<Set<InstanceId>>,
  instances: Ref<InstanceId[]>,
): CompileError | undefined {
  const arenas: Ref<Arenas> = tables.arenas;
  const inst = arenas.instanceOf(startUp);
  let pending = new Set<InstanceId>();
  for (const c of made.values()) pending.add(c);
  // The parts a pattern takes are missing until the const holding them is made.
  let parts: { part: InstanceId; whole: InstanceId }[] = [];
  for (const part of lazily) {
    const whole = partTaken(arenas, part)?.whole;
    if (whole !== undefined && pending.has(whole)) parts.push({ part, whole });
  }
  for (const p of parts) pending.add(p.part);
  const exits = mayExit(arenas, instances);
  for (const s of statementsOf(arenas, inst)) {
    if (pending.size === 0) return undefined;
    let steps: Step[] = [];
    const goesOn = certainly(tables, exits, inst, s, steps);
    for (const step of steps) {
      const read = reaches(tables, step.target, pending, lazily, exits);
      if (read !== undefined)
        return early(
          arenas,
          read,
          { start: step.start, end: step.end },
          step.disposes
            ? "startup.disposedBeforeMade"
            : "startup.readBeforeMade",
        );
    }
    if (!goesOn || steps.some((step) => exits.has(step.target)))
      return undefined;
    const making = madeConst(s);
    const own = making !== undefined ? made.get(making) : undefined;
    if (own === undefined) continue;
    pending.delete(own);
    for (const p of parts) if (p.whole === own) pending.delete(p.part);
  }
  return undefined;
}

// What a statement runs: a function it calls, a const it reads, or a disposer the end of its scope
// runs.
type Step = Span & { target: InstanceId; disposes: boolean };

// Adds what a statement runs on every path through it, giving whether control always goes on to the
// next. A branch, a loop's body, a `try` with a `catch` and what `&&` guards may not run.
// ponytail: a read that both branches of an `if` make is left to the run-time check.
function certainly(
  tables: Ref<Tables>,
  exits: Ref<Set<InstanceId>>,
  i: Ref<Instance>,
  s: Ref<Stmt>,
  out: Mut<Step[]>,
): boolean {
  switch (s.kind) {
    case "expr":
      evaluated(tables, exits, i, s.expr, out);
      return true;
    case "let":
      for (const d of s.declarations)
        if (d.init !== undefined) evaluated(tables, exits, i, d.init!, out);
      return true;
    case "return":
      if (s.value !== undefined) evaluated(tables, exits, i, s.value!, out);
      return false;
    case "throw":
      evaluated(tables, exits, i, s.value, out);
      return false;
    case "if":
    case "while":
      evaluated(tables, exits, i, s.cond, out);
      return !leaves(exits, i, s);
    case "switch":
      evaluated(tables, exits, i, s.discriminant, out);
      return !leaves(exits, i, s);
    case "forIn":
    case "forOf":
      evaluated(tables, exits, i, s.right, out);
      return !leaves(exits, i, s);
    case "for":
      if (s.init !== undefined) certainly(tables, exits, i, s.init!, out);
      if (s.test !== undefined) evaluated(tables, exits, i, s.test!, out);
      return !leaves(exits, i, s);
    case "labeled":
      certainly(tables, exits, i, s.body, out);
      return !leaves(exits, i, s);
    case "doWhile":
      certainlyAll(tables, exits, i, s.body, out);
      return !leaves(exits, i, s);
    case "block":
    case "unsafe":
      return certainlyAll(tables, exits, i, s.body, out);
    case "try":
      if (s.handler === undefined) certainlyAll(tables, exits, i, s.block, out);
      if (s.finalizer !== undefined)
        certainlyAll(tables, exits, i, s.finalizer!, out);
      return !leaves(exits, i, s);
    default:
      return true;
  }
}

function certainlyAll(
  tables: Ref<Tables>,
  exits: Ref<Set<InstanceId>>,
  i: Ref<Instance>,
  body: Ref<Stmt[]>,
  out: Mut<Step[]>,
): boolean {
  let owed: Step[] = [];
  let goesOn = true;
  for (const s of body) {
    const from = out.length;
    goesOn = certainly(tables, exits, i, s, out);
    let ends = false;
    for (let k = from; k < out.length; k++)
      if (exits.has(out[k]!.target)) ends = true;
    // Ending the program drops nothing, so only a plain `return` is known to.
    if (ends || (!goesOn && s.kind !== "return")) return false;
    if (!goesOn) break;
    for (const target of disposersAt(tables, i, s))
      owed.push({ target, disposes: true, start: s.start, end: s.end });
  }
  out.push(...owed);
  return goesOn;
}

// The functions that may end the program, by themselves or through what they call or make.
function mayExit(
  arenas: Ref<Arenas>,
  instances: Ref<InstanceId[]>,
): Set<InstanceId> {
  let out = new Set<InstanceId>();
  let left: InstanceId[] = [];
  for (const at of instances) {
    const b = bodyOf(arenas, arenas.instanceOf(at));
    if (b.foreign === true && EXITS.has(b.name)) left.push(at);
  }
  if (left.length === 0) return out;
  let callers = new Map<InstanceId, InstanceId[]>();
  for (const at of instances)
    for (const to of namedBy(arenas.instanceOf(at)))
      callers.getOrInsert(to, []).push(at);
  while (left.length > 0) {
    const at = left.pop()!;
    if (out.has(at)) continue;
    out.add(at);
    left.push(...(callers.get(at) ?? []));
  }
  return out;
}

const EXITS = new Set(["fsh_rt_exit", "exit", "_exit", "abort"]);

// Whether a statement holds one that may leave it, or go round a loop in it early.
function leaves(
  exits: Ref<Set<InstanceId>>,
  i: Ref<Instance>,
  s: Ref<Stmt>,
): boolean {
  let hit = false;
  walkWhile({ of: "stmt", node: s }, (n) => {
    if (hit || n.of === "classNode" || n.of === "func") return false;
    if (n.of === "expr") {
      if (["arrow", "function", "class"].includes(n.node.kind)) return false;
      const target = i.calls.get(n.node);
      if (target !== undefined && exits.has(target)) hit = true;
      return !hit;
    }
    if (
      n.of === "stmt" &&
      ["return", "throw", "break", "continue"].includes(n.node.kind)
    )
      hit = true;
    return !hit;
  });
  return hit;
}

// Adds what an expression runs whatever its operands give: not what `&&`, `??`, `?.`, `?:` or a
// `match` may pass over, nor what an async function or a generator does, which waits to be asked.
function evaluated(
  tables: Ref<Tables>,
  exits: Ref<Set<InstanceId>>,
  i: Ref<Instance>,
  whole: Ref<Expr>,
  out: Mut<Step[]>,
): void {
  let awaited: usize[] = [];
  walkWhile({ of: "expr", node: whole }, (n) => {
    if (n.of === "objectProp") return true;
    if (n.of !== "expr") return false;
    const e = n.node;
    switch (e.kind) {
      case "arrow":
      case "function":
      case "class":
      case "comptime":
        return false;
      case "conditional":
        evaluated(tables, exits, i, e.cond, out);
        return false;
      case "match":
        evaluated(tables, exits, i, e.subject, out);
        return false;
      case "binary":
        if (!["&&", "||", "??"].includes(e.op)) break;
        evaluated(tables, exits, i, e.left, out);
        return false;
      case "assign":
        if (["&&=", "||=", "??="].includes(e.op)) return false;
        break;
      case "member":
      case "index":
      case "call":
        if (chained(tables, exits, i, n.node, out)) return false;
        break;
      case "unary":
        if (e.op === "await") awaited.push(e.operand.id);
        break;
      default:
        break;
    }
    const target = i.calls.get(e) ?? i.setters.get(e);
    if (target === undefined) return true;
    const b = bodyOf(tables.arenas, tables.arenas.instanceOf(target));
    const waits =
      b.comptime !== "const" &&
      (b.generator === true || (b.async === true && !awaited.includes(e.id)));
    if (!waits)
      out.push({ target, disposes: false, start: e.start, end: e.end });
    return true;
  });
}

// Whether a chain has a `?.`, which may end it there, adding what the part before its first one runs.
function chained(
  tables: Ref<Tables>,
  exits: Ref<Set<InstanceId>>,
  i: Ref<Instance>,
  e: Ref<Expr>,
  out: Mut<Step[]>,
): boolean {
  if (e.kind === "nonNull") return chained(tables, exits, i, e.expr, out);
  if (e.kind === "call") {
    if (chained(tables, exits, i, e.callee, out)) return true;
    if (e.optional) evaluated(tables, exits, i, e.callee, out);
    return e.optional;
  }
  if (e.kind !== "member" && e.kind !== "index") return false;
  if (chained(tables, exits, i, e.object, out)) return true;
  if (e.optional) evaluated(tables, exits, i, e.object, out);
  return e.optional;
}

// The const holding every part a top-level pattern takes and the field of it, when `c` is the const
// naming one of them.
export function partTaken(
  arenas: Ref<Arenas>,
  c: InstanceId,
): { whole: InstanceId; name: string } | undefined {
  const inst = arenas.instanceOf(c);
  if (bodyOf(arenas, inst).comptime !== "const") return undefined;
  const given = statementsOf(arenas, inst).at(0);
  if (given?.kind !== "return" || given.value?.kind !== "member")
    return undefined;
  const from = given.value.object;
  if (from.kind !== "ident" || !from.name.startsWith("{")) return undefined;
  const whole = inst.calls.get(from);
  return whole === undefined ? undefined : { whole, name: given.value.name };
}

// The functions that may run beside the start-up code, on whichever thread it is: disposers,
// `equals` and what a Dyn runs, which no call names, and the closures and async functions start-up
// code reaches, with all each calls or makes.
export function runUnnamed(
  tables: Ref<Tables>,
  startUp: InstanceId,
): Set<InstanceId> {
  let stack: InstanceId[] = [
    ...tables.disposers.values(),
    ...tables.equalities.values(),
  ];
  for (const map of tables.jsonDefaults.values())
    for (const id of map.values()) stack.push(id);
  for (const entry of tables.toJsons.values()) stack.push(entry.id);
  for (const at of reached(tables.arenas, [startUp])) {
    const b = bodyOf(tables.arenas, tables.arenas.instanceOf(at));
    if (at !== startUp && (b.async === true || b.closure !== undefined))
      stack.push(at);
  }
  for (const table of tables.dynMembers.values()) {
    for (const id of table.methods) if (id !== undefined) stack.push(id);
    for (const id of table.fields) if (id !== undefined) stack.push(id);
    if (table.setters !== undefined)
      for (const id of table.setters) if (id !== undefined) stack.push(id);
    if (table.clone !== undefined && table.clone !== "copy")
      stack.push(table.clone);
  }
  return reached(tables.arenas, stack);
}

// The functions `from` and all they call or make.
function reached(arenas: Ref<Arenas>, from: InstanceId[]): Set<InstanceId> {
  let stack = from;
  let out = new Set<InstanceId>();
  while (stack.length > 0) {
    const at = stack.pop()!;
    if (out.has(at)) continue;
    out.add(at);
    stack.push(...namedBy(arenas.instanceOf(at)));
  }
  return out;
}

// Whether a disposer may let go of something outside Fish's memory: std's own, or one that calls a
// foreign function, itself or through the program's functions. What std's functions call is theirs.
export function callsOutside(tables: Ref<Tables>, own: InstanceId): boolean {
  let left: InstanceId[] = [own];
  let seen = new Set<InstanceId>();
  while (left.length > 0) {
    const at = left.pop()!;
    if (seen.has(at)) continue;
    seen.add(at);
    const i = tables.arenas.instanceOf(at);
    const b = bodyOf(tables.arenas, i);
    if (b.foreign === true) return true;
    if (
      b.start >= STD_BASE ||
      stdModuleAt(tables.files, b.start) !== undefined
    ) {
      if (at === own) return true;
      continue;
    }
    left.push(...namedBy(i));
  }
  return false;
}

// The functions an instance calls and the closures it makes.
function namedBy(i: Ref<Instance>): InstanceId[] {
  let out = [...i.calls.values(), ...i.setters.values()];
  if (i.inner !== undefined) out.push(...i.inner);
  return out;
}

// The disposers the end of a scope runs for the variable a statement of `inst`'s declares, whatever
// its value: its own, its bases' and its fields', but not those of what an array, a union or a
// `shared` may not hold. None when some use moves the value out, as where it ends up isn't known.
function disposersAt(
  tables: Ref<Tables>,
  inst: Ref<Instance>,
  s: Ref<Stmt>,
): InstanceId[] {
  let out: InstanceId[] = [];
  if (s.kind !== "let" || tables.disposers.size === 0) return out;
  const local = inst.locals.getById(s.id);
  if (local === undefined) return out;
  let left: Type[] = [tables.arenas.localOf(local).type];
  while (left.length > 0) {
    const part = left.pop()!;
    if (typeof part === "string") continue;
    const r = tables.typing.recRef(part);
    if (r.kind !== "class" && r.kind !== "object") continue;
    for (const f of r.fields) left.push(f.type);
    if (r.kind !== "class") continue;
    if (r.base !== undefined) left.push(r.base);
    const own = tables.disposers.get(part as ClassType);
    if (own !== undefined) out.push(own);
  }
  if (out.length === 0) return out;
  for (const used of inst.consumes)
    if (inst.locals.getById(used) === local) return [];
  return out;
}

// The const of `pending` the function `from`, or one it runs whatever path it takes, reads.
function reaches(
  tables: Ref<Tables>,
  from: InstanceId,
  pending: Ref<Set<InstanceId>>,
  lazily: Ref<Set<InstanceId>>,
  exits: Ref<Set<InstanceId>>,
): InstanceId | undefined {
  const arenas: Ref<Arenas> = tables.arenas;
  let seen = new Set<InstanceId>();
  let stack: InstanceId[] = [from];
  while (stack.length > 0) {
    const at = stack.pop()!;
    if (pending.has(at)) return at;
    if (seen.has(at)) continue;
    seen.add(at);
    const i = arenas.instanceOf(at);
    if (bodyOf(arenas, i).comptime !== undefined && !lazily.has(at)) continue;
    let steps: Step[] = [];
    certainlyAll(tables, exits, i, statementsOf(arenas, i), steps);
    for (const step of steps) stack.push(step.target);
  }
  return undefined;
}

function early(
  arenas: Ref<Arenas>,
  c: InstanceId,
  at: Ref<Span>,
  key: string,
): CompileError {
  const b = bodyOf(arenas, arenas.instanceOf(c));
  let e = catalogued(
    "E0403",
    key,
    [b.name.slice("const ".length as i64)],
    at.start,
    at.end,
  );
  e.notes.push(noted("startup.madeHere", [], b.start, b.end));
  return e;
}

// The files in the order they run: each after the files it imports, in the order it imports
// them, from the entry, file 0. A file already begun is passed over, which is how ES cuts a cycle.
export function evaluationOrder(imports: Ref<usize[][]>): usize[] {
  let seen = new Set<usize>();
  let out: usize[] = [];
  for (let i: usize = 0; i < imports.length; i++) visit(imports, i, seen, out);
  return out;
}

function visit(
  imports: Ref<usize[][]>,
  at: usize,
  seen: Mut<Set<usize>>,
  out: Mut<usize[]>,
): void {
  if (seen.has(at)) return;
  seen.add(at);
  for (const to of imports[at]!) visit(imports, to, seen, out);
  out.push(at);
}

// Adds to `program` the function running `runs`, each file's start-up statements by its index,
// in the order `imports` gives, and has `main` call it first, awaiting it when the code awaits;
// a program with no `main` gets one doing only that. Nothing changes when no file has any, and
// whether one did is given.
export function startUp(
  ids: Mut<Ids>,
  program: Mut<Stmt[]>,
  runs: Mut<Stmt[][]>,
  imports: Ref<usize[][]>,
): "sync" | "async" | undefined {
  let body: Stmt[] = [];
  for (const i of evaluationOrder(imports)) {
    let taken = runs[i]!.splice(0);
    taken.reverse();
    while (taken.length > 0) body.push(taken.pop()!);
  }
  if (body.length === 0) return undefined;
  const m = program.findIndex(
    (s) => s.kind === "function" && s.name === "main" && s.body !== undefined,
  );
  // Consts alone give a program no main of its own.
  if (m < 0 && body.every((s) => madeConst(s) !== undefined)) return undefined;
  const awaits = awaitsAtTop(body);
  const mode: "sync" | "async" = awaits ? "async" : "sync";
  const at: Span = { start: body[0]!.start, end: body[0]!.end };
  const made: Func = {
    id: nextId(ids),
    kind: "function",
    name: START_UP,
    async: awaits,
    generator: false,
    macro: false,
    typeParams: [],
    params: [],
    returnType: undefined,
    body,
    start: at.start,
    end: at.end,
  };
  program.push(made);
  if (m < 0) {
    const main: Func = {
      id: nextId(ids),
      kind: "function",
      name: "main",
      async: awaits,
      generator: false,
      macro: false,
      typeParams: [],
      params: [],
      returnType: undefined,
      body: [runStartUp(ids, awaits, at)],
      start: at.start,
      end: at.end,
    };
    program.push(main);
    return mode;
  }
  const changed = runningStartUp(ids, program[m as usize]!, awaits);
  if (changed !== undefined) program.splice(m, 1, changed);
  return mode;
}

// `main` running the start-up code first, made async when that awaits.
function runningStartUp(
  ids: Mut<Ids>,
  main: Ref<Stmt>,
  awaits: boolean,
): Stmt | undefined {
  if (main.kind !== "function") return undefined;
  let given: Stmt[] = [
    runStartUp(ids, awaits, { start: main.start, end: main.end }),
  ];
  if (main.body !== undefined)
    for (const s of main.body!) given.push(cloneStmt(s));
  const async = main.async || awaits;
  const returnType =
    main.returnType === undefined
      ? undefined
      : awaits && !main.async
        ? promiseOf(ids, cloneTypeNode(main.returnType!))
        : cloneTypeNode(main.returnType!);
  const changed: Func = { ...main, async, returnType, body: given };
  return changed;
}

export function runStartUp(ids: Mut<Ids>, awaits: boolean, at: Ref<Span>): Stmt {
  const call: Expr = {
    id: nextId(ids),
    kind: "call",
    callee: {
      id: nextId(ids),
      kind: "ident",
      name: START_UP,
      start: at.start,
      end: at.start,
    },
    args: [],
    typeArgs: [],
    optional: false,
    start: at.start,
    end: at.start,
  };
  const expr: Expr = awaits
    ? {
        id: nextId(ids),
        kind: "unary",
        op: "await",
        operand: call,
        start: at.start,
        end: at.start,
      }
    : call;
  return {
    id: nextId(ids),
    kind: "expr",
    expr,
    start: at.start,
    end: at.start,
  };
}

function promiseOf(ids: Mut<Ids>, t: TypeNode): TypeNode {
  const start = t.start;
  const end = t.end;
  return {
    id: nextId(ids),
    kind: "ref",
    name: "Promise",
    args: [t],
    start,
    end,
  };
}

// Whether an initializer awaits outside any function or class it holds.
export function awaitsIn(init: Ref<Expr>): boolean {
  return awaitsUnder({ of: "expr", node: init });
}

// Whether the statements await outside any function or class they hold.
export function awaitsAtTop(body: Ref<Stmt[]>): boolean {
  return awaitsUnder({ of: "stmts", node: body });
}

// Whether a node awaits outside any function or class it holds.
export function awaitsUnder(root: AnyNode): boolean {
  let hit = false;
  walkWhile(root, (n) => {
    if (hit || n.of === "classNode" || n.of === "func") return false;
    if (n.of === "expr") {
      const e = n.node;
      if (e.kind === "function" || e.kind === "arrow" || e.kind === "class")
        return false;
      if (e.kind === "unary" && e.op === "await") hit = true;
    }
    if (n.of === "stmt") {
      const s = n.node;
      if (s.kind === "function" || s.kind === "class") return false;
      if (s.kind === "forOf" && s.await) hit = true;
      if (s.kind === "let" && s.keyword === "await using") hit = true;
    }
    return !hit;
  });
  return hit;
}
