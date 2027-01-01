import {
  bodyOf,
  statementsOf,
  type InstanceId,
  type LocalId,
} from "./arenas.fsh";
import {
  stackEnd,
  type BcTryHandler,
  type BytecodeChunk,
  type BytecodeEntry,
  type Record,
  type Tables,
  type Value,
} from "./compilation.fsh";
import { CompileError } from "./diag.fsh";
import { category } from "./narrow.fsh";
import type { Expr, Span, Stmt } from "./parser.fsh";
import { stdModuleAt } from "./program.fsh";
import { STD_BASE } from "./std.fsh";
import {
  isFloat,
  isInteger,
  redundantBang,
  type ObjectType,
  type Type,
  type Typing,
} from "./typing.fsh";

// Bytecode compiler and dense-switch register VM for comptime execution.
// Each eligible checked `InstanceId` is lowered once to flat 4-word register bytecode
// (`[op, a, b, c]`) and cached on `Tables.comptimeBytecode`. Functions containing constructs
// not handled directly by the VM (generators, unsafe pointers, quotes, closures, `Mut`
// parameter aliasing, `try...finally`, etc.) are marked `unsupported` once and run via the
// tree walker in `src/comptime.fsh`.

const I64_MAX: i64 = 9223372036854775807;
const I64_MIN: i64 = -9223372036854775807 - 1;
const I32_MAX: i64 = 2147483647;
const I32_MIN: i64 = -2147483648;
const LONGEST: usize = 1 << 28;

// Dense opcodes `0..74` so `switch (op)` lowers to an LLVM `switch i64` jump table.
const OP_LOAD_INT: i64 = 1;
const OP_LOAD_FLOAT: i64 = 2;
const OP_LOAD_STR: i64 = 3;
const OP_LOAD_BOOL: i64 = 4;
const OP_LOAD_NULL: i64 = 5;
const OP_MOV: i64 = 6;
const OP_LOAD_CONST: i64 = 7;

const OP_ADD_I64: i64 = 8;
const OP_SUB_I64: i64 = 9;
const OP_MUL_I64: i64 = 10;
const OP_DIV_I64: i64 = 11;
const OP_MOD_I64: i64 = 12;
const OP_POW_I64: i64 = 13;
const OP_BITAND_I64: i64 = 14;
const OP_BITOR_I64: i64 = 15;
const OP_BITXOR_I64: i64 = 16;
const OP_SHL_I64: i64 = 17;
const OP_SHR_I64: i64 = 18;
const OP_USHR_I64: i64 = 19;
const OP_NEG_I64: i64 = 20;
const OP_BITNOT_I64: i64 = 21;
const OP_INC_I64: i64 = 22;
const OP_DEC_I64: i64 = 23;
const OP_CHECK_RANGE: i64 = 24;
const OP_WRAP_INT: i64 = 25;

const OP_ADD_F64: i64 = 26;
const OP_SUB_F64: i64 = 27;
const OP_MUL_F64: i64 = 28;
const OP_DIV_F64: i64 = 29;
const OP_MOD_F64: i64 = 30;
const OP_POW_F64: i64 = 31;
const OP_NEG_F64: i64 = 32;
const OP_FROUND: i64 = 33;

const OP_LT_I64: i64 = 34;
const OP_LE_I64: i64 = 35;
const OP_GT_I64: i64 = 36;
const OP_GE_I64: i64 = 37;
const OP_EQ_I64: i64 = 38;
const OP_NE_I64: i64 = 39;
const OP_LT_F64: i64 = 40;
const OP_LE_F64: i64 = 41;
const OP_GT_F64: i64 = 42;
const OP_GE_F64: i64 = 43;
const OP_EQ_GEN: i64 = 44;
const OP_NE_GEN: i64 = 45;
const OP_CMP_STR: i64 = 46;
const OP_NOT: i64 = 47;

const OP_STR_CONCAT: i64 = 48;
const OP_STR_LEN: i64 = 49;
const OP_TO_STR: i64 = 50;
const OP_STR_INDEX: i64 = 51;

const OP_JMP: i64 = 52;
const OP_JMP_IF_FALSE: i64 = 53;
const OP_JMP_IF_TRUE: i64 = 54;
const OP_JMP_IF_NOT_NULL: i64 = 56;
const OP_RET: i64 = 57;
const OP_RET_VOID: i64 = 58;

const OP_ARR_NEW: i64 = 59;
const OP_ARR_PUSH: i64 = 60;
const OP_ARR_GET: i64 = 61;
const OP_ARR_SET: i64 = 62;
const OP_ARR_LEN: i64 = 63;
const OP_ARR_POP: i64 = 64;
const OP_ARR_CLONE: i64 = 65;

const OP_OBJ_NEW: i64 = 66;
const OP_OBJ_SET: i64 = 67;
const OP_OBJ_GET: i64 = 68;

const OP_INT_TO_FLOAT: i64 = 69;
const OP_FLOAT_TO_INT: i64 = 70;
const OP_NON_NULL: i64 = 71;

const OP_CALL_DIRECT: i64 = 72;
const OP_THROW: i64 = 73;
const OP_ASSERT: i64 = 74;
const OP_CHECK_REM_OVF: i64 = 75;

// Integer width codes for range checking and wrapping casts.
const W_I8: i64 = 0;
const W_I16: i64 = 1;
const W_I32: i64 = 2;
const W_I64: i64 = 3;
const W_U8: i64 = 4;
const W_U16: i64 = 5;
const W_U32: i64 = 6;

// Overflow verb codes for `OP_CHECK_RANGE`.
const VERB_ADD: i64 = 0;
const VERB_SUB: i64 = 1;
const VERB_MUL: i64 = 2;
const VERB_NEG: i64 = 3;
const VERB_DIV: i64 = 4;

// String comparison sub-ops for `OP_CMP_STR`.
const CMP_LT: i64 = 0;
const CMP_LE: i64 = 1;
const CMP_GT: i64 = 2;
const CMP_GE: i64 = 3;

// Outcome of executing a bytecode function or host call.
export type BcResult =
  | { kind: "return"; value: Value }
  | { kind: "throw"; value: Value; start: usize; end: usize }
  | {
      kind: "panic";
      message: string;
      assertion: boolean;
      start: usize;
      end: usize;
    }
  | { kind: "stop"; key: string; args: string[]; start: usize; end: usize }
  | { kind: "compileError"; error: CompileError }
  | { kind: "exited"; exitCode: i64; start: usize; end: usize };

// Outcome returned to `Interpreter.invoke`, carrying updated step count.
export type BcExecOutcome = {
  result: BcResult;
  steps: i64;
};

// Host bridge implemented by `Interpreter` for calls that cross out of pure VM execution
// (top-level const reads, std:comptime reads, tree-walked functions, and backtrace unwinding).
export interface BcHost {
  callFn(
    this: Mut<this>,
    callee: InstanceId,
    args: Value[],
    start: usize,
    end: usize,
    steps: i64,
    depth: i64,
  ): BcExecOutcome;
  readConst(
    this: Mut<this>,
    id: InstanceId,
    start: usize,
    end: usize,
    steps: i64,
    depth: i64,
  ): BcExecOutcome;
  ensureChecked(this: Mut<this>, id: InstanceId): BcResult | undefined;
  getCompiledChunk(
    this: Mut<this>,
    callee: InstanceId,
  ): BytecodeChunk | undefined;
  calleeName(this: Ref<this>, callee: InstanceId): string;
  recordUnwound(this: Mut<this>, name: string, start: usize, end: usize): void;
  clearUnwound(this: Mut<this>): void;
  isFastDirectEligible(this: Ref<this>, callee: InstanceId): boolean;
}

// Unboxed VM register value: hot scalars avoid `bigint` boxing, and arrays live in the VM's
// flat in-place heap `BcVm.arrays`.
type BcVal =
  | { kind: "int"; v: i64 }
  | { kind: "float"; v: f64 }
  | { kind: "bool"; v: boolean }
  | { kind: "str"; v: string }
  | { kind: "null" }
  | { kind: "arr"; id: usize }
  | { kind: "box"; v: Value };

function copyBcVal(v: Ref<BcVal>): BcVal {
  switch (v.kind) {
    case "int":
      return { kind: "int", v: v.v };
    case "float":
      return { kind: "float", v: v.v };
    case "bool":
      return { kind: "bool", v: v.v };
    case "str":
      return { kind: "str", v: v.v };
    case "null":
      return { kind: "null" };
    case "arr":
      return { kind: "arr", id: v.id };
    case "box":
      return { kind: "box", v: cloneValue(v.v) };
  }
}

function cloneValue(v: Ref<Value>): Value {
  if (
    v === null ||
    v === undefined ||
    typeof v === "bigint" ||
    typeof v === "number" ||
    typeof v === "boolean" ||
    typeof v === "string"
  )
    return v;
  if (v.kind === "array") {
    let items: Value[] = [];
    for (const x of v.items) items.push(cloneValue(x));
    return { kind: "array", items, quote: v.quote };
  }
  if (v.kind === "record") {
    let fields = new Map<string, Value>();
    for (const [k, x] of v.fields) fields.set(k, cloneValue(x));
    return { kind: "record", type: v.type, fields, quote: v.quote };
  }
  if (v.kind === "member")
    return { kind: "member", type: v.type, value: cloneValue(v.value) };
  if (v.kind === "variant") {
    let args: Value[] = [];
    for (const x of v.args) args.push(cloneValue(x));
    return { kind: "variant", type: v.type, args };
  }
  if (v.kind === "interior")
    return { kind: "interior", value: cloneValue(v.value) };
  return v.clone();
}

function widthCodeOf(t: Type): i64 {
  switch (t) {
    case "i8":
      return W_I8;
    case "i16":
      return W_I16;
    case "i32":
      return W_I32;
    case "i64":
    case "isize":
      return W_I64;
    case "u8":
      return W_U8;
    case "u16":
      return W_U16;
    case "u32":
      return W_U32;
    default:
      return -1;
  }
}

function bigintToI64(b: bigint): i64 | undefined {
  const min = BigInt(I64_MIN);
  const max = BigInt(I64_MAX);
  if (b < min || b > max) return undefined;
  if (b === min) return I64_MIN;
  const neg = b < 0n;
  const abs = neg ? -b : b;
  const hi = Number((abs >> 32n).toString())! as i64;
  const lo = Number((abs & 0xffffffffn).toString())! as i64;
  const val = (hi << 32) | lo;
  return neg ? -val : val;
}

function fround(v: f64): f64 {
  let held = new Float32Array(1);
  held[0] = v as f32;
  return held[0]! as f64;
}

function grouped(n: i64): string {
  const neg = n < 0;
  const s = neg ? `${-n}` : `${n}`;
  let out = "";
  const len = s.length;
  for (let i: usize = 0; i < len; i++) {
    if (i > 0 && (len - i) % 3 === 0) out += ",";
    out += s[i]!;
  }
  return neg ? `-${out}` : out;
}

function verbName(code: i64): string {
  if (code === VERB_ADD) return "add";
  if (code === VERB_SUB) return "subtract";
  if (code === VERB_MUL) return "multiply";
  if (code === VERB_DIV) return "divide";
  return "negate";
}

function inRange(v: i64, width: i64): boolean {
  switch (width) {
    case W_I8:
      return v >= -128 && v <= 127;
    case W_I16:
      return v >= -32768 && v <= 32767;
    case W_I32:
      return v >= I32_MIN && v <= I32_MAX;
    case W_I64:
      return true;
    case W_U8:
      return v >= 0 && v <= 255;
    case W_U16:
      return v >= 0 && v <= 65535;
    case W_U32:
      return v >= 0 && v <= 4294967295;
    default:
      return true;
  }
}

function wrapToWidth(v: i64, width: i64): i64 {
  switch (width) {
    case W_I8: {
      const u = v & 0xff;
      return u >= 128 ? u - 256 : u;
    }
    case W_I16: {
      const u = v & 0xffff;
      return u >= 32768 ? u - 65536 : u;
    }
    case W_I32: {
      const u = v & 0xffffffff;
      return u >= 2147483648 ? u - 4294967296 : u;
    }
    case W_U8:
      return v & 0xff;
    case W_U16:
      return v & 0xffff;
    case W_U32:
      return v & 0xffffffff;
    default:
      return v;
  }
}

function floatToIntWidth(x: f64, width: i64): i64 {
  if (x !== x) return 0;
  let minF: f64 = -9223372036854775808.0;
  let maxF: f64 = 9223372036854774784.0;
  let minI: i64 = I64_MIN;
  let maxI: i64 = I64_MAX;
  switch (width) {
    case W_I8:
      minF = -128.0;
      maxF = 127.0;
      minI = -128;
      maxI = 127;
      break;
    case W_I16:
      minF = -32768.0;
      maxF = 32767.0;
      minI = -32768;
      maxI = 32767;
      break;
    case W_I32:
      minF = -2147483648.0;
      maxF = 2147483647.0;
      minI = I32_MIN;
      maxI = I32_MAX;
      break;
    case W_U8:
      minF = 0.0;
      maxF = 255.0;
      minI = 0;
      maxI = 255;
      break;
    case W_U16:
      minF = 0.0;
      maxF = 65535.0;
      minI = 0;
      maxI = 65535;
      break;
    case W_U32:
      minF = 0.0;
      maxF = 4294967295.0;
      minI = 0;
      maxI = 4294967295;
      break;
    default:
      break;
  }
  const t = Math.trunc(x);
  if (t <= minF) return minI;
  if (t >= maxF) return maxI;
  return t as i64;
}

function derefType(typing: Ref<Typing>, t: Type | undefined): Type | undefined {
  if (t === undefined || typeof t === "string") return t;
  const r = typing.rec(t);
  return r.kind === "ref" ? r.to : t;
}

function isMutRef(typing: Ref<Typing>, t: Type | undefined): boolean {
  if (t === undefined || typeof t === "string") return false;
  const opt = typing.optionRef(t);
  if (opt !== undefined) return typing.rec(opt).mutable;
  const r = typing.rec(t);
  return r.kind === "ref" && r.mutable;
}

function isFixedArray(typing: Ref<Typing>, t: Type | undefined): boolean {
  const d = derefType(typing, t);
  if (d === undefined || typeof d === "string") return false;
  return typing.kindOf(d) === "fixed";
}

function isSafeToStrExpr(t: Type | undefined, e: Ref<Expr>): boolean {
  if (t === undefined) return false;
  if (t === "string" || t === "boolean" || t === "null" || t === "f64")
    return true;
  if (isInteger(t) && widthCodeOf(t) >= 0) return true;
  // `.length` on arrays and strings is always a non-negative `usize` well within `i64`.
  return (
    t === "usize" && e.kind === "member" && !e.optional && e.name === "length"
  );
}

function isSafeEqType(
  typing: Ref<Typing>,
  t: Type | undefined,
  depth: usize = 0,
): boolean {
  if (t === undefined || depth > 8) return false;
  if (t === "boolean" || t === "string" || t === "null") return true;
  if (isFloat(t)) return true;
  if (isInteger(t) && widthCodeOf(t) >= 0) return true;
  if (typeof t === "string") return false;
  const k = typing.kindOf(t);
  if (k === "array") {
    const r = typing.rec(t);
    return r.kind === "array" && isSafeEqType(typing, r.element, depth + 1);
  }
  if (k === "object") {
    for (const f of typing.fieldsOf(t)) {
      if (f.optional !== undefined || !isSafeEqType(typing, f.type, depth + 1))
        return false;
    }
    return true;
  }
  return false;
}

function isUnionOrDynOrBrand(
  typing: Ref<Typing>,
  t: Type | undefined,
): boolean {
  const d = derefType(typing, t);
  if (d === undefined || typeof d === "string") return false;
  const k = typing.kindOf(d);
  return k === "union" || k === "dyn" || k === "brand" || k === "literal";
}

// Loop patch target for `break` and `continue` statements.
type LoopPatch = {
  stmtId: usize;
  labelId: usize;
  breakPatches: usize[];
  continuePatches: usize[];
};

// Compiles a single checked `InstanceId` into a flat 4-word `BytecodeChunk`.
class BcCompiler {
  private instanceId: InstanceId;
  private code: i64[] = [];
  private spans: Span[] = [];
  private intConsts: i64[] = [];
  private floatConsts: f64[] = [];
  private strConsts: string[] = [];
  private strConstMap = new Map<string, i64>();
  private callTargets: InstanceId[] = [];
  private callTargetMap = new Map<InstanceId, i64>();
  private types: Type[] = [];
  private localSlot = new Map<LocalId, usize>();
  private numLocals: usize = 0;
  private nextTemp: usize = 0;
  private maxRegs: usize = 0;
  private handlers: BcTryHandler[] = [];
  private loops: LoopPatch[] = [];
  failed = false;

  constructor(instanceId: InstanceId) {
    this.instanceId = instanceId;
  }

  private bail(this: Mut<this>): void {
    this.failed = true;
  }

  private allocReg(this: Mut<this>): usize {
    const r = this.nextTemp;
    this.nextTemp++;
    if (this.nextTemp > this.maxRegs) this.maxRegs = this.nextTemp;
    return r;
  }

  private emit(
    this: Mut<this>,
    op: i64,
    a: i64,
    b: i64,
    c: i64,
    at: Ref<Span>,
  ): usize {
    const pc = this.code.length;
    this.code.push(op);
    this.code.push(a);
    this.code.push(b);
    this.code.push(c);
    this.spans.push({ start: at.start, end: at.end });
    return pc;
  }

  private patchJump(this: Mut<this>, pc: usize, targetPc: usize): void {
    const op = this.code[pc]!;
    if (op === OP_JMP) this.code[pc + 1] = targetPc as i64;
    else this.code[pc + 2] = targetPc as i64;
  }

  private addIntConst(this: Mut<this>, v: i64): i64 {
    const idx = this.intConsts.length as i64;
    this.intConsts.push(v);
    return idx;
  }

  private addFloatConst(this: Mut<this>, v: f64): i64 {
    const idx = this.floatConsts.length as i64;
    this.floatConsts.push(v);
    return idx;
  }

  private addStrConst(this: Mut<this>, s: string): i64 {
    const existing = this.strConstMap.get(s);
    if (existing !== undefined) return existing;
    const idx = this.strConsts.length as i64;
    this.strConsts.push(s);
    this.strConstMap.set(s, idx);
    return idx;
  }

  private addCallTarget(this: Mut<this>, id: InstanceId): i64 {
    const existing = this.callTargetMap.get(id);
    if (existing !== undefined) return existing;
    const idx = this.callTargets.length as i64;
    this.callTargets.push(id);
    this.callTargetMap.set(id, idx);
    return idx;
  }

  private addType(this: Mut<this>, t: Type): i64 {
    const idx = this.types.length as i64;
    this.types.push(t);
    return idx;
  }

  private ownType(tables: Ref<Tables>, e: Ref<Expr>): Type | undefined {
    const inst = tables.arenas.instanceOf(this.instanceId);
    const t = inst.types.get(e);
    return derefType(tables.typing, t) ?? t;
  }

  private hasComplexCoercion(tables: Ref<Tables>, e: Ref<Expr>): boolean {
    const inst = tables.arenas.instanceOf(this.instanceId);
    if (inst.dyns !== undefined && inst.dyns.has(e)) return true;
    if (inst.boxedMembers !== undefined && inst.boxedMembers.has(e))
      return true;
    if (inst.raises.getById(e.id) !== undefined) return true;
    if (inst.predicates !== undefined && inst.predicates.has(e)) return true;
    const own = inst.types.get(e);
    const target = inst.coercions.get(e);
    if (isMutRef(tables.typing, target)) return true;
    if (isFixedArray(tables.typing, own)) return true;
    if (target !== undefined && target !== own) {
      const fromD = derefType(tables.typing, own);
      const toD = derefType(tables.typing, target);
      if (fromD !== toD) {
        if (isUnionOrDynOrBrand(tables.typing, toD)) return true;
        if (isUnionOrDynOrBrand(tables.typing, fromD)) return true;
      }
    }
    return false;
  }

  // Pre-scan all local declarations in the body so every local has a dense slot `0..numLocals-1`
  // before any temporary register is allocated.
  private collectLocals(
    this: Mut<this>,
    tables: Ref<Tables>,
    list: Ref<Stmt[]>,
  ): void {
    const inst = tables.arenas.instanceOf(this.instanceId);
    for (const s of list) {
      if (s.kind === "let") {
        const local = inst.locals.get(s);
        if (local === undefined || s.declarations.length !== 1) {
          this.bail();
          return;
        }
        if (!this.localSlot.has(local)) {
          this.localSlot.set(local, this.numLocals);
          this.numLocals++;
        }
      } else if (s.kind === "block") {
        this.collectLocals(tables, s.body);
      } else if (s.kind === "if") {
        this.collectLocals(tables, s.then);
        if (s.else !== undefined) this.collectLocals(tables, s.else);
      } else if (s.kind === "while" || s.kind === "doWhile") {
        this.collectLocals(tables, s.body);
      } else if (s.kind === "for") {
        if (s.init !== undefined) this.collectLocals(tables, [s.init.clone()]);
        this.collectLocals(tables, s.body);
      } else if (s.kind === "forOf") {
        if (s.mutable === true) {
          this.bail();
          return;
        }
        const local = inst.locals.getById(s.left.id);
        if (local === undefined) {
          this.bail();
          return;
        }
        if (!this.localSlot.has(local)) {
          this.localSlot.set(local, this.numLocals);
          this.numLocals++;
        }
        this.collectLocals(tables, s.body);
      } else if (s.kind === "switch") {
        for (const c of s.cases) this.collectLocals(tables, c.body);
      } else if (s.kind === "labeled") {
        this.collectLocals(tables, [s.body.clone()]);
      } else if (s.kind === "try") {
        if (s.finalizer !== undefined) {
          this.bail();
          return;
        }
        this.collectLocals(tables, s.block);
        if (s.param !== undefined) {
          const local = inst.locals.get(s);
          if (local !== undefined && !this.localSlot.has(local)) {
            this.localSlot.set(local, this.numLocals);
            this.numLocals++;
          }
        }
        if (s.handler !== undefined) this.collectLocals(tables, s.handler);
      }
      if (this.failed) return;
    }
  }

  compile(this: Mut<this>, tables: Ref<Tables>): BytecodeChunk | undefined {
    const inst = tables.arenas.instanceOf(this.instanceId);
    const body = bodyOf(tables.arenas, inst);
    if (
      body.generator === true ||
      body.async === true ||
      body.foreign === true ||
      body.rust !== undefined ||
      body.js !== undefined ||
      body.self !== undefined ||
      inst.captures !== undefined
    )
      return undefined;
    if (body.returnType !== undefined && body.returnType.kind === "predicate")
      return undefined;

    for (const p of body.params) {
      if (p.comptime === true) return undefined;
      const local = inst.locals.get(p);
      if (local === undefined) return undefined;
      const lt = tables.arenas.localOf(local).type;
      if (isMutRef(tables.typing, lt) || isFixedArray(tables.typing, lt))
        return undefined;
      this.localSlot.set(local, this.numLocals);
      this.numLocals++;
    }

    const stmts = statementsOf(tables.arenas, inst);
    this.collectLocals(tables, stmts);
    if (this.failed) return undefined;

    this.nextTemp = this.numLocals;
    this.maxRegs = this.numLocals;

    this.compileStmts(tables, stmts);
    if (this.failed) return undefined;

    const endSpan: Span = { start: body.start, end: body.end };
    this.emit(OP_RET_VOID, 0, 0, 0, endSpan);

    return {
      code: this.code.clone(),
      spans: this.spans.clone(),
      intConsts: this.intConsts.clone(),
      floatConsts: this.floatConsts.clone(),
      strConsts: this.strConsts.clone(),
      callTargets: this.callTargets.clone(),
      types: this.types.clone(),
      paramCount: body.params.length,
      numLocals: this.numLocals,
      numRegs: this.maxRegs,
      handlers: this.handlers.clone(),
    };
  }

  private compileStmts(
    this: Mut<this>,
    tables: Ref<Tables>,
    list: Ref<Stmt[]>,
  ): void {
    for (const s of list) {
      this.compileStmt(tables, s, 0);
      if (this.failed) return;
    }
  }

  private compileStmt(
    this: Mut<this>,
    tables: Ref<Tables>,
    s: Ref<Stmt>,
    labelId: usize,
  ): void {
    const savedTemp = this.nextTemp;
    this.compileStmtInner(tables, s, labelId, savedTemp);
    this.nextTemp = savedTemp;
  }

  private compileStmtInner(
    this: Mut<this>,
    tables: Ref<Tables>,
    s: Ref<Stmt>,
    labelId: usize,
    savedTemp: usize,
  ): void {
    const inst = tables.arenas.instanceOf(this.instanceId);
    switch (s.kind) {
      case "empty":
      case "debugger":
        return;
      case "expr": {
        const tmp = this.allocReg();
        this.compileExpr(tables, s.expr, tmp);
        return;
      }
      case "let": {
        const local = inst.locals.get(s);
        if (local === undefined || s.declarations.length !== 1) {
          this.bail();
          return;
        }
        const slot = this.localSlot.get(local)!;
        if (s.declarations[0]!.init !== undefined)
          this.compileExpr(tables, s.declarations[0]!.init!, slot);
        else this.emit(OP_LOAD_NULL, slot as i64, 0, 0, s);
        return;
      }
      case "return": {
        if (s.value !== undefined) {
          const tmp = this.allocReg();
          this.compileExpr(tables, s.value, tmp);
          this.emit(OP_RET, tmp as i64, 0, 0, s);
        } else {
          this.emit(OP_RET_VOID, 0, 0, 0, s);
        }
        return;
      }
      case "block":
        this.compileStmts(tables, s.body);
        return;
      case "if": {
        if (s.cond.kind === "matchesPattern") {
          this.bail();
          return;
        }
        const condReg = this.allocReg();
        this.compileExpr(tables, s.cond, condReg);
        const jmpFalse = this.emit(OP_JMP_IF_FALSE, condReg as i64, 0, 0, s);
        this.nextTemp = savedTemp;
        this.compileStmts(tables, s.then);
        if (s.else !== undefined) {
          const jmpEnd = this.emit(OP_JMP, 0, 0, 0, s);
          this.patchJump(jmpFalse, this.code.length);
          this.compileStmts(tables, s.else);
          this.patchJump(jmpEnd, this.code.length);
        } else {
          this.patchJump(jmpFalse, this.code.length);
        }
        return;
      }
      case "while": {
        const loopStart = this.code.length;
        const condReg = this.allocReg();
        this.compileExpr(tables, s.cond, condReg);
        const jmpExit = this.emit(OP_JMP_IF_FALSE, condReg as i64, 0, 0, s);
        this.nextTemp = savedTemp;
        this.loops.push({
          stmtId: s.id,
          labelId,
          breakPatches: [jmpExit],
          continuePatches: [],
        });
        this.compileStmts(tables, s.body);
        this.emit(OP_JMP, loopStart as i64, 0, 0, s);
        const exitPc = this.code.length;
        const loop = this.loops.pop()!;
        for (const p of loop.breakPatches) this.patchJump(p, exitPc);
        for (const p of loop.continuePatches) this.patchJump(p, loopStart);
        return;
      }
      case "doWhile": {
        const bodyStart = this.code.length;
        this.loops.push({
          stmtId: s.id,
          labelId,
          breakPatches: [],
          continuePatches: [],
        });
        this.compileStmts(tables, s.body);
        const condStart = this.code.length;
        const condReg = this.allocReg();
        this.compileExpr(tables, s.cond, condReg);
        this.emit(OP_JMP_IF_TRUE, condReg as i64, bodyStart as i64, 0, s);
        const exitPc = this.code.length;
        const loop = this.loops.pop()!;
        for (const p of loop.breakPatches) this.patchJump(p, exitPc);
        for (const p of loop.continuePatches) this.patchJump(p, condStart);
        return;
      }
      case "for": {
        if (s.init !== undefined) this.compileStmt(tables, s.init, 0);
        if (this.failed) return;
        const testStart = this.code.length;
        let breakPatches: usize[] = [];
        if (s.test !== undefined) {
          const condReg = this.allocReg();
          this.compileExpr(tables, s.test, condReg);
          const jmpExit = this.emit(OP_JMP_IF_FALSE, condReg as i64, 0, 0, s);
          breakPatches.push(jmpExit);
          this.nextTemp = savedTemp;
        }
        this.loops.push({
          stmtId: s.id,
          labelId,
          breakPatches,
          continuePatches: [],
        });
        this.compileStmts(tables, s.body);
        const updateStart = this.code.length;
        if (s.update !== undefined) {
          if (s.update.kind === "sequence") {
            for (const part of s.update.exprs) {
              const tmp = this.allocReg();
              this.compileExpr(tables, part, tmp);
              this.nextTemp = savedTemp;
            }
          } else {
            const tmp = this.allocReg();
            this.compileExpr(tables, s.update, tmp);
            this.nextTemp = savedTemp;
          }
        }
        this.emit(OP_JMP, testStart as i64, 0, 0, s);
        const exitPc = this.code.length;
        const loop = this.loops.pop()!;
        for (const p of loop.breakPatches) this.patchJump(p, exitPc);
        for (const p of loop.continuePatches) this.patchJump(p, updateStart);
        return;
      }
      case "forOf": {
        if (s.mutable === true) {
          this.bail();
          return;
        }
        const rightType = this.ownType(tables, s.right);
        if (
          rightType === undefined ||
          typeof rightType === "string" ||
          tables.typing.kindOf(rightType) !== "array"
        ) {
          this.bail();
          return;
        }
        const local = inst.locals.getById(s.left.id);
        if (local === undefined) {
          this.bail();
          return;
        }
        const localReg = this.localSlot.get(local)!;
        const arrReg = this.allocReg();
        const lenReg = this.allocReg();
        const idxReg = this.allocReg();
        const condReg = this.allocReg();
        this.compileExpr(tables, s.right, arrReg);
        this.emit(OP_ARR_LEN, lenReg as i64, arrReg as i64, 0, s);
        const zeroIdx = this.addIntConst(0);
        this.emit(OP_LOAD_INT, idxReg as i64, zeroIdx, 0, s);
        const headerPc = this.code.length;
        this.emit(OP_LT_I64, condReg as i64, idxReg as i64, lenReg as i64, s);
        const jmpExit = this.emit(OP_JMP_IF_FALSE, condReg as i64, 0, 0, s);
        this.emit(OP_ARR_GET, localReg as i64, arrReg as i64, idxReg as i64, s);
        this.loops.push({
          stmtId: s.id,
          labelId,
          breakPatches: [jmpExit],
          continuePatches: [],
        });
        this.compileStmts(tables, s.body);
        const incPc = this.code.length;
        this.emit(OP_INC_I64, idxReg as i64, 0, 0, s);
        this.emit(OP_JMP, headerPc as i64, 0, 0, s);
        const exitPc = this.code.length;
        const loop = this.loops.pop()!;
        for (const p of loop.breakPatches) this.patchJump(p, exitPc);
        for (const p of loop.continuePatches) this.patchJump(p, incPc);
        return;
      }
      case "switch": {
        const discType = this.ownType(tables, s.discriminant);
        if (!isSafeEqType(tables.typing, discType)) {
          this.bail();
          return;
        }
        const discReg = this.allocReg();
        this.compileExpr(tables, s.discriminant, discReg);
        const isIntDisc =
          discType !== undefined &&
          isInteger(discType) &&
          widthCodeOf(discType) >= 0;
        let caseBodyPatches: [usize, usize][] = [];
        let defaultIdx: i64 = -1;
        for (let i: usize = 0; i < s.cases.length; i++) {
          if (s.cases[i]!.test === undefined) {
            defaultIdx = i as i64;
            continue;
          }
          const testType = this.ownType(tables, s.cases[i]!.test!);
          if (!isSafeEqType(tables.typing, testType)) {
            this.bail();
            return;
          }
          const testReg = this.allocReg();
          const eqReg = this.allocReg();
          this.compileExpr(tables, s.cases[i]!.test!, testReg);
          this.emit(
            isIntDisc ? OP_EQ_I64 : OP_EQ_GEN,
            eqReg as i64,
            discReg as i64,
            testReg as i64,
            s,
          );
          const jmp = this.emit(OP_JMP_IF_TRUE, eqReg as i64, 0, 0, s);
          caseBodyPatches.push([i, jmp]);
        }
        const jmpDefaultOrEnd = this.emit(OP_JMP, 0, 0, 0, s);
        this.loops.push({
          stmtId: s.id,
          labelId,
          breakPatches: [],
          continuePatches: [],
        });
        let casePcs: usize[] = [];
        for (let i: usize = 0; i < s.cases.length; i++) {
          casePcs.push(this.code.length);
          this.compileStmts(tables, s.cases[i]!.body);
        }
        const exitPc = this.code.length;
        const sw = this.loops.pop()!;
        for (const [ci, jmp] of caseBodyPatches)
          this.patchJump(jmp, casePcs[ci]!);
        if (defaultIdx >= 0)
          this.patchJump(jmpDefaultOrEnd, casePcs[defaultIdx as usize]!);
        else this.patchJump(jmpDefaultOrEnd, exitPc);
        for (const p of sw.breakPatches) this.patchJump(p, exitPc);
        return;
      }
      case "break":
      case "continue": {
        const target = inst.jumps.get(s);
        if (target === undefined) {
          this.bail();
          return;
        }
        const targetId = target.id;
        let found = false;
        for (let i = this.loops.length; i > 0; i--) {
          if (
            this.loops[i - 1]!.stmtId === targetId ||
            this.loops[i - 1]!.labelId === targetId
          ) {
            const jmp = this.emit(OP_JMP, 0, 0, 0, s);
            if (s.kind === "break") this.loops[i - 1]!.breakPatches.push(jmp);
            else this.loops[i - 1]!.continuePatches.push(jmp);
            found = true;
            break;
          }
        }
        if (!found) this.bail();
        return;
      }
      case "labeled":
        this.compileStmt(tables, s.body, s.id);
        return;
      case "throw": {
        if (inst.raises.getById(s.id) !== undefined) {
          this.bail();
          return;
        }
        const valReg = this.allocReg();
        this.compileExpr(tables, s.value, valReg);
        this.emit(OP_THROW, valReg as i64, 0, 0, s);
        return;
      }
      case "try": {
        if (s.finalizer !== undefined || s.handler === undefined) {
          this.bail();
          return;
        }
        const tryStart = this.code.length;
        this.compileStmts(tables, s.block);
        const tryEnd = this.code.length;
        const jmpAfter = this.emit(OP_JMP, 0, 0, 0, s);
        const catchPc = this.code.length;
        let catchReg: i64 = -1;
        if (s.param !== undefined) {
          const local = inst.locals.get(s);
          if (local !== undefined) catchReg = this.localSlot.get(local)! as i64;
        }
        // Record handler after inner try blocks so inner handlers appear earlier in `handlers`.
        this.handlers.push({ tryStart, tryEnd, catchPc, catchReg });
        this.compileStmts(tables, s.handler);
        this.patchJump(jmpAfter, this.code.length);
        return;
      }
      default:
        this.bail();
        return;
    }
  }

  private compileExpr(
    this: Mut<this>,
    tables: Ref<Tables>,
    e: Ref<Expr>,
    dst: usize,
  ): void {
    if (this.failed) return;
    if (this.hasComplexCoercion(tables, e)) {
      this.bail();
      return;
    }
    const savedTemp = this.nextTemp;
    this.compileExprInner(tables, e, dst, savedTemp);
    this.nextTemp = savedTemp;
  }

  private compileExprInner(
    this: Mut<this>,
    tables: Ref<Tables>,
    e: Ref<Expr>,
    dst: usize,
    savedTemp: usize,
  ): void {
    const inst = tables.arenas.instanceOf(this.instanceId);
    const own = this.ownType(tables, e) ?? "void";

    switch (e.kind) {
      case "int": {
        if (isFloat(own)) {
          const f = Number(e.value.toString())!;
          const idx = this.addFloatConst(own === "f32" ? fround(f) : f);
          this.emit(OP_LOAD_FLOAT, dst as i64, idx, 0, e);
        } else {
          const v = bigintToI64(e.value);
          const okWidth =
            widthCodeOf(own) >= 0 || (own === "usize" && v !== undefined && v >= 0);
          if (v === undefined || !okWidth) {
            this.bail();
            return;
          }
          const idx = this.addIntConst(v);
          this.emit(OP_LOAD_INT, dst as i64, idx, 0, e);
        }
        return;
      }
      case "float": {
        const idx = this.addFloatConst(
          own === "f32" ? fround(e.value) : e.value,
        );
        this.emit(OP_LOAD_FLOAT, dst as i64, idx, 0, e);
        return;
      }
      case "bool":
        this.emit(OP_LOAD_BOOL, dst as i64, e.value ? 1 : 0, 0, e);
        return;
      case "string": {
        const idx = this.addStrConst(e.value);
        this.emit(OP_LOAD_STR, dst as i64, idx, 0, e);
        return;
      }
      case "null":
        this.emit(OP_LOAD_NULL, dst as i64, 0, 0, e);
        return;
      case "ident": {
        const read = inst.calls.get(e);
        if (
          read !== undefined &&
          bodyOf(tables.arenas, tables.arenas.instanceOf(read)).comptime ===
            "const"
        ) {
          if (own === "usize" || own === "u64") {
            this.bail();
            return;
          }
          const tIdx = this.addCallTarget(read);
          this.emit(OP_LOAD_CONST, dst as i64, tIdx, 0, e);
          return;
        }
        const local = inst.locals.get(e);
        if (local === undefined && e.name === "undefined") {
          this.emit(OP_LOAD_NULL, dst as i64, 0, 0, e);
          return;
        }
        if (local === undefined) {
          this.bail();
          return;
        }
        const slot = this.localSlot.get(local);
        if (slot === undefined) {
          this.bail();
          return;
        }
        if (slot !== dst) this.emit(OP_MOV, dst as i64, slot as i64, 0, e);
        return;
      }
      case "unary": {
        if (e.op === "!") {
          const src = this.allocReg();
          this.compileExpr(tables, e.operand, src);
          this.emit(OP_NOT, dst as i64, src as i64, 0, e);
        } else if (e.op === "-") {
          const src = this.allocReg();
          this.compileExpr(tables, e.operand, src);
          if (isFloat(own)) {
            this.emit(OP_NEG_F64, dst as i64, src as i64, 0, e);
            if (own === "f32")
              this.emit(OP_FROUND, dst as i64, dst as i64, 0, e);
          } else {
            const w = widthCodeOf(own);
            if (w < 0) {
              this.bail();
              return;
            }
            this.emit(OP_NEG_I64, dst as i64, src as i64, 0, e);
            if (w !== W_I64)
              this.emit(OP_CHECK_RANGE, dst as i64, w, VERB_NEG, e);
          }
        } else if (e.op === "+") {
          this.compileExpr(tables, e.operand, dst);
        } else if (e.op === "~") {
          const w = widthCodeOf(own);
          if (w < 0) {
            this.bail();
            return;
          }
          const src = this.allocReg();
          this.compileExpr(tables, e.operand, src);
          this.emit(OP_BITNOT_I64, dst as i64, src as i64, 0, e);
          if (w !== W_I64) this.emit(OP_WRAP_INT, dst as i64, dst as i64, w, e);
        } else {
          this.bail();
        }
        return;
      }
      case "binary":
        this.compileBinary(tables, e, dst, own);
        return;
      case "conditional": {
        const condReg = this.allocReg();
        this.compileExpr(tables, e.cond, condReg);
        const jmpFalse = this.emit(OP_JMP_IF_FALSE, condReg as i64, 0, 0, e);
        this.nextTemp = savedTemp;
        this.compileExpr(tables, e.then, dst);
        const jmpEnd = this.emit(OP_JMP, 0, 0, 0, e);
        this.patchJump(jmpFalse, this.code.length);
        this.compileExpr(tables, e.else, dst);
        this.patchJump(jmpEnd, this.code.length);
        return;
      }
      case "assign":
        this.compileAssign(tables, e, dst);
        return;
      case "update": {
        if (e.operand.kind !== "ident") {
          this.bail();
          return;
        }
        const local = inst.locals.get(e.operand);
        if (local === undefined) {
          this.bail();
          return;
        }
        const slot = this.localSlot.get(local);
        if (slot === undefined) {
          this.bail();
          return;
        }
        const opType = this.ownType(tables, e.operand) ?? "i64";
        const w = widthCodeOf(opType);
        if (w < 0) {
          this.bail();
          return;
        }
        if (!e.prefix && dst !== slot)
          this.emit(OP_MOV, dst as i64, slot as i64, 0, e);
        this.emit(e.op === "++" ? OP_INC_I64 : OP_DEC_I64, slot as i64, 0, 0, e);
        if (w !== W_I64)
          this.emit(
            OP_CHECK_RANGE,
            slot as i64,
            w,
            e.op === "++" ? VERB_ADD : VERB_SUB,
            e,
          );
        if (e.prefix && dst !== slot)
          this.emit(OP_MOV, dst as i64, slot as i64, 0, e);
        return;
      }
      case "array": {
        this.emit(OP_ARR_NEW, dst as i64, 0, 0, e);
        for (const elem of e.elements) {
          if (elem === undefined || elem.kind === "spread") {
            this.bail();
            return;
          }
          const valReg = this.allocReg();
          this.compileExpr(tables, elem, valReg);
          this.emit(OP_ARR_PUSH, dst as i64, valReg as i64, 0, e);
          this.nextTemp = savedTemp;
        }
        return;
      }
      case "object": {
        if (typeof own === "string") {
          this.bail();
          return;
        }
        const tIdx = this.addType(own);
        this.emit(OP_OBJ_NEW, dst as i64, tIdx, 0, e);
        for (const p of e.props) {
          if (p.kind === "property" && typeof p.key === "string") {
            const rawField = tables.typing.field(own, p.key)?.type;
            if (
              rawField !== undefined &&
              isUnionOrDynOrBrand(tables.typing, rawField)
            ) {
              this.bail();
              return;
            }
            const valReg = this.allocReg();
            this.compileExpr(tables, p.value, valReg);
            const kIdx = this.addStrConst(p.key);
            this.emit(OP_OBJ_SET, dst as i64, kIdx, valReg as i64, p);
            this.nextTemp = savedTemp;
          } else if (p.kind === "shorthand") {
            const local = inst.locals.get(p);
            if (local === undefined) {
              this.bail();
              return;
            }
            const slot = this.localSlot.get(local);
            if (slot === undefined) {
              this.bail();
              return;
            }
            const rawField = tables.typing.field(own, p.name)?.type;
            if (
              rawField !== undefined &&
              isUnionOrDynOrBrand(tables.typing, rawField)
            ) {
              this.bail();
              return;
            }
            const kIdx = this.addStrConst(p.name);
            this.emit(OP_OBJ_SET, dst as i64, kIdx, slot as i64, p);
          } else {
            this.bail();
            return;
          }
        }
        return;
      }
      case "member": {
        if (e.optional || inst.calls.get(e) !== undefined) {
          this.bail();
          return;
        }
        const objType = this.ownType(tables, e.object);
        if (objType === undefined) {
          this.bail();
          return;
        }
        if (
          e.name === "length" &&
          category(tables.typing, objType) === "string"
        ) {
          const objReg = this.allocReg();
          this.compileExpr(tables, e.object, objReg);
          this.emit(OP_STR_LEN, dst as i64, objReg as i64, 0, e);
          return;
        }
        if (
          e.name === "length" &&
          typeof objType !== "string" &&
          tables.typing.kindOf(objType) === "array"
        ) {
          const objReg = this.allocReg();
          this.compileExpr(tables, e.object, objReg);
          this.emit(OP_ARR_LEN, dst as i64, objReg as i64, 0, e);
          return;
        }
        if (
          typeof objType !== "string" &&
          (tables.typing.kindOf(objType) === "object" ||
            tables.typing.kindOf(objType) === "class")
        ) {
          const objReg = this.allocReg();
          this.compileExpr(tables, e.object, objReg);
          const kIdx = this.addStrConst(e.name);
          this.emit(OP_OBJ_GET, dst as i64, objReg as i64, kIdx, e);
          return;
        }
        this.bail();
        return;
      }
      case "index": {
        if (e.optional || tables.restStarts.has(e.object)) {
          this.bail();
          return;
        }
        const objType = this.ownType(tables, e.object);
        if (objType === undefined) {
          this.bail();
          return;
        }
        const objReg = this.allocReg();
        const idxReg = this.allocReg();
        this.compileExpr(tables, e.object, objReg);
        this.compileExpr(tables, e.index, idxReg);
        if (category(tables.typing, objType) === "string") {
          this.emit(OP_STR_INDEX, dst as i64, objReg as i64, idxReg as i64, e);
        } else if (
          typeof objType !== "string" &&
          tables.typing.kindOf(objType) === "array"
        ) {
          this.emit(OP_ARR_GET, dst as i64, objReg as i64, idxReg as i64, e);
        } else {
          this.bail();
        }
        return;
      }
      case "template": {
        const firstIdx = this.addStrConst(e.quasis[0]!);
        this.emit(OP_LOAD_STR, dst as i64, firstIdx, 0, e);
        for (let i: usize = 0; i < e.exprs.length; i++) {
          if (
            !isSafeToStrExpr(
              this.ownType(tables, e.exprs[i]!),
              e.exprs[i]!,
            )
          ) {
            this.bail();
            return;
          }
          const valReg = this.allocReg();
          const strReg = this.allocReg();
          this.compileExpr(tables, e.exprs[i]!, valReg);
          this.emit(OP_TO_STR, strReg as i64, valReg as i64, 0, e);
          this.emit(OP_STR_CONCAT, dst as i64, dst as i64, strReg as i64, e);
          const tail = e.quasis[i + 1]!;
          if (tail.length > 0) {
            const tailReg = this.allocReg();
            const tailIdx = this.addStrConst(tail);
            this.emit(OP_LOAD_STR, tailReg as i64, tailIdx, 0, e);
            this.emit(OP_STR_CONCAT, dst as i64, dst as i64, tailReg as i64, e);
          }
          this.nextTemp = savedTemp;
        }
        return;
      }
      case "satisfies":
        this.compileExpr(tables, e.expr, dst);
        return;
      case "nonNull": {
        if (e.narrows !== undefined) {
          this.bail();
          return;
        }
        if (redundantBang(e)) {
          this.compileExpr(tables, e.expr, dst);
        } else {
          const src = this.allocReg();
          this.compileExpr(tables, e.expr, src);
          this.emit(OP_NON_NULL, dst as i64, src as i64, 0, e);
        }
        return;
      }
      case "as": {
        if (
          (inst.refinedAs !== undefined && inst.refinedAs.has(e)) ||
          tables.numericAs.has(e)
        ) {
          this.bail();
          return;
        }
        const fromType = this.ownType(tables, e.expr);
        if (
          fromType === undefined ||
          isUnionOrDynOrBrand(tables.typing, fromType) ||
          isUnionOrDynOrBrand(tables.typing, own)
        ) {
          this.bail();
          return;
        }
        const src = this.allocReg();
        this.compileExpr(tables, e.expr, src);
        if (isFloat(own) && isInteger(fromType) && widthCodeOf(fromType) >= 0) {
          this.emit(
            OP_INT_TO_FLOAT,
            dst as i64,
            src as i64,
            own === "f32" ? 1 : 0,
            e,
          );
        } else if (isFloat(own) && isFloat(fromType)) {
          if (own === "f32") this.emit(OP_FROUND, dst as i64, src as i64, 0, e);
          else if (dst !== src) this.emit(OP_MOV, dst as i64, src as i64, 0, e);
        } else if (
          isInteger(own) &&
          widthCodeOf(own) >= 0 &&
          isFloat(fromType)
        ) {
          this.emit(
            OP_FLOAT_TO_INT,
            dst as i64,
            src as i64,
            widthCodeOf(own),
            e,
          );
        } else if (
          isInteger(own) &&
          widthCodeOf(own) >= 0 &&
          isInteger(fromType) &&
          widthCodeOf(fromType) >= 0
        ) {
          this.emit(OP_WRAP_INT, dst as i64, src as i64, widthCodeOf(own), e);
        } else {
          this.bail();
        }
        return;
      }
      case "call":
        this.compileCall(tables, e, dst);
        return;
      case "throw": {
        if (inst.raises.getById(e.id) !== undefined) {
          this.bail();
          return;
        }
        const valReg = this.allocReg();
        this.compileExpr(tables, e.value, valReg);
        this.emit(OP_THROW, valReg as i64, 0, 0, e);
        return;
      }
      default:
        this.bail();
        return;
    }
  }

  private compileBinary(
    this: Mut<this>,
    tables: Ref<Tables>,
    e: Ref<Extract<Expr, { kind: "binary" }>>,
    dst: usize,
    own: Type,
  ): void {
    const inst = tables.arenas.instanceOf(this.instanceId);
    if (inst.newTargets !== undefined && inst.newTargets.has(e)) {
      this.bail();
      return;
    }
    if (e.op === "in" || e.op === "instanceof") {
      this.bail();
      return;
    }
    const savedTemp = this.nextTemp;
    if (e.op === "&&") {
      this.compileExpr(tables, e.left, dst);
      const jmpFalse = this.emit(OP_JMP_IF_FALSE, dst as i64, 0, 0, e);
      this.compileExpr(tables, e.right, dst);
      this.patchJump(jmpFalse, this.code.length);
      return;
    }
    if (e.op === "||") {
      this.compileExpr(tables, e.left, dst);
      const jmpTrue = this.emit(OP_JMP_IF_TRUE, dst as i64, 0, 0, e);
      this.compileExpr(tables, e.right, dst);
      this.patchJump(jmpTrue, this.code.length);
      return;
    }
    if (e.op === "??") {
      this.compileExpr(tables, e.left, dst);
      const jmpNotNull = this.emit(OP_JMP_IF_NOT_NULL, dst as i64, 0, 0, e);
      this.compileExpr(tables, e.right, dst);
      this.patchJump(jmpNotNull, this.code.length);
      return;
    }

    const lhs = this.allocReg();
    const rhs = this.allocReg();
    this.compileExpr(tables, e.left, lhs);
    this.compileExpr(tables, e.right, rhs);

    if (e.op === "===" || e.op === "!==") {
      if (tables.sameValues.has(e) || tables.sameZeros.has(e)) {
        this.bail();
        return;
      }
      const lt = this.ownType(tables, e.left);
      const rt = this.ownType(tables, e.right);
      if (
        !isSafeEqType(tables.typing, lt) ||
        !isSafeEqType(tables.typing, rt)
      ) {
        this.bail();
        return;
      }
      if (
        lt !== undefined &&
        rt !== undefined &&
        isInteger(lt) &&
        isInteger(rt) &&
        widthCodeOf(lt) >= 0 &&
        widthCodeOf(rt) >= 0
      ) {
        this.emit(
          e.op === "===" ? OP_EQ_I64 : OP_NE_I64,
          dst as i64,
          lhs as i64,
          rhs as i64,
          e,
        );
      } else {
        this.emit(
          e.op === "===" ? OP_EQ_GEN : OP_NE_GEN,
          dst as i64,
          lhs as i64,
          rhs as i64,
          e,
        );
      }
      this.nextTemp = savedTemp;
      return;
    }

    if (e.op === "<" || e.op === "<=" || e.op === ">" || e.op === ">=") {
      const lt = this.ownType(tables, e.left);
      const rt = this.ownType(tables, e.right);
      if (
        lt !== undefined &&
        rt !== undefined &&
        isInteger(lt) &&
        isInteger(rt) &&
        widthCodeOf(lt) >= 0 &&
        widthCodeOf(rt) >= 0
      ) {
        const op =
          e.op === "<"
            ? OP_LT_I64
            : e.op === "<="
              ? OP_LE_I64
              : e.op === ">"
                ? OP_GT_I64
                : OP_GE_I64;
        this.emit(op, dst as i64, lhs as i64, rhs as i64, e);
      } else if (
        lt !== undefined &&
        rt !== undefined &&
        isFloat(lt) &&
        isFloat(rt)
      ) {
        const op =
          e.op === "<"
            ? OP_LT_F64
            : e.op === "<="
              ? OP_LE_F64
              : e.op === ">"
                ? OP_GT_F64
                : OP_GE_F64;
        this.emit(op, dst as i64, lhs as i64, rhs as i64, e);
      } else if (lt !== undefined && category(tables.typing, lt) === "string") {
        const sub =
          e.op === "<"
            ? CMP_LT
            : e.op === "<="
              ? CMP_LE
              : e.op === ">"
                ? CMP_GT
                : CMP_GE;
        this.emit(
          OP_CMP_STR,
          dst as i64,
          lhs as i64,
          ((rhs as i64) << 4) | sub,
          e,
        );
      } else {
        this.bail();
      }
      this.nextTemp = savedTemp;
      return;
    }

    if (e.op === "+" && category(tables.typing, own) === "string") {
      if (
        !isSafeToStrExpr(this.ownType(tables, e.left), e.left) ||
        !isSafeToStrExpr(this.ownType(tables, e.right), e.right)
      ) {
        this.bail();
        return;
      }
      const lStr = this.allocReg();
      const rStr = this.allocReg();
      this.emit(OP_TO_STR, lStr as i64, lhs as i64, 0, e);
      this.emit(OP_TO_STR, rStr as i64, rhs as i64, 0, e);
      this.emit(OP_STR_CONCAT, dst as i64, lStr as i64, rStr as i64, e);
      this.nextTemp = savedTemp;
      return;
    }

    if (isFloat(own)) {
      const op =
        e.op === "+"
          ? OP_ADD_F64
          : e.op === "-"
            ? OP_SUB_F64
            : e.op === "*"
              ? OP_MUL_F64
              : e.op === "/"
                ? OP_DIV_F64
                : e.op === "%"
                  ? OP_MOD_F64
                  : e.op === "**"
                    ? OP_POW_F64
                    : -1;
      if (op < 0) {
        this.bail();
        return;
      }
      this.emit(op, dst as i64, lhs as i64, rhs as i64, e);
      if (own === "f32") this.emit(OP_FROUND, dst as i64, dst as i64, 0, e);
      this.nextTemp = savedTemp;
      return;
    }

    const w = widthCodeOf(own);
    if (w < 0) {
      this.bail();
      return;
    }
    this.emitIntBinOp(e.op, dst, lhs, rhs, w, e);
    this.nextTemp = savedTemp;
  }

  private emitIntBinOp(
    this: Mut<this>,
    opStr: string,
    dst: usize,
    lhs: usize,
    rhs: usize,
    w: i64,
    at: Ref<Span>,
  ): void {
    switch (opStr) {
      case "+":
        this.emit(OP_ADD_I64, dst as i64, lhs as i64, rhs as i64, at);
        if (w !== W_I64) this.emit(OP_CHECK_RANGE, dst as i64, w, VERB_ADD, at);
        return;
      case "-":
        this.emit(OP_SUB_I64, dst as i64, lhs as i64, rhs as i64, at);
        if (w !== W_I64) this.emit(OP_CHECK_RANGE, dst as i64, w, VERB_SUB, at);
        return;
      case "*":
        this.emit(OP_MUL_I64, dst as i64, lhs as i64, rhs as i64, at);
        if (w !== W_I64) this.emit(OP_CHECK_RANGE, dst as i64, w, VERB_MUL, at);
        return;
      case "/":
        this.emit(OP_DIV_I64, dst as i64, lhs as i64, rhs as i64, at);
        if (w !== W_I64) this.emit(OP_CHECK_RANGE, dst as i64, w, VERB_DIV, at);
        return;
      case "%":
        if (w === W_I8 || w === W_I16 || w === W_I32)
          this.emit(OP_CHECK_REM_OVF, lhs as i64, rhs as i64, w, at);
        this.emit(OP_MOD_I64, dst as i64, lhs as i64, rhs as i64, at);
        return;
      case "**":
        if (w !== W_I64) {
          this.bail();
          return;
        }
        this.emit(OP_POW_I64, dst as i64, lhs as i64, rhs as i64, at);
        return;
      case "&":
        this.emit(OP_BITAND_I64, dst as i64, lhs as i64, rhs as i64, at);
        if (w !== W_I64) this.emit(OP_WRAP_INT, dst as i64, dst as i64, w, at);
        return;
      case "|":
        this.emit(OP_BITOR_I64, dst as i64, lhs as i64, rhs as i64, at);
        if (w !== W_I64) this.emit(OP_WRAP_INT, dst as i64, dst as i64, w, at);
        return;
      case "^":
        this.emit(OP_BITXOR_I64, dst as i64, lhs as i64, rhs as i64, at);
        if (w !== W_I64) this.emit(OP_WRAP_INT, dst as i64, dst as i64, w, at);
        return;
      case "<<":
        if (w !== W_I64) {
          this.bail();
          return;
        }
        this.emit(OP_SHL_I64, dst as i64, lhs as i64, rhs as i64, at);
        return;
      case ">>":
        if (w !== W_I64) {
          this.bail();
          return;
        }
        this.emit(OP_SHR_I64, dst as i64, lhs as i64, rhs as i64, at);
        return;
      case ">>>":
        if (w !== W_I64) {
          this.bail();
          return;
        }
        this.emit(OP_USHR_I64, dst as i64, lhs as i64, rhs as i64, at);
        return;
      default:
        this.bail();
        return;
    }
  }

  private compileAssign(
    this: Mut<this>,
    tables: Ref<Tables>,
    e: Ref<Extract<Expr, { kind: "assign" }>>,
    dst: usize,
  ): void {
    const inst = tables.arenas.instanceOf(this.instanceId);
    const savedTemp = this.nextTemp;
    if (e.target.kind === "ident") {
      const local = inst.locals.get(e.target);
      if (local === undefined) {
        this.bail();
        return;
      }
      const slot = this.localSlot.get(local);
      if (slot === undefined) {
        this.bail();
        return;
      }
      if (e.op === "=") {
        this.compileExpr(tables, e.value, slot);
        if (dst !== slot) this.emit(OP_MOV, dst as i64, slot as i64, 0, e);
        return;
      }
      const baseOp = e.op.slice(0, -1);
      if (baseOp === "&&" || baseOp === "||" || baseOp === "??") {
        this.bail();
        return;
      }
      const rhs = this.allocReg();
      this.compileExpr(tables, e.value, rhs);
      const tType = this.ownType(tables, e.target) ?? "void";
      if (baseOp === "+" && category(tables.typing, tType) === "string") {
        if (!isSafeToStrExpr(this.ownType(tables, e.value), e.value)) {
          this.bail();
          return;
        }
        const rStr = this.allocReg();
        this.emit(OP_TO_STR, rStr as i64, rhs as i64, 0, e);
        this.emit(OP_STR_CONCAT, slot as i64, slot as i64, rStr as i64, e);
      } else if (isFloat(tType)) {
        const op =
          baseOp === "+"
            ? OP_ADD_F64
            : baseOp === "-"
              ? OP_SUB_F64
              : baseOp === "*"
                ? OP_MUL_F64
                : baseOp === "/"
                  ? OP_DIV_F64
                  : baseOp === "%"
                    ? OP_MOD_F64
                    : -1;
        if (op < 0) {
          this.bail();
          return;
        }
        this.emit(op, slot as i64, slot as i64, rhs as i64, e);
        if (tType === "f32")
          this.emit(OP_FROUND, slot as i64, slot as i64, 0, e);
      } else {
        const w = widthCodeOf(tType);
        if (w < 0) {
          this.bail();
          return;
        }
        this.emitIntBinOp(baseOp, slot, slot, rhs, w, e);
      }
      if (dst !== slot) this.emit(OP_MOV, dst as i64, slot as i64, 0, e);
      this.nextTemp = savedTemp;
      return;
    }

    if (e.op === "=" && e.target.kind === "index") {
      if (
        e.target.optional ||
        tables.restStarts.has(e.target.object) ||
        e.target.object.kind !== "ident"
      ) {
        this.bail();
        return;
      }
      const objLocal = inst.locals.get(e.target.object);
      if (objLocal === undefined) {
        this.bail();
        return;
      }
      const objSlot = this.localSlot.get(objLocal);
      if (objSlot === undefined) {
        this.bail();
        return;
      }
      const objType = this.ownType(tables, e.target.object);
      if (
        objType === undefined ||
        typeof objType === "string" ||
        tables.typing.kindOf(objType) !== "array"
      ) {
        this.bail();
        return;
      }
      const idxReg = this.allocReg();
      this.compileExpr(tables, e.target.index, idxReg);
      this.compileExpr(tables, e.value, dst);
      this.emit(OP_ARR_SET, objSlot as i64, idxReg as i64, dst as i64, e);
      this.nextTemp = savedTemp;
      return;
    }

    if (e.op === "=" && e.target.kind === "member") {
      if (
        e.target.optional ||
        e.target.object.kind !== "ident" ||
        inst.setters.has(e.target)
      ) {
        this.bail();
        return;
      }
      const objLocal = inst.locals.get(e.target.object);
      if (objLocal === undefined) {
        this.bail();
        return;
      }
      const objSlot = this.localSlot.get(objLocal);
      if (objSlot === undefined) {
        this.bail();
        return;
      }
      const objType = this.ownType(tables, e.target.object);
      if (
        objType === undefined ||
        typeof objType === "string" ||
        tables.typing.kindOf(objType) !== "object"
      ) {
        this.bail();
        return;
      }
      const rawField = tables.typing.field(objType, e.target.name)?.type;
      if (
        rawField !== undefined &&
        isUnionOrDynOrBrand(tables.typing, rawField)
      ) {
        this.bail();
        return;
      }
      this.compileExpr(tables, e.value, dst);
      const kIdx = this.addStrConst(e.target.name);
      this.emit(OP_OBJ_SET, objSlot as i64, kIdx, dst as i64, e);
      this.nextTemp = savedTemp;
      return;
    }

    this.bail();
  }

  private compileCall(
    this: Mut<this>,
    tables: Ref<Tables>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    dst: usize,
  ): void {
    const inst = tables.arenas.instanceOf(this.instanceId);
    const savedTemp = this.nextTemp;

    if (tables.asserts.has(e)) {
      const condReg = this.allocReg();
      this.compileExpr(tables, e.args[0]!, condReg);
      if (e.args.length > 1) {
        const msgReg = this.allocReg();
        this.compileExpr(tables, e.args[1]!, msgReg);
        this.emit(OP_ASSERT, condReg as i64, msgReg as i64, 1, e);
      } else {
        const fallback = `assertion failed: ${tables.asserts.get(e) ?? ""}`;
        const msgIdx = this.addStrConst(fallback);
        this.emit(OP_ASSERT, condReg as i64, msgIdx, 0, e);
      }
      this.emit(OP_LOAD_NULL, dst as i64, 0, 0, e);
      this.nextTemp = savedTemp;
      return;
    }

    if (e.callee.kind === "member" && !e.callee.optional) {
      const objType = this.ownType(tables, e.callee.object);
      if (
        objType !== undefined &&
        typeof objType !== "string" &&
        tables.typing.kindOf(objType) === "array"
      ) {
        if (
          e.callee.name === "push" &&
          e.args.length === 1 &&
          !tables.spreadArgs.has(e.args[0]!) &&
          e.callee.object.kind === "ident"
        ) {
          const objLocal = inst.locals.get(e.callee.object);
          const objSlot =
            objLocal !== undefined ? this.localSlot.get(objLocal) : undefined;
          if (objSlot !== undefined) {
            const valReg = this.allocReg();
            this.compileExpr(tables, e.args[0]!, valReg);
            this.emit(OP_ARR_PUSH, objSlot as i64, valReg as i64, 0, e);
            this.emit(OP_LOAD_NULL, dst as i64, 0, 0, e);
            this.nextTemp = savedTemp;
            return;
          }
        }
        if (
          e.callee.name === "pop" &&
          e.args.length === 0 &&
          e.callee.object.kind === "ident"
        ) {
          const objLocal = inst.locals.get(e.callee.object);
          const objSlot =
            objLocal !== undefined ? this.localSlot.get(objLocal) : undefined;
          if (objSlot !== undefined) {
            this.emit(OP_ARR_POP, dst as i64, objSlot as i64, 0, e);
            this.nextTemp = savedTemp;
            return;
          }
        }
        if (e.callee.name === "clone" && e.args.length === 0) {
          const objReg = this.allocReg();
          this.compileExpr(tables, e.callee.object, objReg);
          this.emit(OP_ARR_CLONE, dst as i64, objReg as i64, 0, e);
          this.nextTemp = savedTemp;
          return;
        }
      }
    }

    if (
      tables.clocks.has(e) ||
      tables.maths.has(e) ||
      tables.parses.has(e) ||
      tables.jsonCalls.has(e) ||
      tables.panics.has(e) ||
      tables.dbgTexts.has(e)
    ) {
      this.bail();
      return;
    }
    if (
      e.callee.kind === "member" &&
      e.callee.object.kind === "ident" &&
      e.callee.object.name === "console"
    ) {
      this.bail();
      return;
    }

    const target = inst.calls.get(e);
    if (target === undefined || e.callee.kind === "member") {
      this.bail();
      return;
    }
    const retType = tables.arenas.instanceOf(target).returns;
    if (retType === "usize" || retType === "u64") {
      this.bail();
      return;
    }
    for (const a of e.args) {
      if (tables.spreadArgs.has(a)) {
        this.bail();
        return;
      }
    }

    const argCount = e.args.length;
    const argStart = this.nextTemp;
    for (let i: usize = 0; i < argCount; i++) this.allocReg();
    for (let i: usize = 0; i < argCount; i++) {
      this.compileExpr(tables, e.args[i]!, argStart + i);
      if (this.failed) return;
    }
    const tIdx = this.addCallTarget(target);
    const packed = ((argStart as i64) << 16) | (argCount as i64);
    this.emit(OP_CALL_DIRECT, dst as i64, tIdx, packed, e);
    this.nextTemp = savedTemp;
  }
}

// Returns the cached `BytecodeChunk` for `instance` (or `undefined` if unsupported),
// compiling it once on first lookup and caching the result on `tables.comptimeBytecode`.
export function getOrCompileBytecode(
  tables: Mut<Tables>,
  instance: InstanceId,
): BytecodeChunk | undefined {
  if (tables.comptimeBytecode.entries.has(instance)) {
    tables.comptimeBytecode.hits++;
    const found = tables.comptimeBytecode.entries.get(instance)!;
    return found.kind === "compiled" ? found.chunk.clone() : undefined;
  }
  tables.comptimeBytecode.compiles++;
  let compiler = new BcCompiler(instance);
  const chunk = compiler.compile(tables);
  const entry: BytecodeEntry =
    chunk !== undefined
      ? { kind: "compiled", chunk: chunk.clone() }
      : { kind: "unsupported" };
  tables.comptimeBytecode.entries.set(instance, entry);
  return chunk;
}

// VM runtime state shared across a call tree.
class BcVm {
  arrays: BcVal[][] = [];
  steps: i64;
  limit: i64;
  floor: usize;
  depth: i64;
  maxDepth: i64;

  constructor(
    steps: i64,
    limit: i64,
    floor: usize,
    depth: i64,
    maxDepth: i64,
  ) {
    this.steps = steps;
    this.limit = limit;
    this.floor = floor;
    this.depth = depth;
    this.maxDepth = maxDepth;
  }

  toBc(this: Mut<this>, v: Value): BcVal {
    if (v === null || v === undefined) return { kind: "null" };
    if (typeof v === "boolean") return { kind: "bool", v };
    if (typeof v === "number") return { kind: "float", v };
    if (typeof v === "string") return { kind: "str", v };
    if (typeof v === "bigint") {
      const i = bigintToI64(v);
      return i !== undefined ? { kind: "int", v: i } : { kind: "box", v };
    }
    if (v.kind === "array") {
      const id = this.arrays.length;
      let items: BcVal[] = [];
      for (const x of v.items) items.push(this.toBc(cloneValue(x)));
      this.arrays.push(items);
      return { kind: "arr", id };
    }
    return { kind: "box", v };
  }

  toValue(v: Ref<BcVal>): Value {
    switch (v.kind) {
      case "int":
        return BigInt(v.v);
      case "float":
        return v.v;
      case "bool":
        return v.v;
      case "str":
        return v.v;
      case "null":
        return null;
      case "arr": {
        const elems: Ref<BcVal[]> = this.arrays[v.id]!;
        let items: Value[] = [];
        for (const x of elems) items.push(this.toValue(x));
        return { kind: "array", items };
      }
      case "box":
        return cloneValue(v.v);
    }
  }

  cloneBcVal(this: Mut<this>, v: Ref<BcVal>): BcVal {
    switch (v.kind) {
      case "int":
        return { kind: "int", v: v.v };
      case "float":
        return { kind: "float", v: v.v };
      case "bool":
        return { kind: "bool", v: v.v };
      case "str":
        return { kind: "str", v: v.v };
      case "null":
        return { kind: "null" };
      case "arr": {
        const len = this.arrays[v.id]!.length;
        let cloned: BcVal[] = [];
        for (let i: usize = 0; i < len; i++) {
          const elem = copyBcVal(this.arrays[v.id]![i]!);
          cloned.push(this.cloneBcVal(elem));
        }
        const newId = this.arrays.length;
        this.arrays.push(cloned);
        return { kind: "arr", id: newId };
      }
      case "box":
        return { kind: "box", v: cloneValue(v.v) };
    }
  }

  displayBc(v: Ref<BcVal>): string {
    switch (v.kind) {
      case "int":
        return `${v.v}`;
      case "float":
        return v.v === 0.0 ? "0" : `${v.v}`;
      case "bool":
        return v.v ? "true" : "false";
      case "str":
        return v.v;
      case "null":
        return "null";
      case "arr":
        return "[object Object]";
      case "box": {
        const inner: Ref<Value> = v.v;
        if (inner === null || inner === undefined) return "null";
        if (typeof inner === "bigint") return inner.toString();
        if (typeof inner === "number")
          return inner === 0.0 ? "0" : `${inner}`;
        if (typeof inner === "boolean") return inner ? "true" : "false";
        if (typeof inner === "string") return inner;
        return "[object Object]";
      }
    }
  }

  equalBc(this: Mut<this>, a: Ref<BcVal>, b: Ref<BcVal>): boolean {
    if (a.kind === "int" && b.kind === "int") return a.v === b.v;
    if (a.kind === "float" && b.kind === "float") return a.v === b.v;
    if (a.kind === "int" && b.kind === "float") return (a.v as f64) === b.v;
    if (a.kind === "float" && b.kind === "int") return a.v === (b.v as f64);
    if (a.kind === "bool" && b.kind === "bool") return a.v === b.v;
    if (a.kind === "str" && b.kind === "str") return a.v === b.v;
    if (a.kind === "null" && b.kind === "null") return true;
    if (a.kind === "arr" && b.kind === "arr") {
      if (a.id === b.id) return true;
      const lenA = this.arrays[a.id]!.length;
      const lenB = this.arrays[b.id]!.length;
      if (lenA !== lenB) return false;
      for (let i: usize = 0; i < lenA; i++) {
        const ea = copyBcVal(this.arrays[a.id]![i]!);
        const eb = copyBcVal(this.arrays[b.id]![i]!);
        if (!this.equalBc(ea, eb)) return false;
      }
      return true;
    }
    if (a.kind === "box" && b.kind === "box") {
      const va: Ref<Value> = a.v;
      const vb: Ref<Value> = b.v;
      if (
        va !== null &&
        va !== undefined &&
        typeof va !== "bigint" &&
        typeof va !== "number" &&
        typeof va !== "boolean" &&
        typeof va !== "string" &&
        va.kind === "record" &&
        vb !== null &&
        vb !== undefined &&
        typeof vb !== "bigint" &&
        typeof vb !== "number" &&
        typeof vb !== "boolean" &&
        typeof vb !== "string" &&
        vb.kind === "record"
      ) {
        if (va.fields.size !== vb.fields.size) return false;
        for (const [k, fv] of va.fields) {
          if (!vb.fields.has(k)) return false;
          const fa = this.toBc(cloneValue(fv));
          const fb = this.toBc(cloneValue(vb.fields.get(k)));
          if (!this.equalBc(fa, fb)) return false;
        }
        return true;
      }
    }
    return false;
  }
}

function asInt(v: Ref<BcVal>): i64 {
  if (v.kind === "int") return v.v;
  if (v.kind === "bool") return v.v ? 1 : 0;
  return 0;
}

function asFloat(v: Ref<BcVal>): f64 {
  if (v.kind === "float") return v.v;
  if (v.kind === "int") return v.v as f64;
  return 0.0;
}

function asBool(v: Ref<BcVal>): boolean {
  return v.kind === "bool" && v.v;
}

function asStr(v: Ref<BcVal>): string {
  return v.kind === "str" ? v.v : "";
}

function checkedAddI64(a: i64, b: i64): i64 | undefined {
  if ((b > 0 && a > I64_MAX - b) || (b < 0 && a < I64_MIN - b))
    return undefined;
  return a + b;
}

function checkedSubI64(a: i64, b: i64): i64 | undefined {
  if ((b < 0 && a > I64_MAX + b) || (b > 0 && a < I64_MIN + b))
    return undefined;
  return a - b;
}

function checkedMulI64(a: i64, b: i64): i64 | undefined {
  if (a >= I32_MIN && a <= I32_MAX && b >= I32_MIN && b <= I32_MAX)
    return a * b;
  if (a === 0 || b === 0) return 0;
  if ((a === -1 && b === I64_MIN) || (b === -1 && a === I64_MIN))
    return undefined;
  const prod = BigInt(a) * BigInt(b);
  return bigintToI64(prod);
}

function findHandler(
  handlers: Ref<BcTryHandler[]>,
  pc: usize,
): BcTryHandler | undefined {
  for (const h of handlers) {
    if (pc >= h.tryStart && pc < h.tryEnd)
      return {
        tryStart: h.tryStart,
        tryEnd: h.tryEnd,
        catchPc: h.catchPc,
        catchReg: h.catchReg,
      };
  }
  return undefined;
}

// Executes a compiled `BytecodeChunk` in the dense-switch dispatch loop.
function execChunk<H extends BcHost>(
  vm: Mut<BcVm>,
  host: Mut<H>,
  chunk: BytecodeChunk,
  argVals: BcVal[],
): BcResult {
  let regs: BcVal[] = [];
  for (let i: usize = 0; i < chunk.numRegs; i++) regs.push({ kind: "null" });
  const nParams =
    argVals.length < chunk.paramCount ? argVals.length : chunk.paramCount;
  for (let i: usize = 0; i < nParams; i++) regs[i] = copyBcVal(argVals[i]!);

  const code: Ref<i64[]> = chunk.code;
  const len = code.length;
  let pc: usize = 0;

  while (pc < len) {
    vm.steps++;
    if (vm.steps > vm.limit) {
      const sp: Ref<Span> = chunk.spans[pc >> 2]!;
      return {
        kind: "stop",
        key: "comptime.steps",
        args: [grouped(vm.limit)],
        start: sp.start,
        end: sp.end,
      };
    }
    if ((vm.steps & 1023) === 0 && stackEnd() < vm.floor) {
      const sp: Ref<Span> = chunk.spans[pc >> 2]!;
      return {
        kind: "stop",
        key: "comptime.stack",
        args: [`${vm.depth}`],
        start: sp.start,
        end: sp.end,
      };
    }

    const op = code[pc]!;
    const a = code[pc + 1]!;
    const b = code[pc + 2]!;
    const c = code[pc + 3]!;
    const curPc = pc;
    pc += 4;

    // Dense consecutive integer cases `0..74` lower to an LLVM `switch i64` jump table.
    switch (op) {
      case 0: // OP_NOP
        break;
      case 1: // OP_LOAD_INT
        regs[a as usize] = { kind: "int", v: chunk.intConsts[b as usize]! };
        break;
      case 2: // OP_LOAD_FLOAT
        regs[a as usize] = { kind: "float", v: chunk.floatConsts[b as usize]! };
        break;
      case 3: // OP_LOAD_STR
        regs[a as usize] = { kind: "str", v: chunk.strConsts[b as usize]! };
        break;
      case 4: // OP_LOAD_BOOL
        regs[a as usize] = { kind: "bool", v: b !== 0 };
        break;
      case 5: // OP_LOAD_NULL
        regs[a as usize] = { kind: "null" };
        break;
      case 6: // OP_MOV
        regs[a as usize] = copyBcVal(regs[b as usize]!);
        break;
      case 7: { // OP_LOAD_CONST
        const target = chunk.callTargets[b as usize]!;
        const sp: Ref<Span> = chunk.spans[curPc >> 2]!;
        const out = host.readConst(
          target,
          sp.start,
          sp.end,
          vm.steps,
          vm.depth,
        );
        vm.steps = out.steps;
        if (out.result.kind === "return") {
          regs[a as usize] = vm.toBc(out.result.value);
        } else if (out.result.kind === "throw") {
          const h = findHandler(chunk.handlers, curPc);
          if (h !== undefined) {
            host.clearUnwound();
            if (h.catchReg >= 0)
              regs[h.catchReg as usize] = vm.toBc(out.result.value);
            pc = h.catchPc;
          } else return out.result;
        } else return out.result;
        break;
      }
      case 8: { // OP_ADD_I64
        const r = checkedAddI64(
          asInt(regs[b as usize]!),
          asInt(regs[c as usize]!),
        );
        if (r === undefined) {
          const sp: Ref<Span> = chunk.spans[curPc >> 2]!;
          return {
            kind: "panic",
            message: "attempt to add with overflow",
            assertion: false,
            start: sp.start,
            end: sp.end,
          };
        }
        regs[a as usize] = { kind: "int", v: r };
        break;
      }
      case 9: { // OP_SUB_I64
        const r = checkedSubI64(
          asInt(regs[b as usize]!),
          asInt(regs[c as usize]!),
        );
        if (r === undefined) {
          const sp: Ref<Span> = chunk.spans[curPc >> 2]!;
          return {
            kind: "panic",
            message: "attempt to subtract with overflow",
            assertion: false,
            start: sp.start,
            end: sp.end,
          };
        }
        regs[a as usize] = { kind: "int", v: r };
        break;
      }
      case 10: { // OP_MUL_I64
        const r = checkedMulI64(
          asInt(regs[b as usize]!),
          asInt(regs[c as usize]!),
        );
        if (r === undefined) {
          const sp: Ref<Span> = chunk.spans[curPc >> 2]!;
          return {
            kind: "panic",
            message: "attempt to multiply with overflow",
            assertion: false,
            start: sp.start,
            end: sp.end,
          };
        }
        regs[a as usize] = { kind: "int", v: r };
        break;
      }
      case 11: { // OP_DIV_I64
        const x = asInt(regs[b as usize]!);
        const y = asInt(regs[c as usize]!);
        if (y === 0) {
          const sp: Ref<Span> = chunk.spans[curPc >> 2]!;
          return {
            kind: "panic",
            message: "attempt to divide by zero",
            assertion: false,
            start: sp.start,
            end: sp.end,
          };
        }
        if (x === I64_MIN && y === -1) {
          const sp: Ref<Span> = chunk.spans[curPc >> 2]!;
          return {
            kind: "panic",
            message: "attempt to divide with overflow",
            assertion: false,
            start: sp.start,
            end: sp.end,
          };
        }
        regs[a as usize] = { kind: "int", v: x / y };
        break;
      }
      case 12: { // OP_MOD_I64
        const x = asInt(regs[b as usize]!);
        const y = asInt(regs[c as usize]!);
        if (y === 0) {
          const sp: Ref<Span> = chunk.spans[curPc >> 2]!;
          return {
            kind: "panic",
            message: "attempt to calculate the remainder with a divisor of zero",
            assertion: false,
            start: sp.start,
            end: sp.end,
          };
        }
        if (x === I64_MIN && y === -1) {
          const sp: Ref<Span> = chunk.spans[curPc >> 2]!;
          return {
            kind: "panic",
            message: "attempt to calculate the remainder with overflow",
            assertion: false,
            start: sp.start,
            end: sp.end,
          };
        }
        regs[a as usize] = { kind: "int", v: x % y };
        break;
      }
      case 13: { // OP_POW_I64
        let res: i64 = 1;
        let base = asInt(regs[b as usize]!);
        let exp = asInt(regs[c as usize]!);
        const sp: Ref<Span> = chunk.spans[curPc >> 2]!;
        while (exp > 0) {
          vm.steps++;
          if (vm.steps > vm.limit)
            return {
              kind: "stop",
              key: "comptime.steps",
              args: [grouped(vm.limit)],
              start: sp.start,
              end: sp.end,
            };
          if ((exp & 1) !== 0) {
            const next = checkedMulI64(res, base);
            if (next === undefined)
              return {
                kind: "panic",
                message: "attempt to multiply with overflow",
                assertion: false,
                start: sp.start,
                end: sp.end,
              };
            res = next;
          }
          exp = exp >> 1;
          if (exp > 0) {
            const sq = checkedMulI64(base, base);
            if (sq === undefined)
              return {
                kind: "panic",
                message: "attempt to multiply with overflow",
                assertion: false,
                start: sp.start,
                end: sp.end,
              };
            base = sq;
          }
        }
        regs[a as usize] = { kind: "int", v: res };
        break;
      }
      case 14: // OP_BITAND_I64
        regs[a as usize] = {
          kind: "int",
          v: asInt(regs[b as usize]!) & asInt(regs[c as usize]!),
        };
        break;
      case 15: // OP_BITOR_I64
        regs[a as usize] = {
          kind: "int",
          v: asInt(regs[b as usize]!) | asInt(regs[c as usize]!),
        };
        break;
      case 16: // OP_BITXOR_I64
        regs[a as usize] = {
          kind: "int",
          v: asInt(regs[b as usize]!) ^ asInt(regs[c as usize]!),
        };
        break;
      case 17: { // OP_SHL_I64
        const x = asInt(regs[b as usize]!);
        const amt = asInt(regs[c as usize]!);
        if (amt < 0 || amt > 63) {
          const sp: Ref<Span> = chunk.spans[curPc >> 2]!;
          return {
            kind: "panic",
            message: "attempt to shift left with overflow",
            assertion: false,
            start: sp.start,
            end: sp.end,
          };
        }
        regs[a as usize] = { kind: "int", v: x << amt };
        break;
      }
      case 18: { // OP_SHR_I64
        const x = asInt(regs[b as usize]!);
        const amt = asInt(regs[c as usize]!);
        if (amt < 0 || amt > 63) {
          const sp: Ref<Span> = chunk.spans[curPc >> 2]!;
          return {
            kind: "panic",
            message: "attempt to shift right with overflow",
            assertion: false,
            start: sp.start,
            end: sp.end,
          };
        }
        regs[a as usize] = { kind: "int", v: x >> amt };
        break;
      }
      case 19: { // OP_USHR_I64
        const x = asInt(regs[b as usize]!);
        const amt = asInt(regs[c as usize]!);
        if (amt < 0 || amt > 63) {
          const sp: Ref<Span> = chunk.spans[curPc >> 2]!;
          return {
            kind: "panic",
            message: "attempt to shift right with overflow",
            assertion: false,
            start: sp.start,
            end: sp.end,
          };
        }
        regs[a as usize] = {
          kind: "int",
          v: ((x as u64) >> (amt as u64)) as i64,
        };
        break;
      }
      case 20: { // OP_NEG_I64
        const x = asInt(regs[b as usize]!);
        if (x === I64_MIN) {
          const sp: Ref<Span> = chunk.spans[curPc >> 2]!;
          return {
            kind: "panic",
            message: "attempt to negate with overflow",
            assertion: false,
            start: sp.start,
            end: sp.end,
          };
        }
        regs[a as usize] = { kind: "int", v: -x };
        break;
      }
      case 21: // OP_BITNOT_I64
        regs[a as usize] = { kind: "int", v: ~asInt(regs[b as usize]!) };
        break;
      case 22: { // OP_INC_I64
        const x = asInt(regs[a as usize]!);
        if (x === I64_MAX) {
          const sp: Ref<Span> = chunk.spans[curPc >> 2]!;
          return {
            kind: "panic",
            message: "attempt to add with overflow",
            assertion: false,
            start: sp.start,
            end: sp.end,
          };
        }
        regs[a as usize] = { kind: "int", v: x + 1 };
        break;
      }
      case 23: { // OP_DEC_I64
        const x = asInt(regs[a as usize]!);
        if (x === I64_MIN) {
          const sp: Ref<Span> = chunk.spans[curPc >> 2]!;
          return {
            kind: "panic",
            message: "attempt to subtract with overflow",
            assertion: false,
            start: sp.start,
            end: sp.end,
          };
        }
        regs[a as usize] = { kind: "int", v: x - 1 };
        break;
      }
      case 24: { // OP_CHECK_RANGE
        const x = asInt(regs[a as usize]!);
        if (!inRange(x, b)) {
          const sp: Ref<Span> = chunk.spans[curPc >> 2]!;
          return {
            kind: "panic",
            message: `attempt to ${verbName(c)} with overflow`,
            assertion: false,
            start: sp.start,
            end: sp.end,
          };
        }
        break;
      }
      case 25: // OP_WRAP_INT
        regs[a as usize] = {
          kind: "int",
          v: wrapToWidth(asInt(regs[b as usize]!), c),
        };
        break;
      case 26: // OP_ADD_F64
        regs[a as usize] = {
          kind: "float",
          v: asFloat(regs[b as usize]!) + asFloat(regs[c as usize]!),
        };
        break;
      case 27: // OP_SUB_F64
        regs[a as usize] = {
          kind: "float",
          v: asFloat(regs[b as usize]!) - asFloat(regs[c as usize]!),
        };
        break;
      case 28: // OP_MUL_F64
        regs[a as usize] = {
          kind: "float",
          v: asFloat(regs[b as usize]!) * asFloat(regs[c as usize]!),
        };
        break;
      case 29: // OP_DIV_F64
        regs[a as usize] = {
          kind: "float",
          v: asFloat(regs[b as usize]!) / asFloat(regs[c as usize]!),
        };
        break;
      case 30: // OP_MOD_F64
        regs[a as usize] = {
          kind: "float",
          v: asFloat(regs[b as usize]!) % asFloat(regs[c as usize]!),
        };
        break;
      case 31: // OP_POW_F64
        regs[a as usize] = {
          kind: "float",
          v: asFloat(regs[b as usize]!) ** asFloat(regs[c as usize]!),
        };
        break;
      case 32: // OP_NEG_F64
        regs[a as usize] = { kind: "float", v: -asFloat(regs[b as usize]!) };
        break;
      case 33: // OP_FROUND
        regs[a as usize] = {
          kind: "float",
          v: fround(asFloat(regs[b as usize]!)),
        };
        break;
      case 34: // OP_LT_I64
        regs[a as usize] = {
          kind: "bool",
          v: asInt(regs[b as usize]!) < asInt(regs[c as usize]!),
        };
        break;
      case 35: // OP_LE_I64
        regs[a as usize] = {
          kind: "bool",
          v: asInt(regs[b as usize]!) <= asInt(regs[c as usize]!),
        };
        break;
      case 36: // OP_GT_I64
        regs[a as usize] = {
          kind: "bool",
          v: asInt(regs[b as usize]!) > asInt(regs[c as usize]!),
        };
        break;
      case 37: // OP_GE_I64
        regs[a as usize] = {
          kind: "bool",
          v: asInt(regs[b as usize]!) >= asInt(regs[c as usize]!),
        };
        break;
      case 38: // OP_EQ_I64
        regs[a as usize] = {
          kind: "bool",
          v: asInt(regs[b as usize]!) === asInt(regs[c as usize]!),
        };
        break;
      case 39: // OP_NE_I64
        regs[a as usize] = {
          kind: "bool",
          v: asInt(regs[b as usize]!) !== asInt(regs[c as usize]!),
        };
        break;
      case 40: // OP_LT_F64
        regs[a as usize] = {
          kind: "bool",
          v: asFloat(regs[b as usize]!) < asFloat(regs[c as usize]!),
        };
        break;
      case 41: // OP_LE_F64
        regs[a as usize] = {
          kind: "bool",
          v: asFloat(regs[b as usize]!) <= asFloat(regs[c as usize]!),
        };
        break;
      case 42: // OP_GT_F64
        regs[a as usize] = {
          kind: "bool",
          v: asFloat(regs[b as usize]!) > asFloat(regs[c as usize]!),
        };
        break;
      case 43: // OP_GE_F64
        regs[a as usize] = {
          kind: "bool",
          v: asFloat(regs[b as usize]!) >= asFloat(regs[c as usize]!),
        };
        break;
      case 44: // OP_EQ_GEN
        regs[a as usize] = {
          kind: "bool",
          v: vm.equalBc(regs[b as usize]!, regs[c as usize]!),
        };
        break;
      case 45: // OP_NE_GEN
        regs[a as usize] = {
          kind: "bool",
          v: !vm.equalBc(regs[b as usize]!, regs[c as usize]!),
        };
        break;
      case 46: { // OP_CMP_STR
        const ls = asStr(regs[b as usize]!);
        const rs = asStr(regs[(c >> 4) as usize]!);
        const sub = c & 0xf;
        const ok =
          sub === CMP_LT
            ? ls < rs
            : sub === CMP_LE
              ? ls <= rs
              : sub === CMP_GT
                ? ls > rs
                : ls >= rs;
        regs[a as usize] = { kind: "bool", v: ok };
        break;
      }
      case 47: // OP_NOT
        regs[a as usize] = { kind: "bool", v: !asBool(regs[b as usize]!) };
        break;
      case 48: { // OP_STR_CONCAT
        const ls = asStr(regs[b as usize]!);
        const rs = asStr(regs[c as usize]!);
        if (ls.length + rs.length > LONGEST) {
          const sp: Ref<Span> = chunk.spans[curPc >> 2]!;
          return {
            kind: "stop",
            key: "comptime.longString",
            args: [grouped(LONGEST as i64)],
            start: sp.start,
            end: sp.end,
          };
        }
        regs[a as usize] = { kind: "str", v: ls + rs };
        break;
      }
      case 49: // OP_STR_LEN
        regs[a as usize] = {
          kind: "int",
          v: asStr(regs[b as usize]!).length as i64,
        };
        break;
      case 50: // OP_TO_STR
        regs[a as usize] = {
          kind: "str",
          v: vm.displayBc(regs[b as usize]!),
        };
        break;
      case 51: { // OP_STR_INDEX
        const s = asStr(regs[b as usize]!);
        const idx = asInt(regs[c as usize]!);
        if (idx < 0 || idx >= (s.length as i64)) {
          const sp: Ref<Span> = chunk.spans[curPc >> 2]!;
          return {
            kind: "panic",
            message: `index out of bounds: the len is ${s.length} but the index is ${idx}`,
            assertion: false,
            start: sp.start,
            end: sp.end,
          };
        }
        regs[a as usize] = { kind: "str", v: s[idx as usize]! };
        break;
      }
      case 52: // OP_JMP
        pc = a as usize;
        break;
      case 53: // OP_JMP_IF_FALSE
        if (!asBool(regs[a as usize]!)) pc = b as usize;
        break;
      case 54: // OP_JMP_IF_TRUE
        if (asBool(regs[a as usize]!)) pc = b as usize;
        break;
      case 55: // OP_JMP_IF_NULL
        if (regs[a as usize]!.kind === "null") pc = b as usize;
        break;
      case 56: // OP_JMP_IF_NOT_NULL
        if (regs[a as usize]!.kind !== "null") pc = b as usize;
        break;
      case 57: // OP_RET
        return { kind: "return", value: vm.toValue(regs[a as usize]!) };
      case 58: // OP_RET_VOID
        return { kind: "return", value: undefined };
      case 59: { // OP_ARR_NEW
        const id = vm.arrays.length;
        vm.arrays.push([]);
        regs[a as usize] = { kind: "arr", id };
        break;
      }
      case 60: { // OP_ARR_PUSH
        const av: Ref<BcVal> = regs[a as usize]!;
        if (av.kind === "arr") {
          vm.arrays[av.id]!.push(copyBcVal(regs[b as usize]!));
        }
        break;
      }
      case 61: { // OP_ARR_GET
        const av: Ref<BcVal> = regs[b as usize]!;
        const idx = asInt(regs[c as usize]!);
        if (av.kind === "arr") {
          const elems: Ref<BcVal[]> = vm.arrays[av.id]!;
          if (idx < 0 || idx >= (elems.length as i64)) {
            const sp: Ref<Span> = chunk.spans[curPc >> 2]!;
            return {
              kind: "panic",
              message: `index out of bounds: the len is ${elems.length} but the index is ${idx}`,
              assertion: false,
              start: sp.start,
              end: sp.end,
            };
          }
          regs[a as usize] = copyBcVal(elems[idx as usize]!);
        }
        break;
      }
      case 62: { // OP_ARR_SET
        const av: Ref<BcVal> = regs[a as usize]!;
        const idx = asInt(regs[b as usize]!);
        if (av.kind === "arr") {
          const elemsLen = vm.arrays[av.id]!.length as i64;
          if (idx < 0 || idx >= elemsLen) {
            const sp: Ref<Span> = chunk.spans[curPc >> 2]!;
            return {
              kind: "panic",
              message: `index out of bounds: the len is ${elemsLen} but the index is ${idx}`,
              assertion: false,
              start: sp.start,
              end: sp.end,
            };
          }
          vm.arrays[av.id]![idx as usize] = copyBcVal(regs[c as usize]!);
        }
        break;
      }
      case 63: { // OP_ARR_LEN
        const av: Ref<BcVal> = regs[b as usize]!;
        const n = av.kind === "arr" ? (vm.arrays[av.id]!.length as i64) : 0;
        regs[a as usize] = { kind: "int", v: n };
        break;
      }
      case 64: { // OP_ARR_POP
        const av: Ref<BcVal> = regs[b as usize]!;
        if (av.kind === "arr") {
          const lenNow = vm.arrays[av.id]!.length;
          regs[a as usize] =
            lenNow > 0 ? vm.arrays[av.id]!.pop()! : { kind: "null" };
        } else regs[a as usize] = { kind: "null" };
        break;
      }
      case 65: { // OP_ARR_CLONE
        const av = copyBcVal(regs[b as usize]!);
        regs[a as usize] = vm.cloneBcVal(av);
        break;
      }
      case 66: { // OP_OBJ_NEW
        const objType = chunk.types[b as usize]! as ObjectType;
        const rec: Record = {
          kind: "record",
          type: objType,
          fields: new Map<string, Value>(),
        };
        regs[a as usize] = { kind: "box", v: rec };
        break;
      }
      case 67: { // OP_OBJ_SET
        const ov: Ref<BcVal> = regs[a as usize]!;
        const key = chunk.strConsts[b as usize]!;
        const val = vm.toValue(regs[c as usize]!);
        if (ov.kind === "box") {
          let held = cloneValue(ov.v);
          if (
            held !== null &&
            held !== undefined &&
            typeof held !== "bigint" &&
            typeof held !== "number" &&
            typeof held !== "boolean" &&
            typeof held !== "string" &&
            held.kind === "record"
          ) {
            held.fields.set(key, val);
            regs[a as usize] = { kind: "box", v: held };
          }
        }
        break;
      }
      case 68: { // OP_OBJ_GET
        const ov: Ref<BcVal> = regs[b as usize]!;
        const key = chunk.strConsts[c as usize]!;
        if (ov.kind === "box") {
          const held: Ref<Value> = ov.v;
          if (
            held !== null &&
            held !== undefined &&
            typeof held !== "bigint" &&
            typeof held !== "number" &&
            typeof held !== "boolean" &&
            typeof held !== "string" &&
            held.kind === "record"
          ) {
            const fv = held.fields.get(key);
            regs[a as usize] =
              fv !== undefined ? vm.toBc(cloneValue(fv)) : { kind: "null" };
          } else regs[a as usize] = { kind: "null" };
        } else regs[a as usize] = { kind: "null" };
        break;
      }
      case 69: { // OP_INT_TO_FLOAT
        const f = asInt(regs[b as usize]!) as f64;
        regs[a as usize] = { kind: "float", v: c !== 0 ? fround(f) : f };
        break;
      }
      case 70: { // OP_FLOAT_TO_INT
        const f = asFloat(regs[b as usize]!);
        regs[a as usize] = { kind: "int", v: floatToIntWidth(f, c) };
        break;
      }
      case 71: { // OP_NON_NULL
        const v: Ref<BcVal> = regs[b as usize]!;
        if (v.kind === "null") {
          const sp: Ref<Span> = chunk.spans[curPc >> 2]!;
          return {
            kind: "panic",
            message: "called `Option::unwrap()` on a `None` value",
            assertion: false,
            start: sp.start,
            end: sp.end,
          };
        }
        regs[a as usize] = copyBcVal(v);
        break;
      }
      case 72: { // OP_CALL_DIRECT
        const target = chunk.callTargets[b as usize]!;
        const argStart = (c >> 16) as usize;
        const argCount = (c & 0xffff) as usize;
        const sp: Ref<Span> = chunk.spans[curPc >> 2]!;

        if (host.isFastDirectEligible(target)) {
          if (vm.depth + 1 > vm.maxDepth)
            return {
              kind: "stop",
              key: "comptime.depth",
              args: [`${vm.maxDepth}`],
              start: sp.start,
              end: sp.end,
            };
          const chkErr = host.ensureChecked(target);
          if (chkErr !== undefined) return chkErr;
          const subChunk = host.getCompiledChunk(target);
          if (subChunk !== undefined) {
            let callArgs: BcVal[] = [];
            for (let i: usize = 0; i < argCount; i++)
              callArgs.push(copyBcVal(regs[argStart + i]!));
            vm.depth++;
            const subRes = execChunk(vm, host, subChunk, callArgs);
            vm.depth--;
            if (subRes.kind === "return") {
              regs[a as usize] = vm.toBc(subRes.value);
              break;
            }
            if (subRes.kind === "throw") {
              const h = findHandler(chunk.handlers, curPc);
              if (h !== undefined) {
                host.clearUnwound();
                if (h.catchReg >= 0)
                  regs[h.catchReg as usize] = vm.toBc(subRes.value);
                pc = h.catchPc;
                break;
              }
              host.recordUnwound(host.calleeName(target), sp.start, sp.end);
              return subRes;
            }
            if (subRes.kind === "panic" || subRes.kind === "stop") {
              host.recordUnwound(host.calleeName(target), sp.start, sp.end);
            }
            return subRes;
          }
        }

        let valArgs: Value[] = [];
        for (let i: usize = 0; i < argCount; i++)
          valArgs.push(vm.toValue(regs[argStart + i]!));
        const out = host.callFn(
          target,
          valArgs,
          sp.start,
          sp.end,
          vm.steps,
          vm.depth,
        );
        vm.steps = out.steps;
        if (out.result.kind === "return") {
          regs[a as usize] = vm.toBc(out.result.value);
        } else if (out.result.kind === "throw") {
          const h = findHandler(chunk.handlers, curPc);
          if (h !== undefined) {
            host.clearUnwound();
            if (h.catchReg >= 0)
              regs[h.catchReg as usize] = vm.toBc(out.result.value);
            pc = h.catchPc;
          } else return out.result;
        } else return out.result;
        break;
      }
      case 73: { // OP_THROW
        const thrownVal = vm.toValue(regs[a as usize]!);
        const h = findHandler(chunk.handlers, curPc);
        if (h !== undefined) {
          host.clearUnwound();
          if (h.catchReg >= 0) regs[h.catchReg as usize] = vm.toBc(thrownVal);
          pc = h.catchPc;
        } else {
          const sp: Ref<Span> = chunk.spans[curPc >> 2]!;
          return {
            kind: "throw",
            value: thrownVal,
            start: sp.start,
            end: sp.end,
          };
        }
        break;
      }
      case 74: { // OP_ASSERT
        if (!asBool(regs[a as usize]!)) {
          const sp: Ref<Span> = chunk.spans[curPc >> 2]!;
          const msg =
            c !== 0
              ? vm.displayBc(regs[b as usize]!)
              : chunk.strConsts[b as usize]!;
          return {
            kind: "panic",
            message: msg,
            assertion: true,
            start: sp.start,
            end: sp.end,
          };
        }
        break;
      }
      case 75: { // OP_CHECK_REM_OVF
        const x = asInt(regs[a as usize]!);
        const y = asInt(regs[b as usize]!);
        const ovf =
          y === -1 &&
          ((c === W_I8 && x === -128) ||
            (c === W_I16 && x === -32768) ||
            (c === W_I32 && x === I32_MIN));
        if (ovf) {
          const sp: Ref<Span> = chunk.spans[curPc >> 2]!;
          return {
            kind: "panic",
            message: "attempt to calculate the remainder with overflow",
            assertion: false,
            start: sp.start,
            end: sp.end,
          };
        }
        break;
      }
      default:
        break;
    }
  }

  return { kind: "return", value: undefined };
}

// Returns false if any argument contains a bigint outside signed 64-bit range
// (e.g. a large `usize` or `u64`), so the caller falls back to the tree walker.
export function argsFitBytecode(args: Ref<Value[]>): boolean {
  for (const x of args) {
    if (typeof x === "bigint" && bigintToI64(x) === undefined) return false;
  }
  return true;
}

// Entry point called by `Interpreter.invoke` to run a compiled `BytecodeChunk`.
export function executeBytecode<H extends BcHost>(
  host: Mut<H>,
  chunk: BytecodeChunk,
  args: Value[],
  steps: i64,
  limit: i64,
  floor: usize,
  depth: i64,
  maxDepth: i64,
): BcExecOutcome {
  let vm = new BcVm(steps, limit, floor, depth, maxDepth);
  let bcArgs: BcVal[] = [];
  for (const x of args) bcArgs.push(vm.toBc(cloneValue(x)));
  const result = execChunk(vm, host, chunk, bcArgs);
  return { result, steps: vm.steps };
}

// Quick check whether `callee` is a pure Fish function eligible for fast VM-to-VM dispatch
// (not std:comptime, not std:crypto, not async/generator/foreign, not stack capture stubs).
export function isPlainBytecodeTarget(
  tables: Ref<Tables>,
  callee: InstanceId,
): boolean {
  const body = bodyOf(tables.arenas, tables.arenas.instanceOf(callee));
  if (
    body.generator === true ||
    body.async === true ||
    body.foreign === true ||
    body.rust !== undefined ||
    body.js !== undefined ||
    body.self !== undefined
  )
    return false;
  if (body.start >= STD_BASE) {
    const n = body.name;
    if (
      n === "__queryFields" ||
      n === "__stackCapture" ||
      n === "__stackCaptureFrom" ||
      n === "__stackShort"
    )
      return false;
  }
  const mod = stdModuleAt(tables.files, body.start);
  if (mod === "std:comptime" || mod === "std:crypto") return false;
  return true;
}
