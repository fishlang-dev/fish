import {
  bodyOf,
  statementsOf,
  type InstanceId,
  type LocalId,
} from "./arenas.fsh";
import type { Tables } from "./compilation.fsh";
import { bodyWritten } from "./context.fsh";
import { catalogued, type CompileError } from "./diag.fsh";
import type { Expr, ObjectProp, Pattern, Span, Stmt } from "./parser.fsh";
import { stdModuleAt } from "./program.fsh";
import { STD_BASE } from "./std.fsh";
import { isInteger, undigested, type Type } from "./typing.fsh";

// Constant-time static analysis for `@constantTime` functions and methods.
//
// Inside a `@constantTime` body:
// - Every parameter (and `this` for methods) starts secret-tainted, as does `Secret.expose()`.
// - Compile-time literals, `.length` on arrays/strings/fixed arrays, and `declassify(x)` are public.
// - Taint propagates through arithmetic, bitwise ops, loads, assignments, and calls to other
//   `@constantTime` functions or constant-time primitives (`ctSelect`, `ctBarrier`, `blackBox`,
//   crypto/bit/SIMD intrinsics, wrapping integer methods).
// - Refuses:
//   1. Branches on secret conditions (`if`, `?:`, `while`, `do...while`, `for`, `switch`, `match`,
//      short-circuit `&&`, `||`, `??`).
//   2. Memory indexing with a secret offset (`arr[idx]` reads/writes, SIMD load/store offsets).
//   3. Variable-time division/modulo (`/`, `%`, `/=`, `%=`) on a secret operand.
//   4. Passing a secret value to a function/method not marked `@constantTime`.

type CtState = {
  id: InstanceId;
  name: string;
  secrets: Set<LocalId>;
  changed: boolean;
  checking: boolean;
  refusal: CompileError | undefined;
};

// Constant-time std:crypto_intrinsics functions that accept secret operands safely.
const CT_CRYPTO_OPS = new Set([
  "aesEnc",
  "aesEncLast",
  "aesDec",
  "aesDecLast",
  "aesImc",
  "clmul64",
  "sha256Hash",
  "sha256Hash2",
  "sha256Schedule0",
  "sha256Schedule1",
  "ctSelect",
  "ctBarrier",
  "declassify",
]);

// Constant-time integer methods that never branch or execute in variable time.
const CT_INT_METHODS = new Set([
  "wrappingAdd",
  "wrappingSub",
  "wrappingMul",
  "wrappingNeg",
  "wrappingShl",
  "wrappingShr",
  "clz",
  "ctz",
  "popcount",
  "bswap",
  "rotl",
  "rotr",
  "countOnes",
  "leadingZeros",
  "trailingZeros",
  "rotateLeft",
  "rotateRight",
  "swapBytes",
]);

// Checks every compiled `@constantTime` instance, throwing at the first violation.
/** @throws {CompileError} */
export function checkConstantTime(
  tables: Ref<Tables>,
  compiled: Ref<InstanceId[]>,
): void {
  let first: CompileError | undefined = undefined;
  for (const id of compiled) {
    const inst = tables.arenas.instanceOf(id);
    const body = bodyOf(tables.arenas, inst);
    if (body.constantTime !== true) continue;
    const err = checkInstance(tables, id);
    if (err !== undefined && (first === undefined || err.start < first!.start))
      first = err;
  }
  if (first !== undefined) throw first!;
}

function checkInstance(
  tables: Ref<Tables>,
  id: InstanceId,
): CompileError | undefined {
  const inst = tables.arenas.instanceOf(id);
  const body = bodyOf(tables.arenas, inst);
  let st: CtState = {
    id,
    name: bodyWritten(body),
    secrets: new Set<LocalId>(),
    changed: false,
    checking: false,
    refusal: undefined,
  };
  for (const param of body.params) {
    const local = inst.locals.get(param);
    if (local !== undefined) st.secrets.add(local);
    taintPattern(tables, st, param.pattern, true);
  }
  if (inst.captures !== undefined) {
    for (const alias of inst.captures.keys()) st.secrets.add(alias);
  }
  const stmts = statementsOf(tables.arenas, inst);
  // Propagate secret taint across loops and locals to a fixpoint first.
  let rounds: usize = 0;
  do {
    st.changed = false;
    checkStmts(tables, st, stmts);
    rounds++;
  } while (st.changed && rounds < 64);
  // Now enforce constant-time rules with the settled secret set.
  st.checking = true;
  checkStmts(tables, st, stmts);
  return st.refusal;
}

function refuse(
  st: Mut<CtState>,
  at: Span,
  key: string,
  extra: string[] = [],
): void {
  if (!st.checking) return;
  if (st.refusal !== undefined && st.refusal!.start <= at.start) return;
  st.refusal = catalogued("E0610", key, [st.name, ...extra], at.start, at.end);
}

function taintLocal(st: Mut<CtState>, local: LocalId): void {
  if (!st.secrets.has(local)) {
    st.secrets.add(local);
    st.changed = true;
  }
}

function checkStmts(
  tables: Ref<Tables>,
  st: Mut<CtState>,
  list: Ref<Stmt[]>,
): void {
  for (const s of list) checkStmt(tables, st, s);
}

function checkStmt(tables: Ref<Tables>, st: Mut<CtState>, s: Ref<Stmt>): void {
  const inst = tables.arenas.instanceOf(st.id);
  switch (s.kind) {
    case "expr":
      checkExpr(tables, st, s.expr);
      return;
    case "let": {
      let anySecret = false;
      for (const d of s.declarations) {
        const sec =
          d.init !== undefined ? checkExpr(tables, st, d.init) : false;
        if (sec) anySecret = true;
        taintPattern(tables, st, d.target, sec);
      }
      if (anySecret) {
        const local = inst.locals.get(s);
        if (local !== undefined) taintLocal(st, local);
      }
      return;
    }
    case "return":
      if (s.value !== undefined) checkExpr(tables, st, s.value);
      return;
    case "throw":
      checkExpr(tables, st, s.value);
      return;
    case "if": {
      if (checkExpr(tables, st, s.cond))
        refuse(st, { start: s.cond.start, end: s.cond.end }, "ct.branch");
      checkStmts(tables, st, s.then);
      if (s.else !== undefined) checkStmts(tables, st, s.else);
      return;
    }
    case "while":
    case "doWhile": {
      if (checkExpr(tables, st, s.cond))
        refuse(st, { start: s.cond.start, end: s.cond.end }, "ct.loop");
      checkStmts(tables, st, s.body);
      return;
    }
    case "for": {
      if (s.init !== undefined) checkStmt(tables, st, s.init);
      if (s.test !== undefined && checkExpr(tables, st, s.test))
        refuse(st, { start: s.test.start, end: s.test.end }, "ct.loop");
      if (s.update !== undefined) checkExpr(tables, st, s.update);
      checkStmts(tables, st, s.body);
      return;
    }
    case "forOf":
    case "forIn": {
      const sec = checkExpr(tables, st, s.right);
      if (sec) {
        if (s.left.kind === "let") {
          const local = inst.locals.get(s.left);
          if (local !== undefined) taintLocal(st, local);
          for (const d of s.left.declarations)
            taintPattern(tables, st, d.target, true);
        } else {
          const local = inst.locals.getById(s.left.id);
          if (local !== undefined) taintLocal(st, local);
          taintPattern(tables, st, s.left as Pattern, true);
        }
      }
      checkStmts(tables, st, s.body);
      return;
    }
    case "switch": {
      if (checkExpr(tables, st, s.discriminant))
        refuse(
          st,
          { start: s.discriminant.start, end: s.discriminant.end },
          "ct.switch",
        );
      for (const c of s.cases) {
        if (c.test !== undefined && checkExpr(tables, st, c.test))
          refuse(st, { start: c.test.start, end: c.test.end }, "ct.switch");
        checkStmts(tables, st, c.body);
      }
      return;
    }
    case "labeled":
      checkStmt(tables, st, s.body);
      return;
    case "try":
      checkStmts(tables, st, s.block);
      if (s.handler !== undefined) checkStmts(tables, st, s.handler);
      if (s.finalizer !== undefined) checkStmts(tables, st, s.finalizer);
      return;
    case "block":
    case "unsafe":
    case "comptime":
      checkStmts(tables, st, s.body);
      return;
    default:
      return;
  }
}

function taintPattern(
  tables: Ref<Tables>,
  st: Mut<CtState>,
  p: Ref<Pattern>,
  secret: boolean,
): void {
  const inst = tables.arenas.instanceOf(st.id);
  switch (p.kind) {
    case "ident": {
      if (secret) {
        const local = inst.locals.getById(p.id);
        if (local !== undefined) taintLocal(st, local);
      }
      return;
    }
    case "array": {
      for (const item of p.elements) {
        if (item !== undefined) taintPattern(tables, st, item, secret);
      }
      if (p.rest !== undefined) taintPattern(tables, st, p.rest, secret);
      return;
    }
    case "object": {
      for (const prop of p.props) taintPattern(tables, st, prop.value, secret);
      if (p.rest !== undefined) taintPattern(tables, st, p.rest, secret);
      return;
    }
    case "default": {
      const defSec = checkExpr(tables, st, p.value);
      taintPattern(tables, st, p.target, secret || defSec);
      return;
    }
    default:
      return;
  }
}

function taintTarget(
  tables: Ref<Tables>,
  st: Mut<CtState>,
  target: Ref<Expr>,
  secret: boolean,
): void {
  const inst = tables.arenas.instanceOf(st.id);
  if (target.kind === "ident") {
    if (secret) {
      const local = inst.locals.get(target);
      if (local !== undefined) taintLocal(st, local);
    }
    return;
  }
  if (target.kind === "index") {
    if (checkExpr(tables, st, target.index))
      refuse(st, { start: target.index.start, end: target.index.end }, "ct.index");
    taintTarget(tables, st, target.object, secret);
    return;
  }
  if (target.kind === "member") {
    taintTarget(tables, st, target.object, secret);
    return;
  }
  if (target.kind === "nonNull" || target.kind === "as") {
    taintTarget(tables, st, target.expr, secret);
    return;
  }
}

function checkProp(
  tables: Ref<Tables>,
  st: Mut<CtState>,
  p: Ref<ObjectProp>,
): boolean {
  switch (p.kind) {
    case "property": {
      const k =
        typeof p.key !== "string" ? checkExpr(tables, st, p.key) : false;
      const v = checkExpr(tables, st, p.value);
      return k || v;
    }
    case "spread":
      return checkExpr(tables, st, p.value);
    default:
      return false;
  }
}

function checkExpr(
  tables: Ref<Tables>,
  st: Mut<CtState>,
  e: Ref<Expr>,
): boolean {
  const inst = tables.arenas.instanceOf(st.id);
  switch (e.kind) {
    case "int":
    case "float":
    case "bigint":
    case "string":
    case "bool":
    case "null":
      return false;
    case "this":
      return true;
    case "ident": {
      const local = inst.locals.get(e);
      return local !== undefined && st.secrets.has(local);
    }
    case "template": {
      let sec = false;
      for (const x of e.exprs) if (checkExpr(tables, st, x)) sec = true;
      return sec;
    }
    case "spread":
      return checkExpr(tables, st, e.value);
    case "array": {
      let sec = false;
      for (const x of e.elements)
        if (x !== undefined && checkExpr(tables, st, x)) sec = true;
      return sec;
    }
    case "object": {
      let sec = false;
      for (const p of e.props) if (checkProp(tables, st, p)) sec = true;
      return sec;
    }
    case "member": {
      const objSec = checkExpr(tables, st, e.object);
      // Array, fixed-array, and string lengths are public structural metadata.
      if (e.name === "length" && hasPublicLength(tables, inst.types.get(e.object)))
        return false;
      return objSec;
    }
    case "index": {
      const objSec = checkExpr(tables, st, e.object);
      const idxSec = checkExpr(tables, st, e.index);
      if (idxSec)
        refuse(st, { start: e.index.start, end: e.index.end }, "ct.index");
      return objSec || idxSec;
    }
    case "unary":
    case "update":
      return checkExpr(tables, st, e.operand);
    case "binary": {
      const leftSec = checkExpr(tables, st, e.left);
      const rightSec = checkExpr(tables, st, e.right);
      if (
        (e.op === "&&" || e.op === "||" || e.op === "??") &&
        leftSec
      )
        refuse(
          st,
          { start: e.start, end: e.end },
          "ct.shortCircuit",
          [e.op],
        );
      if ((e.op === "/" || e.op === "%") && (leftSec || rightSec))
        refuse(st, { start: e.start, end: e.end }, "ct.division", [e.op]);
      return leftSec || rightSec;
    }
    case "conditional": {
      const condSec = checkExpr(tables, st, e.cond);
      if (condSec)
        refuse(st, { start: e.cond.start, end: e.cond.end }, "ct.ternary");
      const thenSec = checkExpr(tables, st, e.then);
      const elseSec = checkExpr(tables, st, e.else);
      return condSec || thenSec || elseSec;
    }
    case "assign": {
      const valSec = checkExpr(tables, st, e.value);
      const tgtSec = e.op === "=" ? false : checkExpr(tables, st, e.target);
      if ((e.op === "/=" || e.op === "%=") && (valSec || tgtSec))
        refuse(st, { start: e.start, end: e.end }, "ct.division", [e.op]);
      const combined = valSec || tgtSec;
      taintTarget(tables, st, e.target, combined);
      return combined;
    }
    case "destructure": {
      const valSec = checkExpr(tables, st, e.value);
      taintPattern(tables, st, e.pattern, valSec);
      return valSec;
    }
    case "match": {
      const subSec = checkExpr(tables, st, e.subject);
      if (subSec)
        refuse(
          st,
          { start: e.subject.start, end: e.subject.end },
          "ct.match",
        );
      let sec = subSec;
      for (const arm of e.arms) {
        taintPattern(tables, st, arm.pattern, subSec);
        if (arm.guard !== undefined && checkExpr(tables, st, arm.guard))
          refuse(
            st,
            { start: arm.guard.start, end: arm.guard.end },
            "ct.branch",
          );
        if (arm.body.kind === "block") checkStmt(tables, st, arm.body);
        else if (checkExpr(tables, st, arm.body)) sec = true;
      }
      return sec;
    }
    case "instantiation":
    case "nonNull":
    case "unsafe":
    case "as":
    case "satisfies":
    case "assertion":
    case "matches":
      return checkExpr(tables, st, e.expr);
    case "matchesPattern": {
      const sec = checkExpr(tables, st, e.expr);
      taintPattern(tables, st, e.pattern, sec);
      return sec;
    }
    case "pipe": {
      const a = checkExpr(tables, st, e.value);
      const b = checkExpr(tables, st, e.body);
      return a || b;
    }
    case "sequence": {
      let sec = false;
      for (const x of e.exprs) sec = checkExpr(tables, st, x);
      return sec;
    }
    case "arrow":
    case "function": {
      const c = closureAt(tables, st.id, e);
      if (c === undefined) return false;
      const cInst = tables.arenas.instanceOf(c);
      const cBody = bodyOf(tables.arenas, cInst);
      let capturesSecret = false;
      if (cInst.captures !== undefined) {
        for (const from of cInst.captures.values()) {
          if (from === "this") {
            if (bodyOf(tables.arenas, inst).self !== undefined)
              capturesSecret = true;
          } else if (st.secrets.has(from)) {
            capturesSecret = true;
          }
        }
      }
      if (capturesSecret && cBody.constantTime !== true)
        refuse(st, { start: e.start, end: e.end }, "ct.closure");
      return capturesSecret;
    }
    case "call":
      return checkCall(tables, st, e);
    case "new": {
      let anySecret = false;
      if (e.args !== undefined) {
        for (const a of e.args) if (checkExpr(tables, st, a)) anySecret = true;
      }
      const ctor = inst.calls.get(e);
      if (ctor !== undefined && anySecret) {
        const b = bodyOf(tables.arenas, tables.arenas.instanceOf(ctor));
        const mod = stdModuleAt(tables.files, b.start);
        if (b.constantTime !== true && mod !== "std:secret")
          refuse(st, { start: e.start, end: e.end }, "ct.call", [
            bodyWritten(b),
          ]);
      }
      return anySecret;
    }
    default:
      return false;
  }
}

function checkCall(
  tables: Ref<Tables>,
  st: Mut<CtState>,
  e: Ref<Extract<Expr, { kind: "call" }>>,
): boolean {
  const inst = tables.arenas.instanceOf(st.id);
  const receiverSec =
    e.callee.kind === "member"
      ? checkExpr(tables, st, e.callee.object)
      : checkExpr(tables, st, e.callee);
  let argSecs: boolean[] = [];
  let anyArgSec = false;
  for (const a of e.args) {
    const s = checkExpr(tables, st, a);
    argSecs.push(s);
    if (s) anyArgSec = true;
  }
  const anySecret = receiverSec || anyArgSec;

  // Built-in bit intrinsics and SIMD vector operations are constant-time.
  if (tables.bitCalls.has(e) || tables.simdCalls.has(e)) return anySecret;

  // Integer wrapping/bit methods (e.g., x.wrappingAdd(y), x.rotl(3)) are constant-time.
  if (
    e.callee.kind === "member" &&
    CT_INT_METHODS.has(e.callee.name) &&
    inst.calls.get(e) === undefined
  )
    return anySecret;

  const callee = inst.calls.get(e);
  if (callee === undefined) {
    if (anySecret)
      refuse(st, { start: e.start, end: e.end }, "ct.call", ["this call"]);
    return anySecret;
  }
  const calleeInst = tables.arenas.instanceOf(callee);
  const b = bodyOf(tables.arenas, calleeInst);
  const mod = stdModuleAt(tables.files, b.start);
  const cleanName = undigested(calleeInst.symbol).replace(/-fsh\d+/g, "");

  // std:crypto_intrinsics primitives.
  if (mod === "std:crypto_intrinsics") {
    const fnName = b.name.replace(/-fsh\d+$/, "");
    if (fnName === "declassify") return false;
    if (fnName === "ctSelect") {
      if (argSecs.length > 0 && argSecs[0]!) {
        const retType = inst.types.get(e);
        if (retType === undefined || !isBranchlessCtSelectType(tables, retType))
          refuse(st, { start: e.start, end: e.end }, "ct.selectType", [
            retType !== undefined ? tables.typing.show(retType) : "this type",
          ]);
      }
      return anySecret;
    }
    if (CT_CRYPTO_OPS.has(fnName)) return anySecret;
  }

  // std:secret's Secret.expose() always yields a secret.
  if (mod === "std:secret" && b.name.endsWith(".expose")) return true;

  // std's blackBox() is an optimization barrier; preserves taint.
  if (b.start >= STD_BASE && cleanName === "blackBox") return anySecret;

  // SIMD load/store helpers: constant-time as long as the array index is public.
  if (b.start >= STD_BASE && b.name.startsWith("__simd_")) {
    if (b.name.endsWith("_load")) {
      if (argSecs.length >= 2 && argSecs[1]!)
        refuse(
          st,
          { start: e.args[1]!.start, end: e.args[1]!.end },
          "ct.index",
        );
      return anySecret;
    }
    if (b.name.endsWith("_store")) {
      if (argSecs.length >= 3 && argSecs[2]!)
        refuse(
          st,
          { start: e.args[2]!.start, end: e.args[2]!.end },
          "ct.index",
        );
      if (e.args.length >= 2 && argSecs[0]!)
        taintTarget(tables, st, e.args[1]!, true);
      return anySecret;
    }
  }

  // Another `@constantTime` function or method is safe to call with secrets.
  // Propagate taint into any `Mut<T>` out-parameters or mutable receiver.
  if (b.constantTime === true) {
    if (anySecret) {
      if (
        b.self !== undefined &&
        b.self.mutable === true &&
        e.callee.kind === "member"
      )
        taintTarget(tables, st, e.callee.object, true);
      const count: usize =
        b.params.length < e.args.length ? b.params.length : e.args.length;
      for (let k: usize = 0; k < count; k++) {
        const paramLocal = calleeInst.locals.get(b.params[k]!);
        if (paramLocal === undefined) continue;
        const pType = tables.arenas.localOf(paramLocal).type;
        if (typeof pType !== "string") {
          const rec = tables.typing.rec(pType);
          if (rec.kind === "ref" && rec.mutable)
            taintTarget(tables, st, e.args[k]!, true);
        }
      }
    }
    return anySecret;
  }

  if (anySecret)
    refuse(st, { start: e.start, end: e.end }, "ct.call", [bodyWritten(b)]);
  return anySecret;
}

// Whether `t` has a branchless lowering for `ctSelect`: booleans, integers (including i128/u128),
// and integer SIMD vectors.
function isBranchlessCtSelectType(tables: Ref<Tables>, t: Type): boolean {
  if (t === "boolean" || isInteger(t)) return true;
  const simd = tables.typing.simd(t);
  return simd !== undefined && isInteger(simd.element);
}

// Whether `.length` on `t` is structural array/fixed-array/string length (public metadata).
function hasPublicLength(tables: Ref<Tables>, t: Type | undefined): boolean {
  if (t === undefined) return false;
  let cur = t;
  if (typeof cur !== "string") {
    const r = tables.typing.rec(cur);
    if (r.kind === "ref") cur = r.to;
  }
  if (cur === "string") return true;
  if (typeof cur === "string") return false;
  const rec = tables.typing.rec(cur);
  return rec.kind === "array" || rec.kind === "fixed";
}

// The closure instance written at `e` inside `id`, when it is one.
function closureAt(
  tables: Ref<Tables>,
  id: InstanceId,
  e: Ref<Expr>,
): InstanceId | undefined {
  if (e.kind !== "arrow" && e.kind !== "function") return undefined;
  const inner = tables.arenas.instanceOf(id).inner === undefined ? undefined : tables.arenas.instanceOf(id).inner.clone();
  if (inner === undefined) return undefined;
  for (const c of inner) {
    const x = tables.arenas.instanceOf(c);
    const b = bodyOf(tables.arenas, x);
    if (
      x.retired !== true &&
      b.closure !== undefined &&
      b.closure.parent === id &&
      b.start === e.start
    )
      return c;
  }
  return undefined;
}
