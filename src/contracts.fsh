import { spawnSync, which } from "std:child_process";
import {
  bodyOf,
  statementsOf,
  type ContractClause,
  type InstanceId,
  type LocalId,
} from "./arenas.fsh";
import type { Tables } from "./compilation.fsh";
import { bodyWritten, isArray } from "./context.fsh";
import { catalogued, type CompileError } from "./diag.fsh";
import { nextId, renumberExpr, walk, type Ids } from "./nodes.fsh";
import {
  contractMarkKind,
  type Expr,
  type Span,
  type Stmt,
} from "./parser.fsh";
import { textAt } from "./program.fsh";
import { cloneExpr } from "./rebuild.fsh";
import { isInteger, type Type } from "./typing.fsh";

// Static contract verification via SMT-LIB2 and an external z3 process.
//
// Each sized integer type is encoded as an unbounded SMT `Int` accompanied by explicit
// type-range assumptions and overflow obligations on `+`, `-`, `*`, and unary `-`.
// Every verification condition is checked by negating the goal inside `(push)` / `(pop)`:
// `unsat` proves the obligation, `sat` extracts a counterexample model via `(get-model)`
// and fails compilation with `E0612`, and `unknown`, timeout, or a missing `z3` binary
// emits a warning and falls back to runtime contract assertions.

export type SmtDecl = {
  name: string;
  sort: string;
};

export type SmtLogic = "QF_LIA" | "QF_NIA" | "ALL";

export type SmtVc = {
  id: usize;
  instance: InstanceId;
  kind: "ensures" | "requires" | "invariant" | "overflow" | "divzero" | "bounds";
  label: string;
  fnName: string;
  start: usize;
  end: usize;
  decls: SmtDecl[];
  assumptions: string[];
  goal: string;
  trackedVars: [string, string][];
  logic: SmtLogic;
};

export type Z3BatchResult = {
  status: "ok" | "missing" | "error";
  verdicts: string[];
  raw: string;
  detail: string;
};

function pushMarkContracts(
  ids: Mut<Ids>,
  marks: Ref<Expr[] | undefined>,
  wantInvariant: boolean,
  out: Mut<ContractClause[]>,
): void {
  if (marks === undefined) return;
  for (const d of marks) {
    const kind = contractMarkKind(d);
    if (d.kind !== "call" || d.args.length !== 1) continue;
    if (!wantInvariant && (kind === "requires" || kind === "ensures")) {
      out.push({
        kind,
        expr: renumberExpr(cloneExpr(d.args[0]!), () => nextId(ids)),
        start: d.start,
        end: d.end,
      });
    } else if (wantInvariant && kind === "invariant") {
      out.push({
        kind: "invariant",
        expr: renumberExpr(cloneExpr(d.args[0]!), () => nextId(ids)),
        start: d.start,
        end: d.end,
      });
    }
  }
}

// Extracts `@requires(...)` / `@ensures(...)` clauses from `marks`, cloning and renumbering
// expressions so each body owns unique node IDs.
export function extractContracts(
  ids: Mut<Ids>,
  marks: Ref<Expr[] | undefined>,
): ContractClause[] | undefined {
  let out: ContractClause[] = [];
  pushMarkContracts(ids, marks, false, out);
  return out.length > 0 ? out : undefined;
}

// Extracts `@requires(...)` / `@ensures(...)` from member `marks` plus `@invariant(...)`
// from enclosing class `classMarks`.
export function extractContractsWithClass(
  ids: Mut<Ids>,
  marks: Ref<Expr[] | undefined>,
  classMarks: Ref<Expr[] | undefined>,
): ContractClause[] | undefined {
  let out: ContractClause[] = [];
  pushMarkContracts(ids, marks, false, out);
  pushMarkContracts(ids, classMarks, true, out);
  return out.length > 0 ? out : undefined;
}

// Clones a list of contract clauses with fresh node IDs.
export function cloneContracts(
  ids: Mut<Ids>,
  clauses: Ref<ContractClause[] | undefined>,
): ContractClause[] | undefined {
  if (clauses === undefined || clauses.length === 0) return undefined;
  let out: ContractClause[] = [];
  for (const c of clauses) {
    out.push({
      kind: c.kind,
      expr: renumberExpr(cloneExpr(c.expr), () => nextId(ids)),
      start: c.start,
      end: c.end,
    });
  }
  return out;
}

// Locates `z3` on `PATH` (or via `FISH_Z3` override; empty string or `"none"` disables z3).
export function findZ3(): string | undefined {
  const env = process.env.FISH_Z3;
  if (env !== undefined) {
    if (env === "" || env === "none") return undefined;
    return env;
  }
  const found = which("z3");
  return found === null ? undefined : found;
}

function strongestLogic(a: SmtLogic, b: SmtLogic): SmtLogic {
  if (a === "ALL" || b === "ALL") return "ALL";
  if (a === "QF_NIA" || b === "QF_NIA") return "QF_NIA";
  return "QF_LIA";
}

// Builds a single batched SMT-LIB2 script using `(push)` / `(pop)` per verification condition.
export function buildSmtScript(vcs: Ref<SmtVc[]>): string {
  let logic: SmtLogic = "QF_LIA";
  for (const vc of vcs) logic = strongestLogic(logic, vc.logic);
  let lines: string[] = [`(set-logic ${logic})`];
  for (const vc of vcs) {
    lines.push(`; vc ${vc.id}: ${vc.fnName} (${vc.kind})`);
    lines.push("(push)");
    for (const d of vc.decls) {
      lines.push(`(declare-const ${d.name} ${d.sort})`);
    }
    for (const a of vc.assumptions) {
      lines.push(`(assert ${a})`);
    }
    lines.push(`(assert (not ${vc.goal}))`);
    lines.push("(check-sat)");
    lines.push("(pop)");
  }
  return `${lines.join("\n")}\n`;
}

// Builds a single-VC SMT-LIB2 script that requests `(get-model)` to extract a counterexample.
export function buildSingleModelScript(vc: Ref<SmtVc>): string {
  let lines: string[] = [`(set-logic ${vc.logic})`];
  for (const d of vc.decls) {
    lines.push(`(declare-const ${d.name} ${d.sort})`);
  }
  for (const a of vc.assumptions) {
    lines.push(`(assert ${a})`);
  }
  lines.push(`(assert (not ${vc.goal}))`);
  lines.push("(check-sat)");
  lines.push("(get-model)");
  return `${lines.join("\n")}\n`;
}

// Runs `z3 -smt2 -in -T:<timeoutSecs>` on `script` and parses line-by-line solver verdicts.
export function runZ3Batch(
  script: string,
  timeoutSecs: i64 = 10,
): Z3BatchResult {
  const z3 = findZ3();
  if (z3 === undefined) {
    return {
      status: "missing",
      verdicts: [],
      raw: "",
      detail: "z3 not found on PATH",
    };
  }
  const run = spawnSync(z3!, ["-smt2", "-in", `-T:${timeoutSecs}`], {
    input: script,
  });
  const stdout = new TextDecoder().decode(run.stdout);
  const stderr = new TextDecoder().decode(run.stderr);
  const statusCode = run.status === null ? -1 : run.status!;
  if (statusCode !== 0) {
    return {
      status: "error",
      verdicts: [],
      raw: stdout,
      detail:
        stderr.trim() !== "" ? stderr.trim() : `z3 exited with ${statusCode}`,
    };
  }
  let verdicts: string[] = [];
  for (const rawLine of stdout.split("\n")) {
    const line = rawLine.trim();
    if (line.startsWith("(error") || line.startsWith("error:")) {
      return {
        status: "error",
        verdicts: [],
        raw: stdout,
        detail: line,
      };
    }
    if (
      line === "sat" ||
      line === "unsat" ||
      line === "unknown" ||
      line === "timeout"
    ) {
      verdicts.push(line);
    }
  }
  for (const rawErr of stderr.split("\n")) {
    const line = rawErr.trim();
    if (line.startsWith("(error") || line.startsWith("error:")) {
      return {
        status: "error",
        verdicts: [],
        raw: stdout,
        detail: line,
      };
    }
  }
  return {
    status: "ok",
    verdicts,
    raw: stdout,
    detail: stderr.trim(),
  };
}

// Parses Z3 `(get-model)` output into a map from SMT symbol name to formatted scalar value.
export function parseSmtModel(output: string): Map<string, string> {
  let out = new Map<string, string>();
  let i: usize = 0;
  const n = output.length;
  const marker = "(define-fun ";
  while (i < n) {
    const pos = output.indexOf(marker, i as i64);
    if (pos < 0) break;
    let cur: usize = (pos as usize) + marker.length;
    while (cur < n && isSpace(output.charCodeAt(cur) as u32)) cur++;
    const nameStart = cur;
    while (
      cur < n &&
      !isSpace(output.charCodeAt(cur) as u32) &&
      output[cur] !== "(" &&
      output[cur] !== ")"
    )
      cur++;
    const name = output.slice(nameStart as i64, cur as i64);
    let depth: i64 = 1;
    let endCur: usize = (pos as usize) + 1;
    while (endCur < n && depth > 0) {
      const ch = output[endCur];
      if (ch === "(") depth++;
      else if (ch === ")") depth--;
      endCur++;
    }
    const form = output.slice(pos, endCur as i64);
    const emptyArgs = form.indexOf("()");
    if (emptyArgs >= 0) {
      let valStart: usize = (emptyArgs as usize) + 2;
      while (valStart < form.length && isSpace(form.charCodeAt(valStart) as u32))
        valStart++;
      if (valStart < form.length && form[valStart] === "(") {
        let sDepth: i64 = 1;
        valStart++;
        while (valStart < form.length && sDepth > 0) {
          if (form[valStart] === "(") sDepth++;
          else if (form[valStart] === ")") sDepth--;
          valStart++;
        }
      } else {
        while (
          valStart < form.length &&
          !isSpace(form.charCodeAt(valStart) as u32) &&
          form[valStart] !== ")"
        )
          valStart++;
      }
      while (valStart < form.length && isSpace(form.charCodeAt(valStart) as u32))
        valStart++;
      let valEnd: usize = form.length;
      if (valEnd > 0 && form[valEnd - 1] === ")") valEnd--;
      const rawVal = form.slice(valStart as i64, valEnd as i64).trim();
      const formatted = formatSmtValue(rawVal);
      if (formatted !== undefined) out.set(name, formatted);
    }
    i = endCur;
  }
  return out;
}

function isSpace(code: u32): boolean {
  return code === 32 || code === 9 || code === 10 || code === 13;
}

function formatSmtValue(raw: string): string | undefined {
  if (raw === "") return undefined;
  if (raw === "true" || raw === "false") return raw;
  if (raw.startsWith("(- ") && raw.endsWith(")")) {
    const inner = raw.slice(3, (raw.length - 1) as i64).trim();
    if (isDigits(inner)) return `-${inner}`;
  }
  if (isDigits(raw)) return raw;
  return undefined;
}

function isDigits(s: string): boolean {
  if (s.length === 0) return false;
  for (let i: usize = 0; i < s.length; i++) {
    const c = s.charCodeAt(i);
    if (c < 48 || c > 57) return false;
  }
  return true;
}

// Formats a parsed SMT model into a concise human-readable counterexample string.
export function formatCounterexample(
  model: Ref<Map<string, string>>,
  trackedVars: Ref<[string, string][]>,
): string {
  let parts: string[] = [];
  let seen = new Set<string>();
  for (const pair of trackedVars) {
    const display = pair[0];
    const smtName = pair[1];
    if (seen.has(display)) continue;
    const val = model.get(smtName);
    if (val !== undefined) {
      seen.add(display);
      parts.push(`${display} = ${val}`);
    }
  }
  return parts.join(", ");
}

// Integer range bounds `[min, max]` for Fish's sized integer types.
function intRangeByName(name: string): [string, string] | undefined {
  switch (name) {
    case "i8":
      return ["-128", "127"];
    case "i16":
      return ["-32768", "32767"];
    case "i32":
      return ["-2147483648", "2147483647"];
    case "i64":
    case "isize":
      return ["-9223372036854775808", "9223372036854775807"];
    case "u8":
      return ["0", "255"];
    case "u16":
      return ["0", "65535"];
    case "u32":
      return ["0", "4294967295"];
    case "u64":
    case "usize":
      return ["0", "18446744073709551615"];
    default:
      return undefined;
  }
}

function intRange(t: Type): [string, string] | undefined {
  return typeof t === "string" ? intRangeByName(t) : undefined;
}

function intRangeBigInt(t: Type): [bigint, bigint] | undefined {
  switch (t) {
    case "i8":
      return [-128n, 127n];
    case "i16":
      return [-32768n, 32767n];
    case "i32":
      return [-2147483648n, 2147483647n];
    case "i64":
    case "isize":
      return [-9223372036854775808n, 9223372036854775807n];
    case "u8":
      return [0n, 255n];
    case "u16":
      return [0n, 65535n];
    case "u32":
      return [0n, 4294967295n];
    case "u64":
    case "usize":
      return [0n, 18446744073709551615n];
    default:
      return undefined;
  }
}

function isWideningIntCast(srcT: Type, dstT: Type): boolean {
  if (srcT === dstT) return true;
  const sr = intRangeBigInt(srcT);
  const dr = intRangeBigInt(dstT);
  if (sr === undefined || dr === undefined) return false;
  return sr[0] >= dr[0] && sr[1] <= dr[1];
}

function isPositiveConstInt(smt: string): boolean {
  return isDigits(smt) && smt !== "0";
}

function smtTruncDiv(lhs: string, rhs: string): string {
  if (isPositiveConstInt(rhs)) {
    return `(ite (>= ${lhs} 0) (div ${lhs} ${rhs}) (- (div (- ${lhs}) ${rhs})))`;
  }
  return `(ite (>= ${rhs} 0) (ite (>= ${lhs} 0) (div ${lhs} ${rhs}) (- (div (- ${lhs}) ${rhs}))) (ite (>= ${lhs} 0) (- (div ${lhs} (- ${rhs}))) (div (- ${lhs}) (- ${rhs}))))`;
}

function smtInt(s: string): string {
  if (s.startsWith("-")) return `(- ${s.slice(1)})`;
  return s;
}

function rangeConstraint(expr: string, lo: string, hi: string): string {
  return `(and (>= ${expr} ${smtInt(lo)}) (<= ${expr} ${smtInt(hi)}))`;
}

function arrayElementOf(tables: Ref<Tables>, raw: Type): Type | undefined {
  const t = tables.typing.unfold(raw);
  return isArray(tables.typing, t) ? tables.typing.rec(t).element : undefined;
}

function smtSortOf(tables: Ref<Tables>, raw: Type): string | undefined {
  const t = tables.typing.unfold(raw);
  if (isInteger(t)) return "Int";
  if (t === "boolean") return "Bool";
  const elemT = arrayElementOf(tables, t);
  if (elemT !== undefined) {
    const elem = smtSortOf(tables, elemT);
    if (elem === "Int") return "(Array Int Int)";
    if (elem === "Bool") return "(Array Int Bool)";
  }
  return undefined;
}

function isConstantIntExpr(smt: string): boolean {
  if (isDigits(smt)) return true;
  if (smt.startsWith("(- ") && smt.endsWith(")")) {
    return isDigits(smt.slice(3, (smt.length - 1) as i64).trim());
  }
  return false;
}

type SymEnv = {
  locals: Map<LocalId, string>;
  fields: Map<string, string>;
  arrayLens: Map<string, string>;
};

function cloneEnv(env: Ref<SymEnv>): SymEnv {
  return {
    locals: new Map<LocalId, string>([...env.locals]),
    fields: new Map<string, string>([...env.fields]),
    arrayLens: new Map<string, string>([...env.arrayLens]),
  };
}

type LowerCtx = {
  instance: InstanceId;
  fnName: string;
  decls: SmtDecl[];
  declared: Set<string>;
  trackedVars: [string, string][];
  globalDefs: string[];
  pathConds: string[];
  oldEnv: SymEnv;
  resultSmt: string | undefined;
  vcs: SmtVc[];
  nextVcId: usize;
  nextSym: usize;
  logic: SmtLogic;
  unsupported: string | undefined;
  isCtor: boolean;
  isMethod: boolean;
};

function freshSym(ctx: Mut<LowerCtx>, base: string, sort: string): string {
  const safe = sanitizeSmtName(base);
  const name = `${safe}__${ctx.nextSym}`;
  ctx.nextSym++;
  declareSym(ctx, name, sort);
  return name;
}

function declareSym(ctx: Mut<LowerCtx>, name: string, sort: string): void {
  if (ctx.declared.has(name)) return;
  ctx.declared.add(name);
  ctx.decls.push({ name, sort });
}

function sanitizeSmtName(raw: string): string {
  let out = "";
  for (let i: usize = 0; i < raw.length; i++) {
    const c = raw.charCodeAt(i);
    const ok =
      (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      (c >= 48 && c <= 57) ||
      c === 95;
    out = `${out}${ok ? raw[i]! : "_"}`;
  }
  if (out === "" || (out.charCodeAt(0) >= 48 && out.charCodeAt(0) <= 57))
    return `v_${out}`;
  return out;
}

function addVc(
  ctx: Mut<LowerCtx>,
  kind: SmtVc["kind"],
  label: string,
  at: Span,
  goal: string,
): void {
  const id = ctx.nextVcId;
  ctx.nextVcId++;
  let decls: SmtDecl[] = [];
  for (const d of ctx.decls) decls.push({ name: d.name, sort: d.sort });
  let tracked: [string, string][] = [];
  for (const t of ctx.trackedVars) tracked.push([t[0], t[1]]);
  let assumptions: string[] = [];
  for (const g of ctx.globalDefs) assumptions.push(g);
  for (const p of ctx.pathConds) assumptions.push(p);
  ctx.vcs.push({
    id,
    instance: ctx.instance,
    kind,
    label,
    fnName: ctx.fnName,
    start: at.start,
    end: at.end,
    decls,
    assumptions,
    goal,
    trackedVars: tracked,
    logic: ctx.logic,
  });
}

function noteUnsupported(ctx: Mut<LowerCtx>, reason: string): void {
  if (ctx.unsupported === undefined) ctx.unsupported = reason;
}

function exprType(
  tables: Ref<Tables>,
  instance: InstanceId,
  e: Ref<Expr>,
): Type | undefined {
  return tables.arenas.instanceOf(instance).types.get(e);
}

function checkOverflow(
  tables: Ref<Tables>,
  ctx: Mut<LowerCtx>,
  op: string,
  resSmt: string,
  t: Type,
  at: Span,
): void {
  const range = intRange(tables.typing.unfold(t));
  if (range === undefined) return;
  addVc(
    ctx,
    "overflow",
    op,
    at,
    rangeConstraint(resSmt, range[0], range[1]),
  );
}

function lowerExpr(
  tables: Ref<Tables>,
  ctx: Mut<LowerCtx>,
  env: Mut<SymEnv>,
  e: Ref<Expr>,
  checkOps: boolean,
): string | undefined {
  const rawT = exprType(tables, ctx.instance, e);
  const t: Type = rawT !== undefined ? tables.typing.unfold(rawT) : "i64";
  switch (e.kind) {
    case "int":
      return smtInt(`${e.value}`);
    case "bigint":
      return smtInt(`${e.value}`);
    case "bool":
      return e.value ? "true" : "false";
    case "ident": {
      const inst = tables.arenas.instanceOf(ctx.instance);
      const local = inst.locals.get(e);
      if (local !== undefined) {
        if (inst.resultLocal !== undefined && local === inst.resultLocal!) {
          if (ctx.resultSmt !== undefined) return ctx.resultSmt!;
        }
        const bound = env.locals.get(local);
        if (bound !== undefined) return bound;
      }
      if (e.name === "result" && ctx.resultSmt !== undefined)
        return ctx.resultSmt!;
      noteUnsupported(ctx, `unresolved identifier '${e.name}'`);
      return undefined;
    }
    case "member": {
      if (e.object.kind === "ident") {
        const r = intRangeByName(e.object.name);
        if (r !== undefined) {
          if (e.name === "MIN") return smtInt(r[0]);
          if (e.name === "MAX") return smtInt(r[1]);
        }
      }
      const objT = exprType(tables, ctx.instance, e.object);
      if (
        objT !== undefined &&
        arrayElementOf(tables, objT) !== undefined &&
        e.name === "length"
      ) {
        const arrSmt = lowerExpr(tables, ctx, env, e.object, checkOps);
        if (arrSmt === undefined) return undefined;
        const lenSym = env.arrayLens.get(arrSmt);
        if (lenSym !== undefined) return lenSym;
        const freshLen = freshSym(ctx, `${arrSmt}_len`, "Int");
        ctx.pathConds.push(`(>= ${freshLen} 0)`);
        env.arrayLens.set(arrSmt, freshLen);
        return freshLen;
      }
      const key = fieldKeyOf(e);
      if (key !== undefined) {
        const existing = env.fields.get(key);
        if (existing !== undefined) return existing;
        const sort = smtSortOf(tables, t);
        if (sort === undefined) {
          noteUnsupported(ctx, `field '${key}' of non-SMT type`);
          return undefined;
        }
        const sym = freshSym(ctx, key, sort);
        ctx.trackedVars.push([key, sym]);
        const r = intRange(t);
        if (r !== undefined)
          ctx.pathConds.push(rangeConstraint(sym, r[0], r[1]));
        env.fields.set(key, sym);
        return sym;
      }
      noteUnsupported(ctx, `member access '.${e.name}'`);
      return undefined;
    }
    case "index": {
      ctx.logic = strongestLogic(ctx.logic, "ALL");
      const arrSmt = lowerExpr(tables, ctx, env, e.object, checkOps);
      const idxSmt = lowerExpr(tables, ctx, env, e.index, checkOps);
      if (arrSmt === undefined || idxSmt === undefined) return undefined;
      let lenSym = env.arrayLens.get(arrSmt);
      if (lenSym === undefined) {
        lenSym = freshSym(ctx, `${arrSmt}_len`, "Int");
        ctx.pathConds.push(`(>= ${lenSym} 0)`);
        env.arrayLens.set(arrSmt, lenSym);
      }
      if (checkOps) {
        addVc(
          ctx,
          "bounds",
          "index",
          { start: e.start, end: e.end },
          `(and (>= ${idxSmt} 0) (< ${idxSmt} ${lenSym}))`,
        );
      }
      return `(select ${arrSmt} ${idxSmt})`;
    }
    case "unary": {
      const inner = lowerExpr(tables, ctx, env, e.operand, checkOps);
      if (inner === undefined) return undefined;
      if (e.op === "!") return `(not ${inner})`;
      if (e.op === "+") return inner;
      if (e.op === "-") {
        const neg = `(- ${inner})`;
        if (checkOps && isInteger(t)) {
          checkOverflow(tables, ctx, "-", neg, t, {
            start: e.start,
            end: e.end,
          });
        }
        return neg;
      }
      if (e.op === "~") {
        noteUnsupported(ctx, "bitwise operator '~'");
        return undefined;
      }
      noteUnsupported(ctx, `unary '${e.op}'`);
      return undefined;
    }
    case "binary": {
      const lhs = lowerExpr(tables, ctx, env, e.left, checkOps);
      const rhs = lowerExpr(tables, ctx, env, e.right, checkOps);
      if (lhs === undefined || rhs === undefined) return undefined;
      const at: Span = { start: e.start, end: e.end };
      switch (e.op) {
        case "+": {
          const res = `(+ ${lhs} ${rhs})`;
          if (checkOps && isInteger(t))
            checkOverflow(tables, ctx, "+", res, t, at);
          return res;
        }
        case "-": {
          const res = `(- ${lhs} ${rhs})`;
          if (checkOps && isInteger(t))
            checkOverflow(tables, ctx, "-", res, t, at);
          return res;
        }
        case "*": {
          if (!isConstantIntExpr(lhs) && !isConstantIntExpr(rhs)) {
            ctx.logic = strongestLogic(ctx.logic, "QF_NIA");
          }
          const res = `(* ${lhs} ${rhs})`;
          if (checkOps && isInteger(t))
            checkOverflow(tables, ctx, "*", res, t, at);
          return res;
        }
        case "/": {
          if (!isConstantIntExpr(rhs)) {
            ctx.logic = strongestLogic(ctx.logic, "QF_NIA");
          }
          if (checkOps && isInteger(t)) {
            const r = intRange(t);
            const nonZero = `(not (= ${rhs} 0))`;
            const divGoal =
              r !== undefined && r[0].startsWith("-")
                ? `(and ${nonZero} (not (and (= ${lhs} ${smtInt(r[0])}) (= ${rhs} (- 1)))))`
                : nonZero;
            addVc(ctx, "divzero", "/", at, divGoal);
          }
          return smtTruncDiv(lhs, rhs);
        }
        case "%": {
          if (!isConstantIntExpr(rhs)) {
            ctx.logic = strongestLogic(ctx.logic, "QF_NIA");
          }
          if (checkOps && isInteger(t)) {
            const r = intRange(t);
            const nonZero = `(not (= ${rhs} 0))`;
            const remGoal =
              r !== undefined && r[0].startsWith("-")
                ? `(and ${nonZero} (not (and (= ${lhs} ${smtInt(r[0])}) (= ${rhs} (- 1)))))`
                : nonZero;
            addVc(ctx, "divzero", "%", at, remGoal);
          }
          const q = smtTruncDiv(lhs, rhs);
          return `(- ${lhs} (* ${rhs} ${q}))`;
        }
        case "===":
        case "==":
          return `(= ${lhs} ${rhs})`;
        case "!==":
        case "!=":
          return `(not (= ${lhs} ${rhs}))`;
        case "<":
          return `(< ${lhs} ${rhs})`;
        case "<=":
          return `(<= ${lhs} ${rhs})`;
        case ">":
          return `(> ${lhs} ${rhs})`;
        case ">=":
          return `(>= ${lhs} ${rhs})`;
        case "&&":
          return `(and ${lhs} ${rhs})`;
        case "||":
          return `(or ${lhs} ${rhs})`;
        case "&":
        case "|":
        case "^":
        case "<<":
        case ">>":
        case ">>>":
          noteUnsupported(ctx, `bitwise operator '${e.op}'`);
          return undefined;
        default:
          noteUnsupported(ctx, `binary operator '${e.op}'`);
          return undefined;
      }
    }
    case "conditional": {
      const c = lowerExpr(tables, ctx, env, e.cond, checkOps);
      const tVal = lowerExpr(tables, ctx, env, e.then, checkOps);
      const eVal = lowerExpr(tables, ctx, env, e.else, checkOps);
      if (c === undefined || tVal === undefined || eVal === undefined)
        return undefined;
      return `(ite ${c} ${tVal} ${eVal})`;
    }
    case "call": {
      if (tables.contractOlds.has(e) && e.args.length === 1) {
        let oldCopy = cloneEnv(ctx.oldEnv);
        return lowerExpr(tables, ctx, oldCopy, e.args[0]!, false);
      }
      if (
        e.callee.kind === "member" &&
        e.callee.object.kind === "ident" &&
        e.callee.object.name === "Math"
      ) {
        if (e.callee.name === "min" && e.args.length === 2) {
          const a = lowerExpr(tables, ctx, env, e.args[0]!, checkOps);
          const b = lowerExpr(tables, ctx, env, e.args[1]!, checkOps);
          if (a === undefined || b === undefined) return undefined;
          return `(ite (<= ${a} ${b}) ${a} ${b})`;
        }
        if (e.callee.name === "max" && e.args.length === 2) {
          const a = lowerExpr(tables, ctx, env, e.args[0]!, checkOps);
          const b = lowerExpr(tables, ctx, env, e.args[1]!, checkOps);
          if (a === undefined || b === undefined) return undefined;
          return `(ite (>= ${a} ${b}) ${a} ${b})`;
        }
        if (e.callee.name === "abs" && e.args.length === 1) {
          const a = lowerExpr(tables, ctx, env, e.args[0]!, checkOps);
          if (a === undefined) return undefined;
          return `(ite (< ${a} 0) (- ${a}) ${a})`;
        }
      }
      const calleeInstId = tables.arenas.instanceOf(ctx.instance).calls.get(e);
      if (calleeInstId !== undefined) {
        const calleeInst = tables.arenas.instanceOf(calleeInstId);
        const calleeBody = bodyOf(tables.arenas, calleeInst);
        // Method calls may mutate receiver state; fall back to runtime checks.
        if (e.callee.kind === "member" || calleeBody.self !== undefined) {
          noteUnsupported(ctx, "method call may mutate receiver state");
          return undefined;
        }
        if (
          calleeBody.contracts !== undefined &&
          calleeBody.contracts!.length > 0
        ) {
          let argSmts: string[] = [];
          for (const a of e.args) {
            const v = lowerExpr(tables, ctx, env, a, checkOps);
            if (v === undefined) return undefined;
            argSmts.push(v);
          }
          let calleeEnv: SymEnv = {
            locals: new Map<LocalId, string>(),
            fields: new Map<string, string>(),
            arrayLens: new Map<string, string>(),
          };
          for (
            let i: usize = 0;
            i < calleeBody.params.length && i < argSmts.length;
            i++
          ) {
            const pl = calleeInst.locals.get(calleeBody.params[i]!);
            if (pl !== undefined) calleeEnv.locals.set(pl, argSmts[i]!);
          }
          const sort = smtSortOf(tables, t);
          if (sort === undefined) {
            noteUnsupported(ctx, `call return type of '${calleeBody.name}'`);
            return undefined;
          }
          const retSym = freshSym(ctx, `call_${calleeBody.name}`, sort);
          const r = intRange(t);
          if (r !== undefined)
            ctx.pathConds.push(rangeConstraint(retSym, r[0], r[1]));
          const savedInst = ctx.instance;
          const savedResult = ctx.resultSmt;
          const savedOldEnv = cloneEnv(ctx.oldEnv);
          ctx.instance = calleeInstId;
          ctx.resultSmt = retSym;
          ctx.oldEnv = cloneEnv(calleeEnv);
          const contractCount = calleeBody.contracts!.length;
          for (let ci: usize = 0; ci < contractCount; ci++) {
            const clKind = calleeBody.contracts![ci]!.kind;
            if (clKind === "requires") {
              const reqStart = calleeBody.contracts![ci]!.expr.start;
              const reqEnd = calleeBody.contracts![ci]!.expr.end;
              const reqSmt = lowerExpr(
                tables,
                ctx,
                calleeEnv,
                calleeBody.contracts![ci]!.expr,
                false,
              );
              if (reqSmt !== undefined) {
                ctx.instance = savedInst;
                addVc(
                  ctx,
                  "requires",
                  textAt(tables.files, {
                    start: reqStart,
                    end: reqEnd,
                  }),
                  { start: e.start, end: e.end },
                  reqSmt,
                );
                ctx.instance = calleeInstId;
              }
            }
          }
          for (let ci: usize = 0; ci < contractCount; ci++) {
            const clKind = calleeBody.contracts![ci]!.kind;
            if (clKind === "ensures") {
              const ensSmt = lowerExpr(
                tables,
                ctx,
                calleeEnv,
                calleeBody.contracts![ci]!.expr,
                false,
              );
              if (ensSmt !== undefined) ctx.pathConds.push(ensSmt);
            }
          }
          ctx.instance = savedInst;
          ctx.resultSmt = savedResult;
          ctx.oldEnv = savedOldEnv;
          return retSym;
        }
      }
      noteUnsupported(ctx, "uncontracted function call");
      return undefined;
    }
    case "assign": {
      const rhs = lowerExpr(tables, ctx, env, e.value, checkOps);
      if (rhs === undefined) return undefined;
      return applyAssign(
        tables,
        ctx,
        env,
        e.target,
        e.op,
        rhs,
        t,
        { start: e.start, end: e.end },
        checkOps,
      );
    }
    case "update": {
      const cur = lowerExpr(tables, ctx, env, e.operand, false);
      if (cur === undefined) return undefined;
      const next = e.op === "++" ? `(+ ${cur} 1)` : `(- ${cur} 1)`;
      if (checkOps && isInteger(t)) {
        checkOverflow(tables, ctx, e.op, next, t, {
          start: e.start,
          end: e.end,
        });
      }
      applyAssign(
        tables,
        ctx,
        env,
        e.operand,
        "=",
        next,
        t,
        { start: e.start, end: e.end },
        false,
      );
      return e.prefix ? next : cur;
    }
    case "as": {
      const srcRaw = exprType(tables, ctx.instance, e.expr);
      const srcT =
        srcRaw !== undefined ? tables.typing.unfold(srcRaw) : undefined;
      if (srcT !== undefined && isWideningIntCast(srcT, t)) {
        return lowerExpr(tables, ctx, env, e.expr, checkOps);
      }
      noteUnsupported(ctx, "narrowing or sign-changing 'as' cast");
      return undefined;
    }
    case "satisfies":
      return lowerExpr(tables, ctx, env, e.expr, checkOps);
    default:
      noteUnsupported(ctx, `expression '${e.kind}'`);
      return undefined;
  }
}

function fieldKeyOf(e: Ref<Expr>): string | undefined {
  if (e.kind !== "member") return undefined;
  if (e.object.kind === "this") return `this.${e.name}`;
  if (e.object.kind === "ident") return `${e.object.name}.${e.name}`;
  return undefined;
}

function applyAssign(
  tables: Ref<Tables>,
  ctx: Mut<LowerCtx>,
  env: Mut<SymEnv>,
  target: Ref<Expr>,
  op: string,
  rhs: string,
  t: Type,
  at: Span,
  checkOps: boolean,
): string | undefined {
  let val = rhs;
  if (op !== "=") {
    const prev = lowerExpr(tables, ctx, env, target, false);
    if (prev === undefined) return undefined;
    if (op === "+=") {
      val = `(+ ${prev} ${rhs})`;
      if (checkOps && isInteger(t))
        checkOverflow(tables, ctx, "+=", val, t, at);
    } else if (op === "-=") {
      val = `(- ${prev} ${rhs})`;
      if (checkOps && isInteger(t))
        checkOverflow(tables, ctx, "-=", val, t, at);
    } else if (op === "*=") {
      if (!isConstantIntExpr(prev) && !isConstantIntExpr(rhs))
        ctx.logic = strongestLogic(ctx.logic, "QF_NIA");
      val = `(* ${prev} ${rhs})`;
      if (checkOps && isInteger(t))
        checkOverflow(tables, ctx, "*=", val, t, at);
    } else {
      noteUnsupported(ctx, `compound assignment '${op}'`);
      return undefined;
    }
  }
  const sort = smtSortOf(tables, t) ?? "Int";
  if (target.kind === "ident") {
    const local = tables.arenas.instanceOf(ctx.instance).locals.get(target);
    if (local !== undefined) {
      const ssa = freshSym(ctx, target.name, sort);
      ctx.globalDefs.push(`(= ${ssa} ${val})`);
      env.locals.set(local, ssa);
      return ssa;
    }
  }
  const key = fieldKeyOf(target);
  if (key !== undefined) {
    const ssa = freshSym(ctx, key, sort);
    ctx.globalDefs.push(`(= ${ssa} ${val})`);
    env.fields.set(key, ssa);
    return ssa;
  }
  noteUnsupported(ctx, "complex assignment target");
  return undefined;
}

type ModifiedSet = {
  locals: Map<LocalId, [string, Type]>;
  fields: Map<string, Type>;
  unsupported: string | undefined;
};

// Recursively collects all locals and `this.field` keys modified inside a list of statements
// (including all sub-expressions in conditions, updates, calls, and nested blocks).
function collectModified(
  tables: Ref<Tables>,
  instance: InstanceId,
  stmts: Ref<Stmt[]>,
  out: Mut<ModifiedSet>,
): void {
  for (const s of stmts) {
    switch (s.kind) {
      case "expr":
        collectModifiedExpr(tables, instance, s.expr, out);
        break;
      case "let":
        for (const d of s.declarations) {
          if (d.init !== undefined)
            collectModifiedExpr(tables, instance, d.init, out);
        }
        break;
      case "return":
        if (s.value !== undefined)
          collectModifiedExpr(tables, instance, s.value, out);
        break;
      case "if":
        collectModifiedExpr(tables, instance, s.cond, out);
        collectModified(tables, instance, s.then, out);
        if (s.else !== undefined)
          collectModified(tables, instance, s.else, out);
        break;
      case "block":
        collectModified(tables, instance, s.body, out);
        break;
      case "while":
      case "doWhile":
        collectModifiedExpr(tables, instance, s.cond, out);
        collectModified(tables, instance, s.body, out);
        break;
      case "for":
        if (s.init !== undefined)
          collectModified(tables, instance, [s.init.clone()], out);
        if (s.test !== undefined)
          collectModifiedExpr(tables, instance, s.test, out);
        if (s.update !== undefined)
          collectModifiedExpr(tables, instance, s.update, out);
        collectModified(tables, instance, s.body, out);
        break;
      default:
        break;
    }
  }
}

function collectModifiedExpr(
  tables: Ref<Tables>,
  instance: InstanceId,
  e: Ref<Expr>,
  out: Mut<ModifiedSet>,
): void {
  const inst = tables.arenas.instanceOf(instance);
  switch (e.kind) {
    case "assign": {
      const t = exprType(tables, instance, e.target) ?? "i64";
      if (e.target.kind === "ident") {
        const local = inst.locals.get(e.target);
        if (local !== undefined) out.locals.set(local, [e.target.name, t]);
      } else if (e.target.kind === "index") {
        if (out.unsupported === undefined)
          out.unsupported = "array element mutation inside loop";
        collectModifiedExpr(tables, instance, e.target.object, out);
        collectModifiedExpr(tables, instance, e.target.index, out);
      } else {
        const key = fieldKeyOf(e.target);
        if (key !== undefined) out.fields.set(key, t);
        else if (out.unsupported === undefined)
          out.unsupported = "complex assignment target inside loop";
      }
      collectModifiedExpr(tables, instance, e.value, out);
      return;
    }
    case "update": {
      const t = exprType(tables, instance, e.operand) ?? "i64";
      if (e.operand.kind === "ident") {
        const local = inst.locals.get(e.operand);
        if (local !== undefined) out.locals.set(local, [e.operand.name, t]);
      } else if (e.operand.kind === "index") {
        if (out.unsupported === undefined)
          out.unsupported = "array element update inside loop";
        collectModifiedExpr(tables, instance, e.operand.object, out);
        collectModifiedExpr(tables, instance, e.operand.index, out);
      } else {
        const key = fieldKeyOf(e.operand);
        if (key !== undefined) out.fields.set(key, t);
        else if (out.unsupported === undefined)
          out.unsupported = "complex update target inside loop";
      }
      return;
    }
    case "binary":
      collectModifiedExpr(tables, instance, e.left, out);
      collectModifiedExpr(tables, instance, e.right, out);
      return;
    case "unary":
      collectModifiedExpr(tables, instance, e.operand, out);
      return;
    case "conditional":
      collectModifiedExpr(tables, instance, e.cond, out);
      collectModifiedExpr(tables, instance, e.then, out);
      collectModifiedExpr(tables, instance, e.else, out);
      return;
    case "member":
      collectModifiedExpr(tables, instance, e.object, out);
      return;
    case "index":
      collectModifiedExpr(tables, instance, e.object, out);
      collectModifiedExpr(tables, instance, e.index, out);
      return;
    case "call": {
      const isInvariant = tables.loopInvariants.has(e);
      const isAssert = tables.asserts.has(e);
      const isPureMath =
        e.callee.kind === "member" &&
        e.callee.object.kind === "ident" &&
        e.callee.object.name === "Math";
      if (!isInvariant && !isAssert && !isPureMath && e.callee.kind === "member") {
        if (out.unsupported === undefined)
          out.unsupported = "method call inside loop";
      }
      collectModifiedExpr(tables, instance, e.callee, out);
      for (const a of e.args) collectModifiedExpr(tables, instance, a, out);
      return;
    }
    case "as":
    case "satisfies":
      collectModifiedExpr(tables, instance, e.expr, out);
      return;
    case "sequence":
      for (const x of e.exprs) collectModifiedExpr(tables, instance, x, out);
      return;
    default:
      return;
  }
}

function hasLoopInvariants(tables: Ref<Tables>, body: Ref<Stmt[]>): boolean {
  for (const s of body) {
    if (
      s.kind === "expr" &&
      s.expr.kind === "call" &&
      tables.loopInvariants.has(s.expr) &&
      s.expr.args.length === 1
    )
      return true;
  }
  return false;
}

function isLoopInvariantStmt(tables: Ref<Tables>, s: Ref<Stmt>): boolean {
  return (
    s.kind === "expr" &&
    s.expr.kind === "call" &&
    tables.loopInvariants.has(s.expr) &&
    s.expr.args.length === 1
  );
}

function emitExitPostconditions(
  tables: Ref<Tables>,
  ctx: Mut<LowerCtx>,
  env: Mut<SymEnv>,
  retSmt: string | undefined,
): void {
  const prev = ctx.resultSmt;
  ctx.resultSmt = retSmt;
  const body = bodyOf(tables.arenas, tables.arenas.instanceOf(ctx.instance));
  if (body.contracts !== undefined) {
    const count = body.contracts!.length;
    for (let i: usize = 0; i < count; i++) {
      const clKind = body.contracts![i]!.kind;
      if (clKind === "ensures" || clKind === "invariant") {
        const clStart = body.contracts![i]!.start;
        const clEnd = body.contracts![i]!.end;
        const exprStart = body.contracts![i]!.expr.start;
        const exprEnd = body.contracts![i]!.expr.end;
        const goal = lowerExpr(
          tables,
          ctx,
          env,
          body.contracts![i]!.expr,
          false,
        );
        if (goal !== undefined) {
          const label = textAt(tables.files, {
            start: exprStart,
            end: exprEnd,
          });
          addVc(
            ctx,
            clKind === "invariant" ? "invariant" : "ensures",
            label,
            { start: clStart, end: clEnd },
            goal,
          );
        }
      }
    }
  }
  ctx.resultSmt = prev;
}

// Returns true if execution definitely returned on all paths.
function lowerStmts(
  tables: Ref<Tables>,
  ctx: Mut<LowerCtx>,
  env: Mut<SymEnv>,
  stmts: Ref<Stmt[]>,
  skipInvariants: boolean,
): boolean {
  for (const s of stmts) {
    if (skipInvariants && isLoopInvariantStmt(tables, s)) continue;
    if (lowerStmt(tables, ctx, env, s)) return true;
  }
  return false;
}

function lowerLoopInvAsGoal(
  tables: Ref<Tables>,
  ctx: Mut<LowerCtx>,
  env: Mut<SymEnv>,
  body: Ref<Stmt[]>,
): void {
  for (const s of body) {
    if (
      s.kind === "expr" &&
      s.expr.kind === "call" &&
      tables.loopInvariants.has(s.expr) &&
      s.expr.args.length === 1
    ) {
      const invStart = s.expr.args[0]!.start;
      const invEnd = s.expr.args[0]!.end;
      const invSmt = lowerExpr(tables, ctx, env, s.expr.args[0]!, false);
      if (invSmt !== undefined) {
        addVc(
          ctx,
          "invariant",
          textAt(tables.files, { start: invStart, end: invEnd }),
          { start: invStart, end: invEnd },
          invSmt,
        );
      }
    }
  }
}

function assumeLoopInvs(
  tables: Ref<Tables>,
  ctx: Mut<LowerCtx>,
  env: Mut<SymEnv>,
  body: Ref<Stmt[]>,
): void {
  for (const s of body) {
    if (
      s.kind === "expr" &&
      s.expr.kind === "call" &&
      tables.loopInvariants.has(s.expr) &&
      s.expr.args.length === 1
    ) {
      const invSmt = lowerExpr(tables, ctx, env, s.expr.args[0]!, false);
      if (invSmt !== undefined) ctx.pathConds.push(invSmt);
    }
  }
}

function havocModified(
  tables: Ref<Tables>,
  ctx: Mut<LowerCtx>,
  env: Mut<SymEnv>,
  modLocals: Ref<Map<LocalId, [string, Type]>>,
  modFields: Ref<Map<string, Type>>,
  suffix: string,
): void {
  for (const [loc, info] of modLocals) {
    const sort = smtSortOf(tables, info[1]) ?? "Int";
    const sym = freshSym(ctx, `${info[0]}${suffix}`, sort);
    ctx.trackedVars.push([info[0], sym]);
    const r = intRange(tables.typing.unfold(info[1]));
    if (r !== undefined)
      ctx.pathConds.push(rangeConstraint(sym, r[0], r[1]));
    env.locals.set(loc, sym);
  }
  for (const [fk, ft] of modFields) {
    const sort = smtSortOf(tables, ft) ?? "Int";
    const sym = freshSym(ctx, `${fk}${suffix}`, sort);
    ctx.trackedVars.push([fk, sym]);
    const r = intRange(tables.typing.unfold(ft));
    if (r !== undefined)
      ctx.pathConds.push(rangeConstraint(sym, r[0], r[1]));
    env.fields.set(fk, sym);
  }
}

function lowerStmt(
  tables: Ref<Tables>,
  ctx: Mut<LowerCtx>,
  env: Mut<SymEnv>,
  s: Ref<Stmt>,
): boolean {
  switch (s.kind) {
    case "empty":
      return false;
    case "block":
      return lowerStmts(tables, ctx, env, s.body, false);
    case "expr": {
      if (
        s.expr.kind === "call" &&
        tables.loopInvariants.has(s.expr) &&
        s.expr.args.length === 1
      ) {
        const invStart = s.expr.args[0]!.start;
        const invEnd = s.expr.args[0]!.end;
        const inv = lowerExpr(tables, ctx, env, s.expr.args[0]!, false);
        if (inv !== undefined) {
          addVc(
            ctx,
            "invariant",
            textAt(tables.files, { start: invStart, end: invEnd }),
            { start: s.start, end: s.end },
            inv,
          );
        }
        return false;
      }
      if (
        s.expr.kind === "call" &&
        tables.asserts.has(s.expr) &&
        s.expr.args.length >= 1
      ) {
        const cond = lowerExpr(tables, ctx, env, s.expr.args[0]!, true);
        if (cond !== undefined) ctx.pathConds.push(cond);
        return false;
      }
      lowerExpr(tables, ctx, env, s.expr, true);
      return false;
    }
    case "let": {
      for (const d of s.declarations) {
        if (d.target.kind !== "ident") {
          noteUnsupported(ctx, "destructuring declaration");
          continue;
        }
        const local =
          tables.arenas.instanceOf(ctx.instance).locals.get(d.target) ??
          (s.declarations.length === 1
            ? tables.arenas.instanceOf(ctx.instance).locals.get(s)
            : undefined);
        if (d.init !== undefined) {
          const val = lowerExpr(tables, ctx, env, d.init, true);
          if (val !== undefined && local !== undefined) {
            const rawT = exprType(tables, ctx.instance, d.init) ?? "i64";
            const sort = smtSortOf(tables, rawT) ?? "Int";
            const ssa = freshSym(ctx, d.target.name, sort);
            ctx.globalDefs.push(`(= ${ssa} ${val})`);
            env.locals.set(local, ssa);
          }
        }
      }
      return false;
    }
    case "return": {
      let retSmt: string | undefined = undefined;
      if (s.value !== undefined) {
        retSmt = lowerExpr(tables, ctx, env, s.value, true);
      }
      emitExitPostconditions(tables, ctx, env, retSmt);
      return true;
    }
    case "if": {
      const cond = lowerExpr(tables, ctx, env, s.cond, true);
      if (cond === undefined) return false;
      const preLocals = new Map<LocalId, string>([...env.locals]);
      const preFields = new Map<string, string>([...env.fields]);
      const savedPathLen = ctx.pathConds.length;
      let thenEnv = cloneEnv(env);
      ctx.pathConds.push(cond);
      const thenRet = lowerStmts(tables, ctx, thenEnv, s.then, false);
      ctx.pathConds.splice(savedPathLen as i64);

      let elseEnv = cloneEnv(env);
      ctx.pathConds.push(`(not ${cond})`);
      const elseRet =
        s.else !== undefined
          ? lowerStmts(tables, ctx, elseEnv, s.else, false)
          : false;
      ctx.pathConds.splice(savedPathLen as i64);

      if (thenRet && elseRet) return true;
      if (thenRet && !elseRet) {
        ctx.pathConds.push(`(not ${cond})`);
        env.locals = elseEnv.locals;
        env.fields = elseEnv.fields;
        env.arrayLens = elseEnv.arrayLens;
        return false;
      }
      if (!thenRet && elseRet) {
        ctx.pathConds.push(cond);
        env.locals = thenEnv.locals;
        env.fields = thenEnv.fields;
        env.arrayLens = thenEnv.arrayLens;
        return false;
      }
      // Merge over the union of local and field keys from both branches.
      let allLocals = new Set<LocalId>();
      for (const k of thenEnv.locals.keys()) allLocals.add(k);
      for (const k of elseEnv.locals.keys()) allLocals.add(k);
      for (const loc of allLocals) {
        const tVal = thenEnv.locals.get(loc) ?? preLocals.get(loc);
        const eVal = elseEnv.locals.get(loc) ?? preLocals.get(loc);
        if (tVal !== undefined && eVal !== undefined) {
          if (tVal !== eVal)
            env.locals.set(loc, `(ite ${cond} ${tVal} ${eVal})`);
          else env.locals.set(loc, tVal);
        } else {
          env.locals.delete(loc);
        }
      }
      let allFields = new Set<string>();
      for (const k of thenEnv.fields.keys()) allFields.add(k);
      for (const k of elseEnv.fields.keys()) allFields.add(k);
      for (const fk of allFields) {
        const tVal = thenEnv.fields.get(fk) ?? preFields.get(fk);
        const eVal = elseEnv.fields.get(fk) ?? preFields.get(fk);
        if (tVal !== undefined && eVal !== undefined) {
          if (tVal !== eVal)
            env.fields.set(fk, `(ite ${cond} ${tVal} ${eVal})`);
          else env.fields.set(fk, tVal);
        } else {
          env.fields.delete(fk);
        }
      }
      return false;
    }
    case "while": {
      if (!hasLoopInvariants(tables, s.body)) {
        noteUnsupported(ctx, "loop without invariant(...) annotation");
        return false;
      }
      // 1. Base case: every loop invariant holds on entry.
      lowerLoopInvAsGoal(tables, ctx, env, s.body);

      // 2. Inductive step: havoc all variables modified in condition or body, assume invariants
      //    and loop condition, execute loop body, and prove invariants are preserved.
      let mod: ModifiedSet = {
        locals: new Map<LocalId, [string, Type]>(),
        fields: new Map<string, Type>(),
        unsupported: undefined,
      };
      collectModifiedExpr(tables, ctx.instance, s.cond, mod);
      collectModified(tables, ctx.instance, s.body, mod);
      if (mod.unsupported !== undefined) {
        noteUnsupported(ctx, mod.unsupported!);
        return false;
      }

      const savedPathLen = ctx.pathConds.length;
      let stepEnv = cloneEnv(env);
      havocModified(tables, ctx, stepEnv, mod.locals, mod.fields, "");
      assumeLoopInvs(tables, ctx, stepEnv, s.body);
      const condStep = lowerExpr(tables, ctx, stepEnv, s.cond, true);
      if (condStep !== undefined) ctx.pathConds.push(condStep);
      const bodyReturned = lowerStmts(tables, ctx, stepEnv, s.body, true);
      if (!bodyReturned) lowerLoopInvAsGoal(tables, ctx, stepEnv, s.body);
      ctx.pathConds.splice(savedPathLen as i64);

      // 3. Loop exit: havoc modified variables, assume invariants & negated loop condition.
      havocModified(tables, ctx, env, mod.locals, mod.fields, "_exit");
      assumeLoopInvs(tables, ctx, env, s.body);
      const condExit = lowerExpr(tables, ctx, env, s.cond, false);
      if (condExit !== undefined) ctx.pathConds.push(`(not ${condExit})`);
      return false;
    }
    case "for": {
      if (s.init !== undefined) lowerStmt(tables, ctx, env, s.init);
      if (!hasLoopInvariants(tables, s.body)) {
        noteUnsupported(ctx, "for-loop without invariant(...) annotation");
        return false;
      }
      lowerLoopInvAsGoal(tables, ctx, env, s.body);

      let mod: ModifiedSet = {
        locals: new Map<LocalId, [string, Type]>(),
        fields: new Map<string, Type>(),
        unsupported: undefined,
      };
      if (s.test !== undefined)
        collectModifiedExpr(tables, ctx.instance, s.test, mod);
      if (s.update !== undefined)
        collectModifiedExpr(tables, ctx.instance, s.update, mod);
      collectModified(tables, ctx.instance, s.body, mod);
      if (mod.unsupported !== undefined) {
        noteUnsupported(ctx, mod.unsupported!);
        return false;
      }

      const savedPathLen = ctx.pathConds.length;
      let stepEnv = cloneEnv(env);
      havocModified(tables, ctx, stepEnv, mod.locals, mod.fields, "");
      assumeLoopInvs(tables, ctx, stepEnv, s.body);
      if (s.test !== undefined) {
        const condStep = lowerExpr(tables, ctx, stepEnv, s.test, true);
        if (condStep !== undefined) ctx.pathConds.push(condStep);
      }
      const bodyReturned = lowerStmts(tables, ctx, stepEnv, s.body, true);
      if (!bodyReturned) {
        if (s.update !== undefined)
          lowerExpr(tables, ctx, stepEnv, s.update, true);
        lowerLoopInvAsGoal(tables, ctx, stepEnv, s.body);
      }
      ctx.pathConds.splice(savedPathLen as i64);

      havocModified(tables, ctx, env, mod.locals, mod.fields, "_exit");
      assumeLoopInvs(tables, ctx, env, s.body);
      if (s.test !== undefined) {
        const condExit = lowerExpr(tables, ctx, env, s.test, false);
        if (condExit !== undefined) ctx.pathConds.push(`(not ${condExit})`);
      }
      return false;
    }
    default:
      noteUnsupported(ctx, `statement '${s.kind}'`);
      return false;
  }
}

function pushWarning(tables: Mut<Tables>, w: CompileError): void {
  if (tables.editionWarnings === undefined) tables.editionWarnings = [w];
  else tables.editionWarnings.push(w);
}

// Verifies all contracted functions, methods, and constructors in `compiled`.
/** @throws {CompileError} */
export function verifyContracts(
  tables: Mut<Tables>,
  compiled: Ref<InstanceId[]>,
): void {
  let contracted: InstanceId[] = [];
  for (const id of compiled) {
    const inst = tables.arenas.instanceOf(id);
    const body = bodyOf(tables.arenas, inst);
    if (body.contracts !== undefined && body.contracts!.length > 0) {
      contracted.push(id);
    }
  }
  if (contracted.length === 0) return;

  let allVcs: SmtVc[] = [];
  let nextVcId: usize = 0;
  let unsupportedByInst = new Map<InstanceId, string>();
  let vcCountByInst = new Map<InstanceId, usize>();
  let fnNames = new Map<InstanceId, string>();
  let fnSpans = new Map<InstanceId, Span>();

  for (const id of contracted) {
    const inst = tables.arenas.instanceOf(id);
    const body = bodyOf(tables.arenas, inst);
    const fnName = bodyWritten(body);
    fnNames.set(id, fnName);
    fnSpans.set(id, { start: body.start, end: body.end });

    let env: SymEnv = {
      locals: new Map<LocalId, string>(),
      fields: new Map<string, string>(),
      arrayLens: new Map<string, string>(),
    };
    const isCtor = body.self?.constructor === true;
    const isMethod = body.self !== undefined && !isCtor;
    let ctx: LowerCtx = {
      instance: id,
      fnName,
      decls: [],
      declared: new Set<string>(),
      trackedVars: [],
      globalDefs: [],
      pathConds: [],
      oldEnv: cloneEnv(env),
      resultSmt: undefined,
      vcs: [],
      nextVcId,
      nextSym: 0,
      logic: "QF_LIA",
      unsupported: undefined,
      isCtor,
      isMethod,
    };

    // Declare symbolic parameters with type ranges.
    let pi: usize = 0;
    for (const p of body.params) {
      const local = inst.locals.get(p);
      if (local === undefined) {
        pi++;
        continue;
      }
      const pType = tables.arenas.localOf(local).type;
      const pName =
        p.pattern.kind === "ident" ? p.pattern.name : `arg${pi}`;
      const sort = smtSortOf(tables, pType);
      if (sort === undefined) {
        noteUnsupported(ctx, `parameter '${pName}' of non-SMT type`);
        pi++;
        continue;
      }
      const sym = freshSym(ctx, pName, sort);
      ctx.trackedVars.push([pName, sym]);
      const r = intRange(tables.typing.unfold(pType));
      if (r !== undefined)
        ctx.pathConds.push(rangeConstraint(sym, r[0], r[1]));
      if (sort.startsWith("(Array ")) {
        ctx.logic = strongestLogic(ctx.logic, "ALL");
        const lenSym = freshSym(ctx, `${pName}_len`, "Int");
        ctx.pathConds.push(`(>= ${lenSym} 0)`);
        env.arrayLens.set(sym, lenSym);
      }
      env.locals.set(local, sym);
      pi++;
    }

    // Assume `@requires(...)` clauses (and class `@invariant(...)` on non-constructor methods).
    const cCount = body.contracts!.length;
    for (let ci: usize = 0; ci < cCount; ci++) {
      const clKind = body.contracts![ci]!.kind;
      if (clKind === "requires" || (clKind === "invariant" && isMethod)) {
        const cond = lowerExpr(
          tables,
          ctx,
          env,
          body.contracts![ci]!.expr,
          false,
        );
        if (cond !== undefined) ctx.pathConds.push(cond);
      }
    }

    // Pre-declare any `this.<field>` referenced in `@ensures` or `@invariant` so `old(this.x)`
    // aliases the exact initial field symbol before the body executes.
    for (let ci: usize = 0; ci < cCount; ci++) {
      walk({ of: "expr", node: body.contracts![ci]!.expr }, (n) => {
        if (n.of === "expr" && n.node.kind === "member") {
          const fk = fieldKeyOf(n.node);
          if (fk !== undefined && !env.fields.has(fk)) {
            const ftRaw = exprType(tables, id, n.node);
            if (ftRaw !== undefined) {
              const ft = tables.typing.unfold(ftRaw);
              const fSort = smtSortOf(tables, ft);
              if (fSort !== undefined) {
                const fSym = freshSym(ctx, fk, fSort);
                ctx.trackedVars.push([fk, fSym]);
                const fr = intRange(ft);
                if (fr !== undefined)
                  ctx.pathConds.push(rangeConstraint(fSym, fr[0], fr[1]));
                env.fields.set(fk, fSym);
              }
            }
          }
        }
      });
    }

    // Snapshot pre-state for `old(...)` in `@ensures(...)`.
    ctx.oldEnv = cloneEnv(env);

    // Lower function body statements.
    const stmts = statementsOf(tables.arenas, inst);
    const returned = lowerStmts(tables, ctx, env, stmts, false);
    if (!returned) {
      emitExitPostconditions(tables, ctx, env, undefined);
    }

    nextVcId = ctx.nextVcId;
    if (ctx.unsupported !== undefined) {
      unsupportedByInst.set(id, ctx.unsupported!);
    }
    vcCountByInst.set(id, ctx.vcs.length);
    for (const vc of ctx.vcs) allVcs.push(vc.clone());
  }

  for (const [id, reason] of unsupportedByInst) {
    const sp = fnSpans.get(id)!;
    pushWarning(
      tables,
      catalogued(
        "W0001",
        "contract.unsupported",
        [fnNames.get(id)!, reason],
        sp.start,
        sp.end,
      ),
    );
  }

  if (allVcs.length === 0) return;

  const script = buildSmtScript(allVcs);
  const res = runZ3Batch(script, 10);
  if (res.status === "missing") {
    for (const id of contracted) {
      const sp = fnSpans.get(id)!;
      pushWarning(
        tables,
        catalogued(
          "W0001",
          "contract.solverMissing",
          [fnNames.get(id)!],
          sp.start,
          sp.end,
        ),
      );
    }
    return;
  }
  if (res.status === "error" || res.verdicts.length !== allVcs.length) {
    const detail =
      res.status === "error"
        ? res.detail
        : `expected ${allVcs.length} solver verdicts, got ${res.verdicts.length}`;
    for (const id of contracted) {
      const sp = fnSpans.get(id)!;
      pushWarning(
        tables,
        catalogued(
          "W0001",
          "contract.unproved",
          ["contract", fnNames.get(id)!, detail],
          sp.start,
          sp.end,
        ),
      );
    }
    return;
  }

  let unprovedInsts = new Set<InstanceId>();
  let firstErr: CompileError | undefined = undefined;

  let i: usize = 0;
  for (const vc of allVcs) {
    const verdict = i < res.verdicts.length ? res.verdicts[i]! : "unknown";
    i++;
    if (verdict === "unsat") continue;
    unprovedInsts.add(vc.instance);
    if (verdict === "sat") {
      const modelRes = runZ3Batch(buildSingleModelScript(vc), 5);
      const model =
        modelRes.status === "ok"
          ? parseSmtModel(modelRes.raw)
          : new Map<string, string>();
      const cex = formatCounterexample(model, vc.trackedVars);
      let err: CompileError;
      if (vc.kind === "overflow") {
        err =
          cex !== ""
            ? catalogued(
                "E0612",
                "contract.overflowRefutedWithModel",
                [vc.label, vc.fnName, cex],
                vc.start,
                vc.end,
              )
            : catalogued(
                "E0612",
                "contract.overflowRefuted",
                [vc.label, vc.fnName],
                vc.start,
                vc.end,
              );
      } else if (vc.kind === "divzero") {
        err =
          cex !== ""
            ? catalogued(
                "E0612",
                "contract.divZeroRefutedWithModel",
                [vc.fnName, cex],
                vc.start,
                vc.end,
              )
            : catalogued(
                "E0612",
                "contract.divZeroRefuted",
                [vc.fnName],
                vc.start,
                vc.end,
              );
      } else if (vc.kind === "bounds") {
        err =
          cex !== ""
            ? catalogued(
                "E0612",
                "contract.boundsRefutedWithModel",
                [vc.fnName, cex],
                vc.start,
                vc.end,
              )
            : catalogued(
                "E0612",
                "contract.boundsRefuted",
                [vc.fnName],
                vc.start,
                vc.end,
              );
      } else {
        err =
          cex !== ""
            ? catalogued(
                "E0612",
                "contract.refutedWithModel",
                [vc.label, vc.fnName, cex],
                vc.start,
                vc.end,
              )
            : catalogued(
                "E0612",
                "contract.refuted",
                [vc.label, vc.fnName],
                vc.start,
                vc.end,
              );
      }
      if (firstErr === undefined || err.start < firstErr!.start) firstErr = err;
    } else {
      pushWarning(
        tables,
        catalogued(
          "W0001",
          "contract.unproved",
          [vc.label, vc.fnName, verdict],
          vc.start,
          vc.end,
        ),
      );
    }
  }

  if (firstErr !== undefined) throw firstErr!;

  for (const id of contracted) {
    if (
      (vcCountByInst.get(id) ?? 0) > 0 &&
      !unprovedInsts.has(id) &&
      !unsupportedByInst.has(id)
    ) {
      tables.verifiedContracts.add(id);
    }
  }
}
