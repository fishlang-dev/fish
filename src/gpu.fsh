// GPU kernel validation (`@kernel`) and LLVM IR code generation for NVPTX (`nvptx64-nvidia-cuda`)
// and SPIR-V (`spirv64-unknown-unknown`), plus optional PTX and SPIR-V compilation via `llc`.
import { spawnSync } from "std:child_process";
import {
  existsSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import {
  bodyOf,
  statementsOf,
  type Body,
  type InstanceId,
  type LocalId,
} from "./arenas.fsh";
import type { Checked } from "./check.fsh";
import type { Tables } from "./compilation.fsh";
import { bodyWritten } from "./context.fsh";
import { catalogued, type CompileError } from "./diag.fsh";
import type { Expr, Span, Stmt } from "./parser.fsh";
import { stdModuleAt } from "./program.fsh";
import { STD_BASE } from "./std.fsh";
import { isFloat, isInteger, type Type } from "./typing.fsh";

export type GpuTarget = "ptx" | "spirv";

export type GpuOptions = {
  target: GpuTarget;
  sm?: string;
};

export type GpuOutput = {
  target: GpuTarget;
  ir: string;
  kernels: string[];
  warnings: CompileError[];
};

export type GpuToolResult = {
  ok: boolean;
  output: string;
  tool: string;
  error: string;
};

const GPU_INTRINSICS = new Set<string>([
  "threadIdxX",
  "threadIdxY",
  "threadIdxZ",
  "blockIdxX",
  "blockIdxY",
  "blockIdxZ",
  "blockDimX",
  "blockDimY",
  "blockDimZ",
  "gridDimX",
  "gridDimY",
  "gridDimZ",
  "globalIdX",
  "globalIdY",
  "globalIdZ",
  "barrier",
]);

const GPU_BUFFER_METHODS = new Set<string>(["get", "set", "len"]);

const GPU_MATH_UNARY_FLOAT = new Set<string>([
  "sqrt",
  "floor",
  "ceil",
  "sin",
  "cos",
  "exp",
  "log",
]);

const GPU_BINARY_OPS = new Set<string>([
  "+",
  "-",
  "*",
  "/",
  "%",
  "&",
  "|",
  "^",
  "<<",
  ">>",
  ">>>",
  "&&",
  "||",
  "===",
  "!==",
  "==",
  "!=",
  "<",
  "<=",
  ">",
  ">=",
]);

const GPU_ASSIGN_OPS = new Set<string>([
  "=",
  "+=",
  "-=",
  "*=",
  "/=",
  "%=",
  "&=",
  "|=",
  "^=",
  "<<=",
  ">>=",
  ">>>=",
]);

const GPU_UNARY_OPS = new Set<string>(["+", "-", "!", "~"]);

function bareName(name: string): string {
  const dash = name.indexOf("-fsh");
  return dash >= 0 ? name.slice(0, dash as i64) : name;
}

function gpuIntrinsicName(
  tables: Ref<Tables>,
  body: Ref<Body>,
): string | undefined {
  if (body.owner !== undefined || body.closure !== undefined) return undefined;
  if (stdModuleAt(tables.files, body.start) !== "std:gpu") return undefined;
  const bare = bareName(body.name);
  return GPU_INTRINSICS.has(bare) ? bare : undefined;
}

function bareType(tables: Ref<Tables>, t: Type): Type {
  if (typeof t === "string") return t;
  const r = tables.typing.recRef(t);
  if (r.kind === "ref") return bareType(tables, r.to);
  if (r.kind === "brand") return bareType(tables, r.base);
  if (r.kind === "recursive") return bareType(tables, r.of);
  return t;
}

function isGpuScalar(tables: Ref<Tables>, t: Type): boolean {
  const b = bareType(tables, t);
  if (typeof b === "string") {
    return isInteger(b) || isFloat(b) || b === "boolean";
  }
  const r = tables.typing.recRef(b);
  if (r.kind === "literal") {
    return typeof r.value === "number" || typeof r.value === "boolean";
  }
  return false;
}

function isGpuFloat(tables: Ref<Tables>, t: Type): boolean {
  const b = bareType(tables, t);
  return b === "f32" || b === "f64";
}

function gpuBufferElement(tables: Ref<Tables>, t: Type): Type | undefined {
  const b = bareType(tables, t);
  if (typeof b === "string") return undefined;
  const r = tables.typing.recRef(b);
  if (r.kind !== "class" || r.generic === undefined) return undefined;
  const gname = bareName(r.generic!.name);
  if (gname !== "GpuBuffer" || r.generic!.args.length !== 1) return undefined;
  return r.generic!.args[0]!;
}

function isGpuParamType(tables: Ref<Tables>, t: Type): boolean {
  if (isGpuScalar(tables, t)) return true;
  const elem = gpuBufferElement(tables, t);
  if (elem !== undefined && isGpuScalar(tables, elem!)) return true;
  return false;
}

// Local variables inside `@kernel` functions must be GPU-safe scalars (no local buffer aliases).
function isGpuLocalType(tables: Ref<Tables>, t: Type): boolean {
  if (isGpuScalar(tables, t)) return true;
  const b = bareType(tables, t);
  return b === "void";
}

function isSignedScalar(t: Type): boolean {
  return (
    t === "i8" ||
    t === "i16" ||
    t === "i32" ||
    t === "i64" ||
    t === "isize"
  );
}

function scalarBitWidth(t: Type): i64 {
  switch (t) {
    case "boolean":
      return 1;
    case "i8":
    case "u8":
      return 8;
    case "i16":
    case "u16":
      return 16;
    case "i32":
    case "u32":
    case "f32":
      return 32;
    case "i64":
    case "u64":
    case "isize":
    case "usize":
    case "f64":
      return 64;
    default:
      return 64;
  }
}

function commonCompareType(tables: Ref<Tables>, aRaw: Type, bRaw: Type): Type {
  const a = bareType(tables, aRaw);
  const b = bareType(tables, bRaw);
  if (a === "f64" || b === "f64") return "f64";
  if (a === "f32" || b === "f32") return "f32";
  if (a === "boolean" && b === "boolean") return "boolean";
  const aw = scalarBitWidth(a);
  const bw = scalarBitWidth(b);
  const aSigned = isSignedScalar(a);
  const bSigned = isSignedScalar(b);
  if (aSigned === bSigned) {
    return aw >= bw ? a : b;
  }
  const w = aw >= bw ? aw : bw;
  if (w >= 64) return "i64";
  if (w >= 32) return "i64";
  return "i32";
}

function llvmScalarType(tables: Ref<Tables>, t: Type): string {
  const b = bareType(tables, t);
  if (typeof b === "string") {
    switch (b) {
      case "void":
        return "void";
      case "boolean":
        return "i1";
      case "i8":
      case "u8":
        return "i8";
      case "i16":
      case "u16":
        return "i16";
      case "i32":
      case "u32":
        return "i32";
      case "i64":
      case "u64":
      case "isize":
      case "usize":
        return "i64";
      case "f32":
        return "float";
      case "f64":
        return "double";
      default:
        return "i64";
    }
  }
  const r = tables.typing.recRef(b);
  if (r.kind === "literal") {
    if (typeof r.value === "boolean") return "i1";
    return "i64";
  }
  return "i64";
}

function llvmZero(ty: string): string {
  if (ty === "float") return "0.0";
  if (ty === "double") return "0.0";
  if (ty === "i1") return "false";
  return "0";
}

// --- Static Validation ---

type GpuCheckState = {
  kernelName: string;
  refusal: CompileError | undefined;
  activeStack: InstanceId[];
  verifiedHelpers: Set<InstanceId>;
};

function refuseGpu(
  st: Mut<GpuCheckState>,
  at: Ref<Span>,
  key: string,
  extra: string[] = [],
): void {
  if (st.refusal !== undefined && st.refusal!.start <= at.start) return;
  st.refusal = catalogued(
    "E1128",
    key,
    [st.kernelName, ...extra],
    at.start,
    at.end,
  );
}

// Validates every compiled `@kernel` instance, throwing `E1128` at the first violation.
/** @throws {CompileError} */
export function checkGpuKernels(
  tables: Ref<Tables>,
  compiled: Ref<InstanceId[]>,
): void {
  let first: CompileError | undefined = undefined;
  for (const id of compiled) {
    const inst = tables.arenas.instanceOf(id);
    const body = bodyOf(tables.arenas, inst);
    if (body.kernel !== true) continue;
    const err = checkKernelInstance(tables, id);
    if (err !== undefined && (first === undefined || err.start < first!.start))
      first = err;
  }
  if (first !== undefined) throw first!;
}

function checkKernelInstance(
  tables: Ref<Tables>,
  id: InstanceId,
): CompileError | undefined {
  const inst = tables.arenas.instanceOf(id);
  const body = bodyOf(tables.arenas, inst);
  const bodySpan: Span = { start: body.start, end: body.end };
  let st: GpuCheckState = {
    kernelName: bodyWritten(body),
    refusal: undefined,
    activeStack: [id],
    verifiedHelpers: new Set<InstanceId>(),
  };
  if (body.async === true || body.generator === true) {
    refuseGpu(st, bodySpan, "gpu.async", [
      body.async === true ? "async" : "generator",
    ]);
    return st.refusal;
  }
  if (body.throws !== undefined || inst.throws !== undefined) {
    refuseGpu(st, bodySpan, "gpu.exception", ["throws"]);
    return st.refusal;
  }
  if (body.owner !== undefined || body.closure !== undefined) {
    refuseGpu(st, bodySpan, "gpu.topLevel");
    return st.refusal;
  }
  if (inst.returns !== "void") {
    refuseGpu(st, bodySpan, "gpu.returnType", [
      tables.typing.show(inst.returns),
    ]);
    return st.refusal;
  }
  for (const param of body.params) {
    const local =
      inst.locals.getById(param.id) ?? inst.locals.getById(param.pattern.id);
    if (local === undefined) continue;
    const info = tables.arenas.localOf(local!);
    if (!isGpuParamType(tables, info.type)) {
      refuseGpu(
        st,
        { start: param.start, end: param.end },
        "gpu.paramType",
        [info.name, tables.typing.show(info.type)],
      );
      return st.refusal;
    }
  }
  const stmts = statementsOf(tables.arenas, inst);
  checkGpuStmts(tables, id, st, stmts);
  return st.refusal;
}

function checkGpuHelper(
  tables: Ref<Tables>,
  helperId: InstanceId,
  st: Mut<GpuCheckState>,
  callAt: Ref<Span>,
): void {
  if (st.activeStack.includes(helperId)) {
    const hb = bodyOf(tables.arenas, tables.arenas.instanceOf(helperId));
    refuseGpu(st, callAt, "gpu.recursion", [bodyWritten(hb)]);
    return;
  }
  if (st.verifiedHelpers.has(helperId)) return;
  const hInst = tables.arenas.instanceOf(helperId);
  const hBody = bodyOf(tables.arenas, hInst);
  if (hBody.kernel === true) {
    refuseGpu(st, callAt, "gpu.kernelCall", [bodyWritten(hBody)]);
    return;
  }
  if (hBody.foreign === true) {
    refuseGpu(st, callAt, "gpu.syscall", [bodyWritten(hBody)]);
    return;
  }
  if (hBody.async === true || hBody.generator === true) {
    refuseGpu(st, callAt, "gpu.async", [
      hBody.async === true ? "async" : "generator",
    ]);
    return;
  }
  if (hBody.throws !== undefined || hInst.throws !== undefined) {
    refuseGpu(st, callAt, "gpu.exception", ["throws"]);
    return;
  }
  if (
    hBody.start >= STD_BASE ||
    stdModuleAt(tables.files, hBody.start) !== undefined
  ) {
    refuseGpu(st, callAt, "gpu.hostCall", [bodyWritten(hBody)]);
    return;
  }
  if (hInst.returns !== "void" && !isGpuScalar(tables, hInst.returns)) {
    refuseGpu(st, callAt, "gpu.hostCall", [bodyWritten(hBody)]);
    return;
  }
  for (const param of hBody.params) {
    const local =
      hInst.locals.getById(param.id) ?? hInst.locals.getById(param.pattern.id);
    if (local === undefined) continue;
    const info = tables.arenas.localOf(local!);
    if (!isGpuParamType(tables, info.type)) {
      refuseGpu(st, callAt, "gpu.paramType", [
        info.name,
        tables.typing.show(info.type),
      ]);
      return;
    }
  }
  st.activeStack.push(helperId);
  checkGpuStmts(tables, helperId, st, statementsOf(tables.arenas, hInst));
  st.activeStack.pop();
  if (st.refusal === undefined) st.verifiedHelpers.add(helperId);
}

function checkGpuStmts(
  tables: Ref<Tables>,
  instId: InstanceId,
  st: Mut<GpuCheckState>,
  stmts: Ref<Stmt[]>,
): void {
  for (const s of stmts) {
    checkGpuStmt(tables, instId, st, s);
    if (st.refusal !== undefined) return;
  }
}

function checkGpuStmt(
  tables: Ref<Tables>,
  instId: InstanceId,
  st: Mut<GpuCheckState>,
  s: Ref<Stmt>,
): void {
  const inst = tables.arenas.instanceOf(instId);
  const at: Span = { start: s.start, end: s.end };
  switch (s.kind) {
    case "empty":
    case "break":
    case "continue":
      return;
    case "block":
      checkGpuStmts(tables, instId, st, s.body);
      return;
    case "expr":
      checkGpuExpr(tables, instId, st, s.expr);
      return;
    case "return":
      if (s.value !== undefined) checkGpuExpr(tables, instId, st, s.value);
      return;
    case "let":
      for (const d of s.declarations) {
        if (d.target.kind === "ident") {
          const local =
            inst.locals.getById(d.target.id) ??
            inst.locals.getById(d.id) ??
            (s.declarations.length === 1 ? inst.locals.getById(s.id) : undefined);
          if (local !== undefined) {
            const info = tables.arenas.localOf(local!);
            if (!isGpuLocalType(tables, info.type)) {
              const bare = bareType(tables, info.type);
              if (bare === "string") {
                refuseGpu(st, { start: d.start, end: d.end }, "gpu.string");
              } else {
                refuseGpu(
                  st,
                  { start: d.start, end: d.end },
                  "gpu.heapType",
                  [info.name, tables.typing.show(info.type)],
                );
              }
              return;
            }
          }
        } else {
          refuseGpu(st, { start: d.start, end: d.end }, "gpu.unsupported", [
            "destructuring declaration",
          ]);
          return;
        }
        if (d.init !== undefined) checkGpuExpr(tables, instId, st, d.init);
      }
      return;
    case "if":
      checkGpuExpr(tables, instId, st, s.cond);
      checkGpuStmts(tables, instId, st, s.then);
      if (s.else !== undefined) checkGpuStmts(tables, instId, st, s.else);
      return;
    case "while":
      checkGpuExpr(tables, instId, st, s.cond);
      checkGpuStmts(tables, instId, st, s.body);
      return;
    case "doWhile":
      checkGpuStmts(tables, instId, st, s.body);
      checkGpuExpr(tables, instId, st, s.cond);
      return;
    case "for":
      if (s.init !== undefined) checkGpuStmt(tables, instId, st, s.init);
      if (s.test !== undefined) checkGpuExpr(tables, instId, st, s.test);
      if (s.update !== undefined) checkGpuExpr(tables, instId, st, s.update);
      checkGpuStmts(tables, instId, st, s.body);
      return;
    case "throw":
      refuseGpu(st, at, "gpu.exception", ["throw"]);
      return;
    case "try":
      refuseGpu(st, at, "gpu.exception", ["try/catch"]);
      return;
    case "function":
      refuseGpu(st, at, "gpu.closure");
      return;
    default:
      refuseGpu(st, at, "gpu.unsupported", [s.kind]);
      return;
  }
}

function checkGpuExpr(
  tables: Ref<Tables>,
  instId: InstanceId,
  st: Mut<GpuCheckState>,
  e: Ref<Expr>,
): void {
  if (st.refusal !== undefined) return;
  const inst = tables.arenas.instanceOf(instId);
  const at: Span = { start: e.start, end: e.end };
  const exprType = inst.types.get(e);
  if (exprType !== undefined && bareType(tables, exprType!) === "string") {
    refuseGpu(st, at, "gpu.string");
    return;
  }
  switch (e.kind) {
    case "int":
    case "float":
    case "bool":
      return;
    case "ident": {
      if (inst.locals.getById(e.id) === undefined) {
        refuseGpu(st, at, "gpu.global", [e.name]);
      }
      return;
    }
    case "string":
    case "template":
    case "tagged":
      refuseGpu(st, at, "gpu.string");
      return;
    case "bigint":
      refuseGpu(st, at, "gpu.heapAlloc", ["bigint literal"]);
      return;
    case "regex":
      refuseGpu(st, at, "gpu.heapAlloc", ["RegExp literal"]);
      return;
    case "array":
      refuseGpu(st, at, "gpu.heapAlloc", ["array literal"]);
      return;
    case "object":
      refuseGpu(st, at, "gpu.heapAlloc", ["object literal"]);
      return;
    case "new":
      refuseGpu(st, at, "gpu.heapAlloc", ["new expression"]);
      return;
    case "arrow":
    case "function":
      refuseGpu(st, at, "gpu.closure");
      return;
    case "throw":
      refuseGpu(st, at, "gpu.exception", ["throw"]);
      return;
    case "yield":
      refuseGpu(st, at, "gpu.async", ["yield"]);
      return;
    case "as":
    case "satisfies":
      checkGpuExpr(tables, instId, st, e.expr);
      return;
    case "nonNull":
      checkGpuExpr(tables, instId, st, e.expr);
      return;
    case "unary":
      if (e.op === "await") {
        refuseGpu(st, at, "gpu.async", ["await"]);
        return;
      }
      if (!GPU_UNARY_OPS.has(e.op)) {
        refuseGpu(st, at, "gpu.unsupported", [`unary '${e.op}'`]);
        return;
      }
      checkGpuExpr(tables, instId, st, e.operand);
      return;
    case "update": {
      if (e.operand.kind !== "ident") {
        refuseGpu(st, at, "gpu.unsupported", [`update on ${e.operand.kind}`]);
        return;
      }
      if (inst.locals.getById(e.operand.id) === undefined) {
        refuseGpu(st, at, "gpu.global", [e.operand.name]);
        return;
      }
      return;
    }
    case "binary":
      if (!GPU_BINARY_OPS.has(e.op)) {
        refuseGpu(st, at, "gpu.unsupported", [`operator '${e.op}'`]);
        return;
      }
      checkGpuExpr(tables, instId, st, e.left);
      checkGpuExpr(tables, instId, st, e.right);
      return;
    case "conditional":
      checkGpuExpr(tables, instId, st, e.cond);
      checkGpuExpr(tables, instId, st, e.then);
      checkGpuExpr(tables, instId, st, e.else);
      return;
    case "assign": {
      if (!GPU_ASSIGN_OPS.has(e.op)) {
        refuseGpu(st, at, "gpu.unsupported", [`operator '${e.op}'`]);
        return;
      }
      if (e.target.kind !== "ident") {
        refuseGpu(st, at, "gpu.unsupported", [`assignment to ${e.target.kind}`]);
        return;
      }
      const targetLocal = inst.locals.getById(e.target.id);
      if (targetLocal === undefined) {
        refuseGpu(st, at, "gpu.global", [e.target.name]);
        return;
      }
      const targetInfo = tables.arenas.localOf(targetLocal!);
      if (!isGpuLocalType(tables, targetInfo.type)) {
        refuseGpu(st, at, "gpu.heapType", [
          targetInfo.name,
          tables.typing.show(targetInfo.type),
        ]);
        return;
      }
      checkGpuExpr(tables, instId, st, e.value);
      return;
    }
    case "member": {
      let objType = inst.types.get(e.object);
      if (objType === undefined && e.object.kind === "ident") {
        const loc = inst.locals.getById(e.object.id);
        if (loc !== undefined) objType = tables.arenas.localOf(loc!).type;
      }
      if (
        e.object.kind === "ident" &&
        objType !== undefined &&
        gpuBufferElement(tables, objType!) !== undefined &&
        e.name === "length"
      ) {
        checkGpuExpr(tables, instId, st, e.object);
        return;
      }
      refuseGpu(st, at, "gpu.unsupported", [`member '.${e.name}'`]);
      return;
    }
    case "call": {
      for (const a of e.args) checkGpuExpr(tables, instId, st, a);
      if (st.refusal !== undefined) return;
      // Built-in `console.*` or `spawn(...)` or `shared(...)` or `copyFrom(...)`.
      if (
        e.callee.kind === "member" &&
        e.callee.object.kind === "ident" &&
        e.callee.object.name === "console"
      ) {
        refuseGpu(st, at, "gpu.syscall", [`console.${e.callee.name}`]);
        return;
      }
      if (e.callee.kind === "ident") {
        const cname = e.callee.name;
        if (cname === "spawn" || cname === "shared" || cname === "copyFrom") {
          refuseGpu(st, at, "gpu.heapAlloc", [cname]);
          return;
        }
      }
      // `Math.*` pure scalar math intrinsics with strict arity and type checks.
      if (
        e.callee.kind === "member" &&
        e.callee.object.kind === "ident" &&
        e.callee.object.name === "Math"
      ) {
        const m = e.callee.name;
        const resT = inst.types.get(e) ?? "f64";
        if (GPU_MATH_UNARY_FLOAT.has(m)) {
          if (e.args.length !== 1 || !isGpuFloat(tables, resT)) {
            refuseGpu(st, at, "gpu.unsupported", [`Math.${m}`]);
          }
          return;
        }
        if (m === "abs") {
          const bRes = bareType(tables, resT);
          if (
            e.args.length !== 1 ||
            (!isGpuFloat(tables, resT) && !isSignedScalar(bRes))
          ) {
            refuseGpu(st, at, "gpu.unsupported", ["Math.abs"]);
          }
          return;
        }
        if (m === "min" || m === "max") {
          if (e.args.length !== 2 || !isGpuScalar(tables, resT)) {
            refuseGpu(st, at, "gpu.unsupported", [`Math.${m}`]);
          }
          return;
        }
        if (m === "pow") {
          if (e.args.length !== 2 || !isGpuFloat(tables, resT)) {
            refuseGpu(st, at, "gpu.unsupported", ["Math.pow"]);
          }
          return;
        }
        if (m === "fma") {
          if (e.args.length !== 3 || !isGpuFloat(tables, resT)) {
            refuseGpu(st, at, "gpu.unsupported", ["Math.fma"]);
          }
          return;
        }
        refuseGpu(st, at, "gpu.hostCall", [`Math.${m}`]);
        return;
      }
      // `GpuBuffer<T>` methods (`get`, `set`, `len`) by receiver type.
      if (e.callee.kind === "member") {
        let recType = inst.types.get(e.callee.object);
        if (recType === undefined && e.callee.object.kind === "ident") {
          const loc = inst.locals.getById(e.callee.object.id);
          if (loc !== undefined) recType = tables.arenas.localOf(loc!).type;
        }
        if (
          recType !== undefined &&
          gpuBufferElement(tables, recType!) !== undefined
        ) {
          if (e.callee.object.kind !== "ident") {
            refuseGpu(st, at, "gpu.unsupported", ["non-parameter GpuBuffer receiver"]);
            return;
          }
          checkGpuExpr(tables, instId, st, e.callee.object);
          const m = e.callee.name;
          if (
            (m === "len" && e.args.length === 0) ||
            (m === "get" && e.args.length === 1) ||
            (m === "set" && e.args.length === 2)
          ) {
            return;
          }
          refuseGpu(st, at, "gpu.hostCall", [`GpuBuffer.${m}`]);
          return;
        }
      }
      const calledId = inst.calls.get(e);
      if (calledId !== undefined) {
        const calleeInst = tables.arenas.instanceOf(calledId);
        const calleeBody = bodyOf(tables.arenas, calleeInst);
        // `std:gpu` intrinsics (`threadIdxX`, `globalIdX`, `barrier`, etc.)
        if (gpuIntrinsicName(tables, calleeBody) !== undefined) return;
        // `GpuBuffer<T>` methods (`get`, `set`, `len`).
        if (
          calleeBody.owner !== undefined &&
          gpuBufferElement(tables, calleeBody.owner!) !== undefined
        ) {
          const dot = calleeBody.name.lastIndexOf(".");
          const method =
            dot >= 0 ? calleeBody.name.slice((dot + 1) as i64) : calleeBody.name;
          if (GPU_BUFFER_METHODS.has(method)) {
            if (e.callee.kind === "member")
              checkGpuExpr(tables, instId, st, e.callee.object);
            return;
          }
          refuseGpu(st, at, "gpu.hostCall", [bodyWritten(calleeBody)]);
          return;
        }
        // Foreign C / syscall function.
        if (calleeBody.foreign === true) {
          refuseGpu(st, at, "gpu.syscall", [bodyWritten(calleeBody)]);
          return;
        }
        // User-defined device helper function (checked non-recursively).
        checkGpuHelper(tables, calledId, st, at);
        return;
      }
      // Indirect/dynamic call (closure or function value).
      refuseGpu(st, at, "gpu.closure");
      return;
    }
    default:
      refuseGpu(st, at, "gpu.unsupported", [e.kind]);
      return;
  }
}

// --- GPU LLVM IR Code Generator ---

type GpuBufferParam = {
  ptrReg: string;
  lenReg: string;
  elemType: Type;
  llvmElemType: string;
};

type GpuLocalSlot = {
  ptrReg: string;
  fishType: Type;
  llvmType: string;
};

type GpuFnCtx = {
  target: GpuTarget;
  instId: InstanceId;
  kernelName: string;
  nextReg: i64;
  nextLabel: i64;
  entryLines: string[];
  bodyLines: string[];
  terminated: boolean;
  buffers: Map<LocalId, GpuBufferParam>;
  locals: Map<LocalId, GpuLocalSlot>;
  usedIntrinsics: Set<string>;
  usedMath: Set<string>;
  breakLabels: string[];
  continueLabels: string[];
};

function freshReg(ctx: Mut<GpuFnCtx>, prefix: string = "t"): string {
  const n = ctx.nextReg;
  ctx.nextReg += 1;
  return `%${prefix}${n}`;
}

function freshLabel(ctx: Mut<GpuFnCtx>, prefix: string): string {
  const n = ctx.nextLabel;
  ctx.nextLabel += 1;
  return `${prefix}.${n}`;
}

function emitLine(ctx: Mut<GpuFnCtx>, line: string): void {
  if (!ctx.terminated) ctx.bodyLines.push(`  ${line}`);
}

function emitLabel(ctx: Mut<GpuFnCtx>, label: string): void {
  ctx.bodyLines.push(`${label}:`);
  ctx.terminated = false;
}

function sanitizeSymbol(name: string): string {
  let out = "";
  for (let i: usize = 0; i < name.length; i++) {
    const ch = name.charCodeAt(i);
    const ok =
      (ch >= 65 && ch <= 90) ||
      (ch >= 97 && ch <= 122) ||
      (ch >= 48 && ch <= 57) ||
      ch === 95;
    out += ok ? name.slice(i as i64, (i + 1) as i64) : "_";
  }
  return out.length > 0 ? out : "kernel";
}

function formatFloatConst(v: f64): string {
  const s = `${v}`;
  if (s.includes(".") || s.includes("e") || s.includes("E")) return s;
  return `${s}.0`;
}

// Collects all non-recursive user helper functions reachable from `kernelIds`.
function collectHelpers(
  tables: Ref<Tables>,
  kernelIds: Ref<InstanceId[]>,
): InstanceId[] {
  let order: InstanceId[] = [];
  let seen = new Set<InstanceId>();
  let queue: InstanceId[] = [];
  for (const id of kernelIds) queue.push(id);
  let qi: usize = 0;
  while (qi < queue.length) {
    const cur = queue[qi]!;
    qi += 1;
    const inst = tables.arenas.instanceOf(cur);
    for (const calleeId of inst.calls.values()) {
      const cb = bodyOf(tables.arenas, tables.arenas.instanceOf(calleeId));
      if (cb.kernel === true) continue;
      if (gpuIntrinsicName(tables, cb) !== undefined) continue;
      if (
        cb.owner !== undefined &&
        gpuBufferElement(tables, cb.owner!) !== undefined
      )
        continue;
      if (
        cb.foreign === true ||
        cb.start >= STD_BASE ||
        stdModuleAt(tables.files, cb.start) !== undefined
      )
        continue;
      if (!seen.has(calleeId)) {
        seen.add(calleeId);
        order.push(calleeId);
        queue.push(calleeId);
      }
    }
  }
  return order;
}

// Emits NVPTX (`nvptx64-nvidia-cuda`) or SPIR-V (`spirv64-unknown-unknown`) LLVM IR for all
// `@kernel` functions in `checked`.
/** @throws {CompileError} */
export function emitGpuModule(
  checked: Ref<Checked>,
  options: GpuOptions,
): GpuOutput {
  const tables: Ref<Tables> = checked.tables;
  let kernelIds: InstanceId[] = [];
  for (const id of checked.instances) {
    const inst = tables.arenas.instanceOf(id);
    const body = bodyOf(tables.arenas, inst);
    if (body.kernel === true) kernelIds.push(id);
  }
  if (kernelIds.length === 0) {
    throw catalogued("E1128", "gpu.noKernels", [], 0, 0);
  }
  const helperIds = collectHelpers(tables, kernelIds);
  let helperSymbols = new Map<InstanceId, string>();
  for (let i: usize = 0; i < helperIds.length; i++) {
    const hid = helperIds[i]!;
    const hb = bodyOf(tables.arenas, tables.arenas.instanceOf(hid));
    helperSymbols.set(hid, `__fish_gpu_${sanitizeSymbol(bareName(hb.name))}_${i}`);
  }

  let usedIntrinsics = new Set<string>();
  let usedMath = new Set<string>();
  let fnDefs: string[] = [];
  let kernelNames: string[] = [];

  for (const hid of helperIds) {
    const sym = helperSymbols.get(hid)!;
    fnDefs.push(
      emitGpuFunction(
        tables,
        hid,
        sym,
        false,
        options.target,
        usedIntrinsics,
        usedMath,
        helperSymbols,
      ),
    );
  }
  for (const kid of kernelIds) {
    const kb = bodyOf(tables.arenas, tables.arenas.instanceOf(kid));
    const sym = sanitizeSymbol(bareName(kb.name));
    kernelNames.push(sym);
    fnDefs.push(
      emitGpuFunction(
        tables,
        kid,
        sym,
        true,
        options.target,
        usedIntrinsics,
        usedMath,
        helperSymbols,
      ),
    );
  }

  let lines: string[] = [];
  if (options.target === "ptx") {
    lines.push("; Fish GPU kernel module (NVPTX)");
    lines.push(
      'target datalayout = "e-i64:64-i128:128-v16:16-v32:32-n16:32:64"',
    );
    lines.push('target triple = "nvptx64-nvidia-cuda"');
  } else {
    lines.push("; Fish GPU kernel module (SPIR-V)");
    lines.push(
      'target datalayout = "e-i64:64-v16:16-v24:32-v32:32-v48:64-v96:128-v192:256-v256:256-v512:512-v1024:1024"',
    );
    lines.push('target triple = "spirv64-unknown-unknown"');
  }
  lines.push("");

  // Emit intrinsic declarations used by the module.
  const decls = intrinsicDeclarations(options.target, usedIntrinsics, usedMath);
  for (const d of decls) lines.push(d);
  if (decls.length > 0) lines.push("");

  for (const def of fnDefs) {
    lines.push(def);
    lines.push("");
  }

  lines.push("attributes #0 = { nounwind }");
  if (options.target === "ptx") {
    let refs: string[] = [];
    for (let i: usize = 0; i < kernelNames.length; i++) refs.push(`!${i}`);
    lines.push(`!nvvm.annotations = !{${refs.join(", ")}}`);
    for (let i: usize = 0; i < kernelNames.length; i++) {
      lines.push(`!${i} = !{ptr @${kernelNames[i]!}, !"kernel", i32 1}`);
    }
  }

  return {
    target: options.target,
    ir: lines.join("\n") + "\n",
    kernels: kernelNames,
    warnings: [],
  };
}

function intrinsicDeclarations(
  target: GpuTarget,
  usedIntrinsics: Ref<Set<string>>,
  usedMath: Ref<Set<string>>,
): string[] {
  let decls: string[] = [];
  if (target === "ptx") {
    const nvvm: [string, string][] = [
      ["tid.x", "declare i32 @llvm.nvvm.read.ptx.sreg.tid.x() nounwind readnone"],
      ["tid.y", "declare i32 @llvm.nvvm.read.ptx.sreg.tid.y() nounwind readnone"],
      ["tid.z", "declare i32 @llvm.nvvm.read.ptx.sreg.tid.z() nounwind readnone"],
      ["ctaid.x", "declare i32 @llvm.nvvm.read.ptx.sreg.ctaid.x() nounwind readnone"],
      ["ctaid.y", "declare i32 @llvm.nvvm.read.ptx.sreg.ctaid.y() nounwind readnone"],
      ["ctaid.z", "declare i32 @llvm.nvvm.read.ptx.sreg.ctaid.z() nounwind readnone"],
      ["ntid.x", "declare i32 @llvm.nvvm.read.ptx.sreg.ntid.x() nounwind readnone"],
      ["ntid.y", "declare i32 @llvm.nvvm.read.ptx.sreg.ntid.y() nounwind readnone"],
      ["ntid.z", "declare i32 @llvm.nvvm.read.ptx.sreg.ntid.z() nounwind readnone"],
      ["nctaid.x", "declare i32 @llvm.nvvm.read.ptx.sreg.nctaid.x() nounwind readnone"],
      ["nctaid.y", "declare i32 @llvm.nvvm.read.ptx.sreg.nctaid.y() nounwind readnone"],
      ["nctaid.z", "declare i32 @llvm.nvvm.read.ptx.sreg.nctaid.z() nounwind readnone"],
      ["barrier0", "declare void @llvm.nvvm.barrier0() nounwind convergent"],
    ];
    for (const pair of nvvm) {
      if (usedIntrinsics.has(pair[0])) decls.push(pair[1]);
    }
  } else {
    const spirv: [string, string][] = [
      ["local_id", "declare spir_func i64 @_Z12get_local_idj(i32) nounwind readnone"],
      ["group_id", "declare spir_func i64 @_Z12get_group_idj(i32) nounwind readnone"],
      ["local_size", "declare spir_func i64 @_Z14get_local_sizej(i32) nounwind readnone"],
      ["num_groups", "declare spir_func i64 @_Z14get_num_groupsj(i32) nounwind readnone"],
      ["global_id", "declare spir_func i64 @_Z13get_global_idj(i32) nounwind readnone"],
      ["barrier", "declare spir_func void @_Z7barrierj(i32) nounwind convergent"],
    ];
    for (const pair of spirv) {
      if (usedIntrinsics.has(pair[0])) decls.push(pair[1]);
    }
  }
  for (const key of usedMath) {
    decls.push(key);
  }
  return decls;
}

/** @throws {CompileError} */
function emitGpuFunction(
  tables: Ref<Tables>,
  instId: InstanceId,
  symbol: string,
  isKernel: boolean,
  target: GpuTarget,
  usedIntrinsics: Mut<Set<string>>,
  usedMath: Mut<Set<string>>,
  helperSymbols: Ref<Map<InstanceId, string>>,
): string {
  const inst = tables.arenas.instanceOf(instId);
  const body = bodyOf(tables.arenas, inst);
  let ctx: GpuFnCtx = {
    target,
    instId,
    kernelName: bodyWritten(body),
    nextReg: 0,
    nextLabel: 0,
    entryLines: [],
    bodyLines: [],
    terminated: false,
    buffers: new Map<LocalId, GpuBufferParam>(),
    locals: new Map<LocalId, GpuLocalSlot>(),
    usedIntrinsics: new Set<string>(),
    usedMath: new Set<string>(),
    breakLabels: [],
    continueLabels: [],
  };

  let paramSig: string[] = [];
  let paramIndex: usize = 0;
  for (const param of body.params) {
    const idx = paramIndex;
    paramIndex += 1;
    const local =
      inst.locals.getById(param.id) ?? inst.locals.getById(param.pattern.id);
    if (local === undefined) continue;
    const info = tables.arenas.localOf(local!);
    const pname = sanitizeSymbol(info.name);
    const bufElem = gpuBufferElement(tables, info.type);
    if (bufElem !== undefined) {
      const ptrReg = `%p${idx}_${pname}.ptr`;
      const lenReg = `%p${idx}_${pname}.len`;
      paramSig.push(`ptr addrspace(1) ${ptrReg}`);
      paramSig.push(`i64 ${lenReg}`);
      ctx.buffers.set(local!, {
        ptrReg,
        lenReg,
        elemType: bufElem!,
        llvmElemType: llvmScalarType(tables, bufElem!),
      });
    } else {
      const llvmTy = llvmScalarType(tables, info.type);
      const argReg = `%p${idx}_${pname}.arg`;
      const slotReg = `%p${idx}_${pname}.slot`;
      paramSig.push(`${llvmTy} ${argReg}`);
      ctx.entryLines.push(`  ${slotReg} = alloca ${llvmTy}`);
      ctx.bodyLines.push(`  store ${llvmTy} ${argReg}, ptr ${slotReg}`);
      ctx.locals.set(local!, {
        ptrReg: slotReg,
        fishType: bareType(tables, info.type),
        llvmType: llvmTy,
      });
    }
  }

  const stmts = statementsOf(tables.arenas, inst);
  emitGpuStmts(tables, helperSymbols, ctx, stmts);

  for (const k of ctx.usedIntrinsics) usedIntrinsics.add(k);
  for (const m of ctx.usedMath) usedMath.add(m);

  const retTy = isKernel ? "void" : llvmScalarType(tables, inst.returns);
  if (!ctx.terminated) {
    if (retTy === "void") ctx.bodyLines.push("  ret void");
    else ctx.bodyLines.push(`  ret ${retTy} ${llvmZero(retTy)}`);
  }

  const cc = isKernel
    ? target === "ptx"
      ? "ptx_kernel "
      : "spir_kernel "
    : "internal ";
  let out: string[] = [];
  out.push(`define ${cc}${retTy} @${symbol}(${paramSig.join(", ")}) #0 {`);
  out.push("entry:");
  for (const l of ctx.entryLines) out.push(l);
  for (const l of ctx.bodyLines) out.push(l);
  out.push("}");
  return out.join("\n");
}

/** @throws {CompileError} */
function emitGpuStmts(
  tables: Ref<Tables>,
  helperSymbols: Ref<Map<InstanceId, string>>,
  ctx: Mut<GpuFnCtx>,
  stmts: Ref<Stmt[]>,
): void {
  for (const s of stmts) {
    if (ctx.terminated) return;
    emitGpuStmt(tables, helperSymbols, ctx, s);
  }
}

/** @throws {CompileError} */
function emitGpuStmt(
  tables: Ref<Tables>,
  helperSymbols: Ref<Map<InstanceId, string>>,
  ctx: Mut<GpuFnCtx>,
  s: Ref<Stmt>,
): void {
  const inst = tables.arenas.instanceOf(ctx.instId);
  switch (s.kind) {
    case "empty":
      return;
    case "block":
      emitGpuStmts(tables, helperSymbols, ctx, s.body);
      return;
    case "expr":
      emitGpuExpr(tables, helperSymbols, ctx, s.expr);
      return;
    case "return": {
      if (s.value !== undefined) {
        const v = emitGpuExpr(tables, helperSymbols, ctx, s.value);
        const retTy = llvmScalarType(tables, inst.returns);
        const converted = convertValue(tables, ctx, v.reg, v.fishType, inst.returns);
        emitLine(ctx, `ret ${retTy} ${converted}`);
      } else {
        emitLine(ctx, "ret void");
      }
      ctx.terminated = true;
      return;
    }
    case "let": {
      for (const d of s.declarations) {
        if (d.target.kind !== "ident") {
          throw catalogued(
            "E1128",
            "gpu.unsupported",
            [ctx.kernelName, "destructuring declaration"],
            d.start,
            d.end,
          );
        }
        const local =
          inst.locals.getById(d.target.id) ??
          inst.locals.getById(d.id) ??
          (s.declarations.length === 1 ? inst.locals.getById(s.id) : undefined);
        if (local === undefined) {
          if (d.init !== undefined)
            emitGpuExpr(tables, helperSymbols, ctx, d.init);
          continue;
        }
        const info = tables.arenas.localOf(local!);
        const fishType = bareType(tables, info.type);
        const llvmTy = llvmScalarType(tables, fishType);
        const slot = freshReg(ctx, `${sanitizeSymbol(info.name)}.slot`);
        ctx.entryLines.push(`  ${slot} = alloca ${llvmTy}`);
        ctx.locals.set(local!, { ptrReg: slot, fishType, llvmType: llvmTy });
        if (d.init !== undefined) {
          const val = emitGpuExpr(tables, helperSymbols, ctx, d.init);
          const conv = convertValue(tables, ctx, val.reg, val.fishType, fishType);
          emitLine(ctx, `store ${llvmTy} ${conv}, ptr ${slot}`);
        } else {
          emitLine(ctx, `store ${llvmTy} ${llvmZero(llvmTy)}, ptr ${slot}`);
        }
      }
      return;
    }
    case "if": {
      const cond = emitGpuExpr(tables, helperSymbols, ctx, s.cond);
      const condBit = convertValue(tables, ctx, cond.reg, cond.fishType, "boolean");
      const thenLbl = freshLabel(ctx, "if.then");
      const elseLbl = freshLabel(ctx, "if.else");
      const endLbl = freshLabel(ctx, "if.end");
      if (s.else !== undefined) {
        emitLine(ctx, `br i1 ${condBit}, label %${thenLbl}, label %${elseLbl}`);
        emitLabel(ctx, thenLbl);
        emitGpuStmts(tables, helperSymbols, ctx, s.then);
        if (!ctx.terminated) emitLine(ctx, `br label %${endLbl}`);
        emitLabel(ctx, elseLbl);
        emitGpuStmts(tables, helperSymbols, ctx, s.else);
        if (!ctx.terminated) emitLine(ctx, `br label %${endLbl}`);
        emitLabel(ctx, endLbl);
      } else {
        emitLine(ctx, `br i1 ${condBit}, label %${thenLbl}, label %${endLbl}`);
        emitLabel(ctx, thenLbl);
        emitGpuStmts(tables, helperSymbols, ctx, s.then);
        if (!ctx.terminated) emitLine(ctx, `br label %${endLbl}`);
        emitLabel(ctx, endLbl);
      }
      return;
    }
    case "while": {
      const condLbl = freshLabel(ctx, "while.cond");
      const bodyLbl = freshLabel(ctx, "while.body");
      const endLbl = freshLabel(ctx, "while.end");
      emitLine(ctx, `br label %${condLbl}`);
      emitLabel(ctx, condLbl);
      const cond = emitGpuExpr(tables, helperSymbols, ctx, s.cond);
      const condBit = convertValue(tables, ctx, cond.reg, cond.fishType, "boolean");
      emitLine(ctx, `br i1 ${condBit}, label %${bodyLbl}, label %${endLbl}`);
      emitLabel(ctx, bodyLbl);
      ctx.breakLabels.push(endLbl);
      ctx.continueLabels.push(condLbl);
      emitGpuStmts(tables, helperSymbols, ctx, s.body);
      ctx.breakLabels.pop();
      ctx.continueLabels.pop();
      if (!ctx.terminated) emitLine(ctx, `br label %${condLbl}`);
      emitLabel(ctx, endLbl);
      return;
    }
    case "doWhile": {
      const bodyLbl = freshLabel(ctx, "do.body");
      const condLbl = freshLabel(ctx, "do.cond");
      const endLbl = freshLabel(ctx, "do.end");
      emitLine(ctx, `br label %${bodyLbl}`);
      emitLabel(ctx, bodyLbl);
      ctx.breakLabels.push(endLbl);
      ctx.continueLabels.push(condLbl);
      emitGpuStmts(tables, helperSymbols, ctx, s.body);
      ctx.breakLabels.pop();
      ctx.continueLabels.pop();
      if (!ctx.terminated) emitLine(ctx, `br label %${condLbl}`);
      emitLabel(ctx, condLbl);
      const cond = emitGpuExpr(tables, helperSymbols, ctx, s.cond);
      const condBit = convertValue(tables, ctx, cond.reg, cond.fishType, "boolean");
      emitLine(ctx, `br i1 ${condBit}, label %${bodyLbl}, label %${endLbl}`);
      emitLabel(ctx, endLbl);
      return;
    }
    case "for": {
      if (s.init !== undefined) emitGpuStmt(tables, helperSymbols, ctx, s.init);
      const condLbl = freshLabel(ctx, "for.cond");
      const bodyLbl = freshLabel(ctx, "for.body");
      const stepLbl = freshLabel(ctx, "for.step");
      const endLbl = freshLabel(ctx, "for.end");
      emitLine(ctx, `br label %${condLbl}`);
      emitLabel(ctx, condLbl);
      if (s.test !== undefined) {
        const cond = emitGpuExpr(tables, helperSymbols, ctx, s.test);
        const condBit = convertValue(tables, ctx, cond.reg, cond.fishType, "boolean");
        emitLine(ctx, `br i1 ${condBit}, label %${bodyLbl}, label %${endLbl}`);
      } else {
        emitLine(ctx, `br label %${bodyLbl}`);
      }
      emitLabel(ctx, bodyLbl);
      ctx.breakLabels.push(endLbl);
      ctx.continueLabels.push(stepLbl);
      emitGpuStmts(tables, helperSymbols, ctx, s.body);
      ctx.breakLabels.pop();
      ctx.continueLabels.pop();
      if (!ctx.terminated) emitLine(ctx, `br label %${stepLbl}`);
      emitLabel(ctx, stepLbl);
      if (s.update !== undefined) emitGpuExpr(tables, helperSymbols, ctx, s.update);
      if (!ctx.terminated) emitLine(ctx, `br label %${condLbl}`);
      emitLabel(ctx, endLbl);
      return;
    }
    case "break": {
      if (ctx.breakLabels.length > 0) {
        const lbl = ctx.breakLabels[ctx.breakLabels.length - 1]!;
        emitLine(ctx, `br label %${lbl}`);
        ctx.terminated = true;
      }
      return;
    }
    case "continue": {
      if (ctx.continueLabels.length > 0) {
        const lbl = ctx.continueLabels[ctx.continueLabels.length - 1]!;
        emitLine(ctx, `br label %${lbl}`);
        ctx.terminated = true;
      }
      return;
    }
    default:
      throw catalogued(
        "E1128",
        "gpu.unsupported",
        [ctx.kernelName, s.kind],
        s.start,
        s.end,
      );
  }
}

type GpuVal = {
  reg: string;
  fishType: Type;
  llvmType: string;
};

function convertValue(
  tables: Ref<Tables>,
  ctx: Mut<GpuFnCtx>,
  reg: string,
  fromRaw: Type,
  toRaw: Type,
): string {
  const from = bareType(tables, fromRaw);
  const to = bareType(tables, toRaw);
  const fromTy = llvmScalarType(tables, from);
  const toTy = llvmScalarType(tables, to);
  if (fromTy === toTy) return reg;
  const out = freshReg(ctx, "cvt");
  const fromFloat = fromTy === "float" || fromTy === "double";
  const toFloat = toTy === "float" || toTy === "double";
  if (toTy === "i1") {
    if (fromFloat) {
      emitLine(ctx, `${out} = fcmp one ${fromTy} ${reg}, 0.0`);
    } else {
      emitLine(ctx, `${out} = icmp ne ${fromTy} ${reg}, 0`);
    }
    return out;
  }
  if (fromFloat && toFloat) {
    const op = fromTy === "float" ? "fpext" : "fptrunc";
    emitLine(ctx, `${out} = ${op} ${fromTy} ${reg} to ${toTy}`);
    return out;
  }
  if (!fromFloat && toFloat) {
    const op = isSignedScalar(from) ? "sitofp" : "uitofp";
    emitLine(ctx, `${out} = ${op} ${fromTy} ${reg} to ${toTy}`);
    return out;
  }
  if (fromFloat && !toFloat) {
    const op = isSignedScalar(to) ? "fptosi" : "fptoui";
    emitLine(ctx, `${out} = ${op} ${fromTy} ${reg} to ${toTy}`);
    return out;
  }
  const fw = scalarBitWidth(from);
  const tw = scalarBitWidth(to);
  if (tw < fw) {
    emitLine(ctx, `${out} = trunc ${fromTy} ${reg} to ${toTy}`);
  } else {
    const op = isSignedScalar(from) ? "sext" : "zext";
    emitLine(ctx, `${out} = ${op} ${fromTy} ${reg} to ${toTy}`);
  }
  return out;
}

/** @throws {CompileError} */
function emitGpuExpr(
  tables: Ref<Tables>,
  helperSymbols: Ref<Map<InstanceId, string>>,
  ctx: Mut<GpuFnCtx>,
  e: Ref<Expr>,
): GpuVal {
  const inst = tables.arenas.instanceOf(ctx.instId);
  const rawType = inst.types.get(e) ?? "i64";
  const fishType = bareType(tables, rawType);
  const llvmTy = llvmScalarType(tables, fishType);

  switch (e.kind) {
    case "nonNull":
    case "satisfies":
      return emitGpuExpr(tables, helperSymbols, ctx, e.expr);
    case "int": {
      if (llvmTy === "double") {
        return { reg: `${e.value}.0`, fishType, llvmType: "double" };
      }
      if (llvmTy === "float") {
        const r = freshReg(ctx, "f32");
        emitLine(ctx, `${r} = fptrunc double ${e.value}.0 to float`);
        return { reg: r, fishType, llvmType: "float" };
      }
      return { reg: `${e.value}`, fishType, llvmType: llvmTy };
    }
    case "float": {
      const lit = formatFloatConst(e.value);
      if (llvmTy === "float") {
        // Avoid LLVM's strict exact-single-precision parser check on arbitrary decimal floats.
        const r = freshReg(ctx, "f32");
        emitLine(ctx, `${r} = fptrunc double ${lit} to float`);
        return { reg: r, fishType, llvmType: "float" };
      }
      return { reg: lit, fishType, llvmType: llvmTy };
    }
    case "bool":
      return {
        reg: e.value ? "true" : "false",
        fishType: "boolean",
        llvmType: "i1",
      };
    case "ident": {
      const local = inst.locals.getById(e.id);
      if (local !== undefined) {
        const slot = ctx.locals.get(local!);
        if (slot !== undefined) {
          const r = freshReg(ctx, "ld");
          emitLine(ctx, `${r} = load ${slot!.llvmType}, ptr ${slot!.ptrReg}`);
          return {
            reg: r,
            fishType: slot!.fishType,
            llvmType: slot!.llvmType,
          };
        }
      }
      throw catalogued(
        "E1128",
        "gpu.global",
        [ctx.kernelName, e.name],
        e.start,
        e.end,
      );
    }
    case "as": {
      const inner = emitGpuExpr(tables, helperSymbols, ctx, e.expr);
      const conv = convertValue(tables, ctx, inner.reg, inner.fishType, fishType);
      return { reg: conv, fishType, llvmType: llvmTy };
    }
    case "unary": {
      const v = emitGpuExpr(tables, helperSymbols, ctx, e.operand);
      if (e.op === "+") return v;
      if (e.op === "-") {
        const r = freshReg(ctx, "neg");
        if (v.llvmType === "float" || v.llvmType === "double") {
          emitLine(ctx, `${r} = fneg ${v.llvmType} ${v.reg}`);
        } else {
          emitLine(ctx, `${r} = sub ${v.llvmType} 0, ${v.reg}`);
        }
        return { reg: r, fishType: v.fishType, llvmType: v.llvmType };
      }
      if (e.op === "!") {
        const b = convertValue(tables, ctx, v.reg, v.fishType, "boolean");
        const r = freshReg(ctx, "not");
        emitLine(ctx, `${r} = xor i1 ${b}, true`);
        return { reg: r, fishType: "boolean", llvmType: "i1" };
      }
      if (e.op === "~") {
        const r = freshReg(ctx, "bnot");
        emitLine(ctx, `${r} = xor ${v.llvmType} ${v.reg}, -1`);
        return { reg: r, fishType: v.fishType, llvmType: v.llvmType };
      }
      throw catalogued(
        "E1128",
        "gpu.unsupported",
        [ctx.kernelName, `unary '${e.op}'`],
        e.start,
        e.end,
      );
    }
    case "update": {
      if (e.operand.kind === "ident") {
        const local = inst.locals.getById(e.operand.id);
        if (local !== undefined) {
          const slot = ctx.locals.get(local!);
          if (slot !== undefined) {
            const cur = freshReg(ctx, "ld");
            emitLine(ctx, `${cur} = load ${slot!.llvmType}, ptr ${slot!.ptrReg}`);
            const next = freshReg(ctx, "upd");
            const isF = slot!.llvmType === "float" || slot!.llvmType === "double";
            const one = isF ? "1.0" : "1";
            const op =
              e.op === "++"
                ? isF
                  ? "fadd"
                  : "add"
                : isF
                  ? "fsub"
                  : "sub";
            emitLine(ctx, `${next} = ${op} ${slot!.llvmType} ${cur}, ${one}`);
            emitLine(ctx, `store ${slot!.llvmType} ${next}, ptr ${slot!.ptrReg}`);
            return {
              reg: e.prefix ? next : cur,
              fishType: slot!.fishType,
              llvmType: slot!.llvmType,
            };
          }
        }
      }
      throw catalogued(
        "E1128",
        "gpu.unsupported",
        [ctx.kernelName, `update '${e.op}'`],
        e.start,
        e.end,
      );
    }
    case "assign": {
      const rhs = emitGpuExpr(tables, helperSymbols, ctx, e.value);
      if (e.target.kind === "ident") {
        const local = inst.locals.getById(e.target.id);
        if (local !== undefined) {
          const slot = ctx.locals.get(local!);
          if (slot !== undefined) {
            const rhsConv = convertValue(tables, ctx, rhs.reg, rhs.fishType, slot!.fishType);
            if (e.op === "=") {
              emitLine(ctx, `store ${slot!.llvmType} ${rhsConv}, ptr ${slot!.ptrReg}`);
              return {
                reg: rhsConv,
                fishType: slot!.fishType,
                llvmType: slot!.llvmType,
              };
            }
            const cur = freshReg(ctx, "ld");
            emitLine(ctx, `${cur} = load ${slot!.llvmType}, ptr ${slot!.ptrReg}`);
            const binOp = e.op.slice(0, (e.op.length as i64) - 1);
            const res = emitBinaryOp(
              ctx,
              binOp,
              cur,
              rhsConv,
              slot!.fishType,
              slot!.llvmType,
              { start: e.start, end: e.end },
            );
            emitLine(ctx, `store ${slot!.llvmType} ${res}, ptr ${slot!.ptrReg}`);
            return {
              reg: res,
              fishType: slot!.fishType,
              llvmType: slot!.llvmType,
            };
          }
        }
      }
      throw catalogued(
        "E1128",
        "gpu.unsupported",
        [ctx.kernelName, `assignment '${e.op}'`],
        e.start,
        e.end,
      );
    }
    case "binary": {
      if (e.op === "&&" || e.op === "||") {
        return emitShortCircuit(tables, helperSymbols, ctx, e.op, e.left, e.right);
      }
      const lhs = emitGpuExpr(tables, helperSymbols, ctx, e.left);
      const rhs = emitGpuExpr(tables, helperSymbols, ctx, e.right);
      const isCmp =
        e.op === "===" ||
        e.op === "!==" ||
        e.op === "==" ||
        e.op === "!=" ||
        e.op === "<" ||
        e.op === "<=" ||
        e.op === ">" ||
        e.op === ">=";
      if (isCmp) {
        const cmpType = commonCompareType(tables, lhs.fishType, rhs.fishType);
        const cmpLlvm = llvmScalarType(tables, cmpType);
        const lConv = convertValue(tables, ctx, lhs.reg, lhs.fishType, cmpType);
        const rConv = convertValue(tables, ctx, rhs.reg, rhs.fishType, cmpType);
        const r = emitCompareOp(ctx, e.op, lConv, rConv, cmpType, cmpLlvm);
        return { reg: r, fishType: "boolean", llvmType: "i1" };
      }
      const lConv = convertValue(tables, ctx, lhs.reg, lhs.fishType, fishType);
      const rConv = convertValue(tables, ctx, rhs.reg, rhs.fishType, fishType);
      const r = emitBinaryOp(
        ctx,
        e.op,
        lConv,
        rConv,
        fishType,
        llvmTy,
        { start: e.start, end: e.end },
      );
      return { reg: r, fishType, llvmType: llvmTy };
    }
    case "conditional": {
      const cond = emitGpuExpr(tables, helperSymbols, ctx, e.cond);
      const condBit = convertValue(tables, ctx, cond.reg, cond.fishType, "boolean");
      const slot = freshReg(ctx, "tern.slot");
      if (llvmTy !== "void") ctx.entryLines.push(`  ${slot} = alloca ${llvmTy}`);
      const thenLbl = freshLabel(ctx, "tern.then");
      const elseLbl = freshLabel(ctx, "tern.else");
      const endLbl = freshLabel(ctx, "tern.end");
      emitLine(ctx, `br i1 ${condBit}, label %${thenLbl}, label %${elseLbl}`);
      emitLabel(ctx, thenLbl);
      const tv = emitGpuExpr(tables, helperSymbols, ctx, e.then);
      if (llvmTy !== "void") {
        const tc = convertValue(tables, ctx, tv.reg, tv.fishType, fishType);
        emitLine(ctx, `store ${llvmTy} ${tc}, ptr ${slot}`);
      }
      if (!ctx.terminated) emitLine(ctx, `br label %${endLbl}`);
      emitLabel(ctx, elseLbl);
      const fv = emitGpuExpr(tables, helperSymbols, ctx, e.else);
      if (llvmTy !== "void") {
        const fc = convertValue(tables, ctx, fv.reg, fv.fishType, fishType);
        emitLine(ctx, `store ${llvmTy} ${fc}, ptr ${slot}`);
      }
      if (!ctx.terminated) emitLine(ctx, `br label %${endLbl}`);
      emitLabel(ctx, endLbl);
      if (llvmTy === "void") return { reg: "", fishType: "void", llvmType: "void" };
      const res = freshReg(ctx, "tern");
      emitLine(ctx, `${res} = load ${llvmTy}, ptr ${slot}`);
      return { reg: res, fishType, llvmType: llvmTy };
    }
    case "member": {
      if (e.object.kind === "ident" && e.name === "length") {
        const local = inst.locals.getById(e.object.id);
        if (local !== undefined) {
          const buf = ctx.buffers.get(local!);
          if (buf !== undefined) {
            return { reg: buf!.lenReg, fishType: "usize", llvmType: "i64" };
          }
        }
      }
      throw catalogued(
        "E1128",
        "gpu.unsupported",
        [ctx.kernelName, `member '.${e.name}'`],
        e.start,
        e.end,
      );
    }
    case "call":
      return emitGpuCall(tables, helperSymbols, ctx, e, fishType, llvmTy);
    default:
      throw catalogued(
        "E1128",
        "gpu.unsupported",
        [ctx.kernelName, e.kind],
        e.start,
        e.end,
      );
  }
}

/** @throws {CompileError} */
function emitShortCircuit(
  tables: Ref<Tables>,
  helperSymbols: Ref<Map<InstanceId, string>>,
  ctx: Mut<GpuFnCtx>,
  op: string,
  left: Ref<Expr>,
  right: Ref<Expr>,
): GpuVal {
  const slot = freshReg(ctx, "sc.slot");
  ctx.entryLines.push(`  ${slot} = alloca i1`);
  const lv = emitGpuExpr(tables, helperSymbols, ctx, left);
  const lb = convertValue(tables, ctx, lv.reg, lv.fishType, "boolean");
  emitLine(ctx, `store i1 ${lb}, ptr ${slot}`);
  const rhsLbl = freshLabel(ctx, "sc.rhs");
  const endLbl = freshLabel(ctx, "sc.end");
  if (op === "&&") {
    emitLine(ctx, `br i1 ${lb}, label %${rhsLbl}, label %${endLbl}`);
  } else {
    emitLine(ctx, `br i1 ${lb}, label %${endLbl}, label %${rhsLbl}`);
  }
  emitLabel(ctx, rhsLbl);
  const rv = emitGpuExpr(tables, helperSymbols, ctx, right);
  const rb = convertValue(tables, ctx, rv.reg, rv.fishType, "boolean");
  emitLine(ctx, `store i1 ${rb}, ptr ${slot}`);
  if (!ctx.terminated) emitLine(ctx, `br label %${endLbl}`);
  emitLabel(ctx, endLbl);
  const out = freshReg(ctx, "sc");
  emitLine(ctx, `${out} = load i1, ptr ${slot}`);
  return { reg: out, fishType: "boolean", llvmType: "i1" };
}

/** @throws {CompileError} */
function emitBinaryOp(
  ctx: Mut<GpuFnCtx>,
  op: string,
  lhs: string,
  rhs: string,
  fishType: Type,
  llvmTy: string,
  at: Ref<Span>,
): string {
  const r = freshReg(ctx, "op");
  const isF = llvmTy === "float" || llvmTy === "double";
  const isSigned = isSignedScalar(fishType);
  let instName: string;
  if (isF) {
    switch (op) {
      case "+":
        instName = "fadd";
        break;
      case "-":
        instName = "fsub";
        break;
      case "*":
        instName = "fmul";
        break;
      case "/":
        instName = "fdiv";
        break;
      case "%":
        instName = "frem";
        break;
      default:
        throw catalogued(
          "E1128",
          "gpu.unsupported",
          [ctx.kernelName, `operator '${op}'`],
          at.start,
          at.end,
        );
    }
  } else {
    switch (op) {
      case "+":
        instName = "add";
        break;
      case "-":
        instName = "sub";
        break;
      case "*":
        instName = "mul";
        break;
      case "/":
        instName = isSigned ? "sdiv" : "udiv";
        break;
      case "%":
        instName = isSigned ? "srem" : "urem";
        break;
      case "&":
        instName = "and";
        break;
      case "|":
        instName = "or";
        break;
      case "^":
        instName = "xor";
        break;
      case "<<":
        instName = "shl";
        break;
      case ">>":
        instName = isSigned ? "ashr" : "lshr";
        break;
      case ">>>":
        instName = "lshr";
        break;
      default:
        throw catalogued(
          "E1128",
          "gpu.unsupported",
          [ctx.kernelName, `operator '${op}'`],
          at.start,
          at.end,
        );
    }
  }
  emitLine(ctx, `${r} = ${instName} ${llvmTy} ${lhs}, ${rhs}`);
  return r;
}

function emitCompareOp(
  ctx: Mut<GpuFnCtx>,
  op: string,
  lhs: string,
  rhs: string,
  fishType: Type,
  llvmTy: string,
): string {
  const r = freshReg(ctx, "cmp");
  const isF = llvmTy === "float" || llvmTy === "double";
  const isSigned = isSignedScalar(fishType);
  if (isF) {
    let pred: string;
    switch (op) {
      case "===":
      case "==":
        pred = "oeq";
        break;
      case "!==":
      case "!=":
        pred = "une";
        break;
      case "<":
        pred = "olt";
        break;
      case "<=":
        pred = "ole";
        break;
      case ">":
        pred = "ogt";
        break;
      case ">=":
        pred = "oge";
        break;
      default:
        pred = "oeq";
        break;
    }
    emitLine(ctx, `${r} = fcmp ${pred} ${llvmTy} ${lhs}, ${rhs}`);
    return r;
  }
  let pred: string;
  switch (op) {
    case "===":
    case "==":
      pred = "eq";
      break;
    case "!==":
    case "!=":
      pred = "ne";
      break;
    case "<":
      pred = isSigned ? "slt" : "ult";
      break;
    case "<=":
      pred = isSigned ? "sle" : "ule";
      break;
    case ">":
      pred = isSigned ? "sgt" : "ugt";
      break;
    case ">=":
      pred = isSigned ? "sge" : "uge";
      break;
    default:
      pred = "eq";
      break;
  }
  emitLine(ctx, `${r} = icmp ${pred} ${llvmTy} ${lhs}, ${rhs}`);
  return r;
}

function emitGpuIntrinsicCall(ctx: Mut<GpuFnCtx>, name: string): GpuVal {
  if (name === "barrier") {
    if (ctx.target === "ptx") {
      ctx.usedIntrinsics.add("barrier0");
      emitLine(ctx, "call void @llvm.nvvm.barrier0()");
    } else {
      ctx.usedIntrinsics.add("barrier");
      emitLine(ctx, "call spir_func void @_Z7barrierj(i32 1)");
    }
    return { reg: "", fishType: "void", llvmType: "void" };
  }
  if (ctx.target === "ptx") {
    if (name === "globalIdX" || name === "globalIdY" || name === "globalIdZ") {
      const axis = name === "globalIdX" ? "x" : name === "globalIdY" ? "y" : "z";
      ctx.usedIntrinsics.add(`ctaid.${axis}`);
      ctx.usedIntrinsics.add(`ntid.${axis}`);
      ctx.usedIntrinsics.add(`tid.${axis}`);
      const cta = freshReg(ctx, "ctaid");
      const ntid = freshReg(ctx, "ntid");
      const tid = freshReg(ctx, "tid");
      const prod = freshReg(ctx, "blk");
      const gid = freshReg(ctx, "gid");
      emitLine(ctx, `${cta} = call i32 @llvm.nvvm.read.ptx.sreg.ctaid.${axis}()`);
      emitLine(ctx, `${ntid} = call i32 @llvm.nvvm.read.ptx.sreg.ntid.${axis}()`);
      emitLine(ctx, `${tid} = call i32 @llvm.nvvm.read.ptx.sreg.tid.${axis}()`);
      emitLine(ctx, `${prod} = mul i32 ${cta}, ${ntid}`);
      emitLine(ctx, `${gid} = add i32 ${prod}, ${tid}`);
      return { reg: gid, fishType: "u32", llvmType: "i32" };
    }
    let regName: string;
    switch (name) {
      case "threadIdxX":
        regName = "tid.x";
        break;
      case "threadIdxY":
        regName = "tid.y";
        break;
      case "threadIdxZ":
        regName = "tid.z";
        break;
      case "blockIdxX":
        regName = "ctaid.x";
        break;
      case "blockIdxY":
        regName = "ctaid.y";
        break;
      case "blockIdxZ":
        regName = "ctaid.z";
        break;
      case "blockDimX":
        regName = "ntid.x";
        break;
      case "blockDimY":
        regName = "ntid.y";
        break;
      case "blockDimZ":
        regName = "ntid.z";
        break;
      case "gridDimX":
        regName = "nctaid.x";
        break;
      case "gridDimY":
        regName = "nctaid.y";
        break;
      case "gridDimZ":
        regName = "nctaid.z";
        break;
      default:
        regName = "tid.x";
        break;
    }
    ctx.usedIntrinsics.add(regName);
    const r = freshReg(ctx, "sreg");
    emitLine(ctx, `${r} = call i32 @llvm.nvvm.read.ptx.sreg.${regName}()`);
    return { reg: r, fishType: "u32", llvmType: "i32" };
  }
  // SPIR-V OpenCL-flavoured builtins.
  let fnSym = "_Z12get_local_idj";
  let key = "local_id";
  let dim: i64 = 0;
  if (name.endsWith("Y")) dim = 1;
  else if (name.endsWith("Z")) dim = 2;
  if (name.startsWith("threadIdx")) {
    fnSym = "_Z12get_local_idj";
    key = "local_id";
  } else if (name.startsWith("blockIdx")) {
    fnSym = "_Z12get_group_idj";
    key = "group_id";
  } else if (name.startsWith("blockDim")) {
    fnSym = "_Z14get_local_sizej";
    key = "local_size";
  } else if (name.startsWith("gridDim")) {
    fnSym = "_Z14get_num_groupsj";
    key = "num_groups";
  } else if (name.startsWith("globalId")) {
    fnSym = "_Z13get_global_idj";
    key = "global_id";
  }
  ctx.usedIntrinsics.add(key);
  const raw = freshReg(ctx, "spir");
  const tr = freshReg(ctx, "gid");
  emitLine(ctx, `${raw} = call spir_func i64 @${fnSym}(i32 ${dim})`);
  emitLine(ctx, `${tr} = trunc i64 ${raw} to i32`);
  return { reg: tr, fishType: "u32", llvmType: "i32" };
}

/** @throws {CompileError} */
function emitGpuCall(
  tables: Ref<Tables>,
  helperSymbols: Ref<Map<InstanceId, string>>,
  ctx: Mut<GpuFnCtx>,
  e: Ref<Expr>,
  fishType: Type,
  llvmTy: string,
): GpuVal {
  if (e.kind !== "call") {
    throw catalogued(
      "E1128",
      "gpu.unsupported",
      [ctx.kernelName, e.kind],
      e.start,
      e.end,
    );
  }
  const inst = tables.arenas.instanceOf(ctx.instId);
  // `Math.*` pure scalar math intrinsics.
  if (
    e.callee.kind === "member" &&
    e.callee.object.kind === "ident" &&
    e.callee.object.name === "Math"
  ) {
    const m = e.callee.name;
    const isF = llvmTy === "float" || llvmTy === "double";
    const fSuffix = llvmTy === "float" ? "f32" : "f64";
    if (GPU_MATH_UNARY_FLOAT.has(m) && e.args.length === 1 && isF) {
      const a0 = emitGpuExpr(tables, helperSymbols, ctx, e.args[0]!);
      const a0c = convertValue(tables, ctx, a0.reg, a0.fishType, fishType);
      const decl = `declare ${llvmTy} @llvm.${m}.${fSuffix}(${llvmTy}) nounwind readnone`;
      ctx.usedMath.add(decl);
      const r = freshReg(ctx, m);
      emitLine(ctx, `${r} = call ${llvmTy} @llvm.${m}.${fSuffix}(${llvmTy} ${a0c})`);
      return { reg: r, fishType, llvmType: llvmTy };
    }
    if (m === "abs" && e.args.length === 1) {
      const a0 = emitGpuExpr(tables, helperSymbols, ctx, e.args[0]!);
      const a0c = convertValue(tables, ctx, a0.reg, a0.fishType, fishType);
      if (isF) {
        const decl = `declare ${llvmTy} @llvm.fabs.${fSuffix}(${llvmTy}) nounwind readnone`;
        ctx.usedMath.add(decl);
        const r = freshReg(ctx, "abs");
        emitLine(ctx, `${r} = call ${llvmTy} @llvm.fabs.${fSuffix}(${llvmTy} ${a0c})`);
        return { reg: r, fishType, llvmType: llvmTy };
      }
      if (isSignedScalar(fishType)) {
        const neg = freshReg(ctx, "neg");
        const isNeg = freshReg(ctx, "isneg");
        const r = freshReg(ctx, "iabs");
        emitLine(ctx, `${neg} = sub ${llvmTy} 0, ${a0c}`);
        emitLine(ctx, `${isNeg} = icmp slt ${llvmTy} ${a0c}, 0`);
        emitLine(ctx, `${r} = select i1 ${isNeg}, ${llvmTy} ${neg}, ${llvmTy} ${a0c}`);
        return { reg: r, fishType, llvmType: llvmTy };
      }
    }
    if ((m === "min" || m === "max") && e.args.length === 2) {
      const a0 = emitGpuExpr(tables, helperSymbols, ctx, e.args[0]!);
      const a1 = emitGpuExpr(tables, helperSymbols, ctx, e.args[1]!);
      const a0c = convertValue(tables, ctx, a0.reg, a0.fishType, fishType);
      const a1c = convertValue(tables, ctx, a1.reg, a1.fishType, fishType);
      const pred = isF
        ? m === "min"
          ? "olt"
          : "ogt"
        : isSignedScalar(fishType)
          ? m === "min"
            ? "slt"
            : "sgt"
          : m === "min"
            ? "ult"
            : "ugt";
      const cmpOp = isF ? "fcmp" : "icmp";
      const cmp = freshReg(ctx, "mm.cmp");
      const sel = freshReg(ctx, m);
      emitLine(ctx, `${cmp} = ${cmpOp} ${pred} ${llvmTy} ${a0c}, ${a1c}`);
      emitLine(
        ctx,
        `${sel} = select i1 ${cmp}, ${llvmTy} ${a0c}, ${llvmTy} ${a1c}`,
      );
      return { reg: sel, fishType, llvmType: llvmTy };
    }
    if (m === "pow" && e.args.length === 2 && isF) {
      const a0 = emitGpuExpr(tables, helperSymbols, ctx, e.args[0]!);
      const a1 = emitGpuExpr(tables, helperSymbols, ctx, e.args[1]!);
      const a0c = convertValue(tables, ctx, a0.reg, a0.fishType, fishType);
      const a1c = convertValue(tables, ctx, a1.reg, a1.fishType, fishType);
      const decl = `declare ${llvmTy} @llvm.pow.${fSuffix}(${llvmTy}, ${llvmTy}) nounwind readnone`;
      ctx.usedMath.add(decl);
      const r = freshReg(ctx, "pow");
      emitLine(
        ctx,
        `${r} = call ${llvmTy} @llvm.pow.${fSuffix}(${llvmTy} ${a0c}, ${llvmTy} ${a1c})`,
      );
      return { reg: r, fishType, llvmType: llvmTy };
    }
    if (m === "fma" && e.args.length === 3 && isF) {
      const a0 = emitGpuExpr(tables, helperSymbols, ctx, e.args[0]!);
      const a1 = emitGpuExpr(tables, helperSymbols, ctx, e.args[1]!);
      const a2 = emitGpuExpr(tables, helperSymbols, ctx, e.args[2]!);
      const a0c = convertValue(tables, ctx, a0.reg, a0.fishType, fishType);
      const a1c = convertValue(tables, ctx, a1.reg, a1.fishType, fishType);
      const a2c = convertValue(tables, ctx, a2.reg, a2.fishType, fishType);
      const decl = `declare ${llvmTy} @llvm.fma.${fSuffix}(${llvmTy}, ${llvmTy}, ${llvmTy}) nounwind readnone`;
      ctx.usedMath.add(decl);
      const r = freshReg(ctx, "fma");
      emitLine(
        ctx,
        `${r} = call ${llvmTy} @llvm.fma.${fSuffix}(${llvmTy} ${a0c}, ${llvmTy} ${a1c}, ${llvmTy} ${a2c})`,
      );
      return { reg: r, fishType, llvmType: llvmTy };
    }
    throw catalogued(
      "E1128",
      "gpu.unsupported",
      [ctx.kernelName, `Math.${m}`],
      e.start,
      e.end,
    );
  }

  // `GpuBuffer<T>` methods (`get`, `set`, `len`) by receiver local.
  if (e.callee.kind === "member" && e.callee.object.kind === "ident") {
    const bufLocal = inst.locals.getById(e.callee.object.id);
    if (bufLocal !== undefined) {
      const buf = ctx.buffers.get(bufLocal!);
      if (buf !== undefined) {
        const method = e.callee.name;
        if (method === "len" && e.args.length === 0) {
          return { reg: buf!.lenReg, fishType: "usize", llvmType: "i64" };
        }
        if (method === "get" && e.args.length === 1) {
          const idx = emitGpuExpr(tables, helperSymbols, ctx, e.args[0]!);
          const idx64 = convertValue(tables, ctx, idx.reg, idx.fishType, "usize");
          const gep = freshReg(ctx, "gep");
          const val = freshReg(ctx, "buf.ld");
          emitLine(
            ctx,
            `${gep} = getelementptr inbounds ${buf!.llvmElemType}, ptr addrspace(1) ${buf!.ptrReg}, i64 ${idx64}`,
          );
          emitLine(
            ctx,
            `${val} = load ${buf!.llvmElemType}, ptr addrspace(1) ${gep}`,
          );
          return {
            reg: val,
            fishType: buf!.elemType,
            llvmType: buf!.llvmElemType,
          };
        }
        if (method === "set" && e.args.length === 2) {
          const idx = emitGpuExpr(tables, helperSymbols, ctx, e.args[0]!);
          const val = emitGpuExpr(tables, helperSymbols, ctx, e.args[1]!);
          const idx64 = convertValue(tables, ctx, idx.reg, idx.fishType, "usize");
          const valConv = convertValue(tables, ctx, val.reg, val.fishType, buf!.elemType);
          const gep = freshReg(ctx, "gep");
          emitLine(
            ctx,
            `${gep} = getelementptr inbounds ${buf!.llvmElemType}, ptr addrspace(1) ${buf!.ptrReg}, i64 ${idx64}`,
          );
          emitLine(
            ctx,
            `store ${buf!.llvmElemType} ${valConv}, ptr addrspace(1) ${gep}`,
          );
          return { reg: "", fishType: "void", llvmType: "void" };
        }
      }
    }
  }

  const calledId = inst.calls.get(e);
  if (calledId === undefined) {
    throw catalogued("E1128", "gpu.closure", [ctx.kernelName], e.start, e.end);
  }
  const calleeInst = tables.arenas.instanceOf(calledId);
  const calleeBody = bodyOf(tables.arenas, calleeInst);

  // `std:gpu` intrinsics.
  const intrinsic = gpuIntrinsicName(tables, calleeBody);
  if (intrinsic !== undefined) {
    return emitGpuIntrinsicCall(ctx, intrinsic!);
  }

  // User-defined device helper call.
  const helperSym = helperSymbols.get(calledId);
  if (helperSym !== undefined) {
    let callArgs: string[] = [];
    for (let i: usize = 0; i < e.args.length && i < calleeBody.params.length; i++) {
      const argExpr: Ref<Expr> = e.args[i]!;
      const pLocal =
        calleeInst.locals.getById(calleeBody.params[i]!.id) ??
        calleeInst.locals.getById(calleeBody.params[i]!.pattern.id);
      if (pLocal !== undefined) {
        const pInfo = tables.arenas.localOf(pLocal!);
        if (
          gpuBufferElement(tables, pInfo.type) !== undefined &&
          argExpr.kind === "ident"
        ) {
          const aLocal = inst.locals.getById(argExpr.id);
          if (aLocal !== undefined) {
            const buf = ctx.buffers.get(aLocal!);
            if (buf !== undefined) {
              callArgs.push(`ptr addrspace(1) ${buf!.ptrReg}`);
              callArgs.push(`i64 ${buf!.lenReg}`);
              continue;
            }
          }
        }
        const av = emitGpuExpr(tables, helperSymbols, ctx, argExpr);
        const conv = convertValue(tables, ctx, av.reg, av.fishType, pInfo.type);
        callArgs.push(`${llvmScalarType(tables, pInfo.type)} ${conv}`);
      }
    }
    const retTy = llvmScalarType(tables, calleeInst.returns);
    if (retTy === "void") {
      emitLine(ctx, `call void @${helperSym!}(${callArgs.join(", ")})`);
      return { reg: "", fishType: "void", llvmType: "void" };
    }
    const res = freshReg(ctx, "call");
    emitLine(ctx, `${res} = call ${retTy} @${helperSym!}(${callArgs.join(", ")})`);
    return { reg: res, fishType: calleeInst.returns, llvmType: retTy };
  }

  throw catalogued(
    "E1128",
    "gpu.hostCall",
    [ctx.kernelName, bodyWritten(calleeBody)],
    e.start,
    e.end,
  );
}

// --- Optional Backend Compilation via `llc` ---

export function findLlvmLlc(): string | undefined {
  const candidates = [
    "/opt/homebrew/opt/llvm/bin/llc",
    "/usr/local/opt/llvm/bin/llc",
    "/usr/bin/llc",
  ];
  for (const p of candidates) {
    if (existsSync(p)) return p;
  }
  const probe = spawnSync("llc", ["--version"]);
  if (probe.status === 0) return "llc";
  return undefined;
}

export function compileGpuIrToPtx(
  ir: string,
  sm: string = "sm_80",
): GpuToolResult {
  const llc = findLlvmLlc();
  if (llc === undefined) {
    return {
      ok: false,
      output: "",
      tool: "",
      error: "LLVM 'llc' not found on PATH or Homebrew LLVM",
    };
  }
  try {
    const dir = mkdtempSync(join(tmpdir(), "fish-gpu-ptx-"));
    try {
      const llPath = join(dir, "kernel.ll");
      const ptxPath = join(dir, "kernel.ptx");
      writeFileSync(llPath, ir);
      const res = spawnSync(llc!, [
        "-mtriple=nvptx64-nvidia-cuda",
        `-mcpu=${sm}`,
        llPath,
        "-o",
        ptxPath,
      ]);
      if (res.status !== 0) {
        return {
          ok: false,
          output: "",
          tool: llc!,
          error: new TextDecoder().decode(res.stderr),
        };
      }
      const ptx = readFileSync(ptxPath, "utf8");
      return { ok: true, output: ptx, tool: llc!, error: "" };
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  } catch (e) {
    return {
      ok: false,
      output: "",
      tool: llc!,
      error: e.message,
    };
  }
}

export function compileGpuIrToSpirvObj(
  ir: string,
  outPath: string,
): GpuToolResult {
  const llc = findLlvmLlc();
  if (llc === undefined) {
    return {
      ok: false,
      output: "",
      tool: "",
      error: "LLVM 'llc' not found on PATH or Homebrew LLVM",
    };
  }
  try {
    const dir = mkdtempSync(join(tmpdir(), "fish-gpu-spirv-"));
    try {
      const llPath = join(dir, "kernel.ll");
      writeFileSync(llPath, ir);
      const res = spawnSync(llc!, [
        "-mtriple=spirv64-unknown-unknown",
        "-filetype=obj",
        llPath,
        "-o",
        outPath,
      ]);
      if (res.status !== 0) {
        return {
          ok: false,
          output: "",
          tool: llc!,
          error: new TextDecoder().decode(res.stderr),
        };
      }
      return { ok: true, output: outPath, tool: llc!, error: "" };
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  } catch (e) {
    return {
      ok: false,
      output: "",
      tool: llc!,
      error: e.message,
    };
  }
}
