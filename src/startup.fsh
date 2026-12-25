import { bodyOf, statementsOf, type Arenas } from "./arenas.fsh";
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

// The first read in the start-up code of a const made at start-up, `made`, that can run before the
// const is made: directly, through a function it calls, or through a closure it makes, each file's
// code running before the files importing it, or by a const made on that read, `lazily`. Consts made
// earlier are read freely.
export function readBeforeMade(
  arenas: Ref<Arenas>,
  startUp: InstanceId,
  made: Ref<Map<string, InstanceId>>,
  lazily: Ref<Set<InstanceId>>,
): CompileError | undefined {
  const inst = arenas.instanceOf(startUp);
  const body = bodyOf(arenas, inst);
  let pending = new Set<InstanceId>();
  for (const c of made.values()) pending.add(c);
  for (const s of statementsOf(arenas, inst)) {
    const making = madeConst(s);
    const own = making !== undefined ? made.get(making) : undefined;
    let found: CompileError | undefined = undefined;
    walkWhile({ of: "stmt", node: s }, (n) => {
      if (found !== undefined || n.of === "classNode" || n.of === "func")
        return false;
      if (n.of !== "expr") return true;
      const e = n.node;
      if (e.kind === "arrow" || e.kind === "function" || e.kind === "class")
        return false;
      const target = inst.calls.get(e) ?? inst.setters.get(e);
      if (target === undefined) return true;
      const read = pending.has(target)
        ? target
        : reaches(arenas, target, pending, lazily);
      if (read !== undefined)
        found = early(arenas, read, { start: e.start, end: e.end });
      return found === undefined;
    });
    // A closure the statement makes may run while it does.
    if (found === undefined && inst.inner !== undefined) {
      for (const c of inst.inner!) {
        const b = bodyOf(arenas, arenas.instanceOf(c));
        if (b.start < s.start || b.end > s.end) continue;
        const read = reaches(arenas, c, pending, lazily);
        if (read !== undefined) {
          found = early(arenas, read, { start: b.start, end: b.end });
          break;
        }
      }
    }
    if (found !== undefined) return found;
    if (own !== undefined) pending.delete(own);
  }
  return undefined;
}

// The const of `pending` the function `from`, or one it calls or makes, reads.
function reaches(
  arenas: Ref<Arenas>,
  from: InstanceId,
  pending: Ref<Set<InstanceId>>,
  lazily: Ref<Set<InstanceId>>,
): InstanceId | undefined {
  if (pending.size === 0) return undefined;
  let seen = new Set<InstanceId>();
  let stack: InstanceId[] = [from];
  while (stack.length > 0) {
    const at = stack.pop()!;
    if (seen.has(at)) continue;
    seen.add(at);
    if (pending.has(at)) return at;
    const i = arenas.instanceOf(at);
    if (bodyOf(arenas, i).comptime !== undefined && !lazily.has(at)) continue;
    for (const to of i.calls.values()) stack.push(to);
    for (const to of i.setters.values()) stack.push(to);
    if (i.inner !== undefined) for (const to of i.inner!) stack.push(to);
  }
  return undefined;
}

function early(
  arenas: Ref<Arenas>,
  c: InstanceId,
  at: Ref<Span>,
): CompileError {
  const b = bodyOf(arenas, arenas.instanceOf(c));
  let e = catalogued(
    "E0403",
    "startup.readBeforeMade",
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
): boolean {
  let body: Stmt[] = [];
  for (const i of evaluationOrder(imports)) {
    let taken = runs[i]!.splice(0);
    taken.reverse();
    while (taken.length > 0) body.push(taken.pop()!);
  }
  if (body.length === 0) return false;
  const m = program.findIndex(
    (s) => s.kind === "function" && s.name === "main" && s.body !== undefined,
  );
  // Consts alone give a program no main of its own.
  if (m < 0 && body.every((s) => madeConst(s) !== undefined)) return false;
  const awaits = awaitsAtTop(body);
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
    return true;
  }
  const changed = runningStartUp(ids, program[m as usize]!, awaits);
  if (changed !== undefined) program.splice(m, 1, changed);
  return true;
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

function runStartUp(ids: Mut<Ids>, awaits: boolean, at: Ref<Span>): Stmt {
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
function awaitsAtTop(body: Ref<Stmt[]>): boolean {
  return awaitsUnder({ of: "stmts", node: body });
}

function awaitsUnder(root: AnyNode): boolean {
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
