import { nextId, walkWhile, type Ids } from "./nodes.fsh";
import type { Expr, Func, Span, Stmt, TypeNode } from "./parser.fsh";
import { cloneStmt, cloneTypeNode } from "./rebuild.fsh";

// A program's top-level statements that do something rather than declare, gathered while its
// files are linked into one function `main` runs first: each file's after those of the files it
// imports, as ES modules evaluate.

// The function holding the program's start-up code, named so no program can write it.
export const START_UP = "start-up";

const RUNS = new Set(["expr", "if", "while", "doWhile", "switch", "labeled", "throw", "try", "for", "forIn", "forOf", "block", "unsafe", "debugger"]);

// Whether a top-level statement runs at start-up rather than declaring something.
export function runsAtStartUp(s: Ref<Stmt>): boolean {
  return RUNS.has(s.kind);
}

// An entry file's `main();` or `await main();`, which says only what a native program does anyway.
export function callsMain(s: Ref<Stmt>): boolean {
  if (s.kind !== "expr") return false;
  const e: Ref<Expr> = s.expr.kind === "unary" && s.expr.op === "await" ? s.expr.operand : s.expr;
  return e.kind === "call" && e.callee.kind === "ident" && e.callee.name === "main" && e.args.length === 0 && e.typeArgs.length === 0;
}

// The files in the order they run: each after the files it imports, in the order it imports
// them, from the entry, file 0. A file already begun is passed over, which is how ES cuts a cycle.
export function evaluationOrder(imports: Ref<usize[][]>): usize[] {
  let seen = new Set<usize>();
  let out: usize[] = [];
  for (let i: usize = 0; i < imports.length; i++) visit(imports, i, seen, out);
  return out;
}

function visit(imports: Ref<usize[][]>, at: usize, seen: Mut<Set<usize>>, out: Mut<usize[]>): void {
  if (seen.has(at)) return;
  seen.add(at);
  for (const to of imports[at]!) visit(imports, to, seen, out);
  out.push(at);
}

// Adds to `program` the function running `runs`, each file's start-up statements by its index,
// in the order `imports` gives, and has `main` call it first, awaiting it when the code awaits;
// a program with no `main` gets one doing only that. Nothing changes when no file has any, and
// whether one did is given.
export function startUp(ids: Mut<Ids>, program: Mut<Stmt[]>, runs: Mut<Stmt[][]>, imports: Ref<usize[][]>): boolean {
  let body: Stmt[] = [];
  for (const i of evaluationOrder(imports)) {
    let taken = runs[i]!.splice(0);
    taken.reverse();
    while (taken.length > 0) body.push(taken.pop()!);
  }
  if (body.length === 0) return false;
  const awaits = awaitsAtTop(body);
  const at: Span = { start: body[0]!.start, end: body[0]!.end };
  const made: Func = { id: nextId(ids), kind: "function", name: START_UP, async: awaits, generator: false, macro: false, typeParams: [], params: [], returnType: undefined, body, start: at.start, end: at.end };
  program.push(made);
  const m = program.findIndex((s) => s.kind === "function" && s.name === "main" && s.body !== undefined);
  if (m < 0) {
    const main: Func = { id: nextId(ids), kind: "function", name: "main", async: awaits, generator: false, macro: false, typeParams: [], params: [], returnType: undefined, body: [runStartUp(ids, awaits, at)], start: at.start, end: at.end };
    program.push(main);
    return true;
  }
  const changed = runningStartUp(ids, program[m as usize]!, awaits);
  if (changed !== undefined) program.splice(m, 1, changed);
  return true;
}

// `main` running the start-up code first, made async when that awaits.
function runningStartUp(ids: Mut<Ids>, main: Ref<Stmt>, awaits: boolean): Stmt | undefined {
  if (main.kind !== "function") return undefined;
  let given: Stmt[] = [runStartUp(ids, awaits, { start: main.start, end: main.end })];
  if (main.body !== undefined) for (const s of main.body!) given.push(cloneStmt(s));
  const async = main.async || awaits;
  const returnType = main.returnType === undefined ? undefined : awaits && !main.async ? promiseOf(ids, cloneTypeNode(main.returnType!)) : cloneTypeNode(main.returnType!);
  const changed: Func = { ...main, async, returnType, body: given };
  return changed;
}

function runStartUp(ids: Mut<Ids>, awaits: boolean, at: Ref<Span>): Stmt {
  const call: Expr = { id: nextId(ids), kind: "call", callee: { id: nextId(ids), kind: "ident", name: START_UP, start: at.start, end: at.start }, args: [], typeArgs: [], optional: false, start: at.start, end: at.start };
  const expr: Expr = awaits ? { id: nextId(ids), kind: "unary", op: "await", operand: call, start: at.start, end: at.start } : call;
  return { id: nextId(ids), kind: "expr", expr, start: at.start, end: at.start };
}

function promiseOf(ids: Mut<Ids>, t: TypeNode): TypeNode {
  const start = t.start;
  const end = t.end;
  return { id: nextId(ids), kind: "ref", name: "Promise", args: [t], start, end };
}

// Whether the statements await outside any function or class they hold.
function awaitsAtTop(body: Ref<Stmt[]>): boolean {
  let hit = false;
  walkWhile({ of: "stmts", node: body }, (n) => {
    if (hit || n.of === "classNode" || n.of === "func") return false;
    if (n.of === "expr") {
      const e = n.node;
      if (e.kind === "function" || e.kind === "arrow" || e.kind === "class") return false;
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
