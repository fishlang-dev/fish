// Pure-Fish WebAssembly 1.0 execution engine.
// Implements structured control flow, linear memory with strict bounds and configurable
// limits, all MVP i32/i64/f32/f64 numeric operations and conversions, deterministic fuel
// metering, call-depth limiting, and host function import callbacks.

import {
  OP_BLOCK,
  OP_BR,
  OP_BR_IF,
  OP_BR_TABLE,
  OP_CALL,
  OP_CALL_INDIRECT,
  OP_DROP,
  OP_ELSE,
  OP_END,
  OP_F32_ABS,
  OP_F32_ADD,
  OP_F32_CEIL,
  OP_F32_CONST,
  OP_F32_CONVERT_I32_S,
  OP_F32_CONVERT_I32_U,
  OP_F32_CONVERT_I64_S,
  OP_F32_CONVERT_I64_U,
  OP_F32_COPYSIGN,
  OP_F32_DEMOTE_F64,
  OP_F32_DIV,
  OP_F32_EQ,
  OP_F32_FLOOR,
  OP_F32_GE,
  OP_F32_GT,
  OP_F32_LE,
  OP_F32_LOAD,
  OP_F32_LT,
  OP_F32_MAX,
  OP_F32_MIN,
  OP_F32_MUL,
  OP_F32_NE,
  OP_F32_NEAREST,
  OP_F32_NEG,
  OP_F32_REINTERPRET_I32,
  OP_F32_SQRT,
  OP_F32_STORE,
  OP_F32_SUB,
  OP_F32_TRUNC,
  OP_F64_ABS,
  OP_F64_ADD,
  OP_F64_CEIL,
  OP_F64_CONST,
  OP_F64_CONVERT_I32_S,
  OP_F64_CONVERT_I32_U,
  OP_F64_CONVERT_I64_S,
  OP_F64_CONVERT_I64_U,
  OP_F64_COPYSIGN,
  OP_F64_DIV,
  OP_F64_EQ,
  OP_F64_FLOOR,
  OP_F64_GE,
  OP_F64_GT,
  OP_F64_LE,
  OP_F64_LOAD,
  OP_F64_LT,
  OP_F64_MAX,
  OP_F64_MIN,
  OP_F64_MUL,
  OP_F64_NE,
  OP_F64_NEAREST,
  OP_F64_NEG,
  OP_F64_PROMOTE_F32,
  OP_F64_REINTERPRET_I64,
  OP_F64_SQRT,
  OP_F64_STORE,
  OP_F64_SUB,
  OP_F64_TRUNC,
  OP_GLOBAL_GET,
  OP_GLOBAL_SET,
  OP_I32_ADD,
  OP_I32_AND,
  OP_I32_CLZ,
  OP_I32_CONST,
  OP_I32_CTZ,
  OP_I32_DIV_S,
  OP_I32_DIV_U,
  OP_I32_EQ,
  OP_I32_EQZ,
  OP_I32_EXTEND16_S,
  OP_I32_EXTEND8_S,
  OP_I32_GE_S,
  OP_I32_GE_U,
  OP_I32_GT_S,
  OP_I32_GT_U,
  OP_I32_LE_S,
  OP_I32_LE_U,
  OP_I32_LOAD,
  OP_I32_LOAD16_S,
  OP_I32_LOAD16_U,
  OP_I32_LOAD8_S,
  OP_I32_LOAD8_U,
  OP_I32_LT_S,
  OP_I32_LT_U,
  OP_I32_MUL,
  OP_I32_NE,
  OP_I32_OR,
  OP_I32_POPCNT,
  OP_I32_REINTERPRET_F32,
  OP_I32_REM_S,
  OP_I32_REM_U,
  OP_I32_ROTL,
  OP_I32_ROTR,
  OP_I32_SHL,
  OP_I32_SHR_S,
  OP_I32_SHR_U,
  OP_I32_STORE,
  OP_I32_STORE16,
  OP_I32_STORE8,
  OP_I32_SUB,
  OP_I32_TRUNC_F32_S,
  OP_I32_TRUNC_F32_U,
  OP_I32_TRUNC_F64_S,
  OP_I32_TRUNC_F64_U,
  OP_I32_WRAP_I64,
  OP_I32_XOR,
  OP_I64_ADD,
  OP_I64_AND,
  OP_I64_CLZ,
  OP_I64_CONST,
  OP_I64_CTZ,
  OP_I64_DIV_S,
  OP_I64_DIV_U,
  OP_I64_EQ,
  OP_I64_EQZ,
  OP_I64_EXTEND16_S,
  OP_I64_EXTEND32_S,
  OP_I64_EXTEND8_S,
  OP_I64_EXTEND_I32_S,
  OP_I64_EXTEND_I32_U,
  OP_I64_GE_S,
  OP_I64_GE_U,
  OP_I64_GT_S,
  OP_I64_GT_U,
  OP_I64_LE_S,
  OP_I64_LE_U,
  OP_I64_LOAD,
  OP_I64_LOAD16_S,
  OP_I64_LOAD16_U,
  OP_I64_LOAD32_S,
  OP_I64_LOAD32_U,
  OP_I64_LOAD8_S,
  OP_I64_LOAD8_U,
  OP_I64_LT_S,
  OP_I64_LT_U,
  OP_I64_MUL,
  OP_I64_NE,
  OP_I64_OR,
  OP_I64_POPCNT,
  OP_I64_REINTERPRET_F64,
  OP_I64_REM_S,
  OP_I64_REM_U,
  OP_I64_ROTL,
  OP_I64_ROTR,
  OP_I64_SHL,
  OP_I64_SHR_S,
  OP_I64_SHR_U,
  OP_I64_STORE,
  OP_I64_STORE16,
  OP_I64_STORE32,
  OP_I64_STORE8,
  OP_I64_SUB,
  OP_I64_TRUNC_F32_S,
  OP_I64_TRUNC_F32_U,
  OP_I64_TRUNC_F64_S,
  OP_I64_TRUNC_F64_U,
  OP_I64_XOR,
  OP_IF,
  OP_LOCAL_GET,
  OP_LOCAL_SET,
  OP_LOCAL_TEE,
  OP_LOOP,
  OP_MEMORY_GROW,
  OP_MEMORY_SIZE,
  OP_NOP,
  OP_RETURN,
  OP_SELECT,
  OP_UNREACHABLE,
  VAL_F32,
  VAL_F64,
  VAL_I32,
  VAL_I64,
  WASM_MAX_PAGES,
  WASM_PAGE_SIZE,
  type WasmBrTable,
  type WasmFuncBody,
  type WasmFuncType,
  type WasmInstr,
  type WasmModule,
} from "./wasm_decode.fsh";

export const DEFAULT_MAX_CALL_DEPTH: i64 = 1024;

// Typed value representation for host API calls and host import callbacks.
export type WasmVal = {
  kind: u8;
  bits: u64;
};

export function wasmI32(v: i32): WasmVal {
  return { kind: VAL_I32, bits: v as u32 as u64 };
}

export function wasmI64(v: i64): WasmVal {
  return { kind: VAL_I64, bits: v as u64 };
}

export function wasmF32(v: f32): WasmVal {
  return { kind: VAL_F32, bits: f32ToBits(v) as u64 };
}

export function wasmF64(v: f64): WasmVal {
  return { kind: VAL_F64, bits: f64ToBits(v) };
}

export function wasmValAsI32(v: WasmVal): i32 {
  return v.bits as u32 as i32;
}

export function wasmValAsI64(v: WasmVal): i64 {
  return v.bits as i64;
}

export function wasmValAsF32(v: WasmVal): f32 {
  return bitsToF32(v.bits as u32);
}

export function wasmValAsF64(v: WasmVal): f64 {
  return bitsToF64(v.bits);
}

// IEEE-754 bit-conversion helpers.
export function f32ToBits(x: f32): u32 {
  return unsafe { (ptrOf(x) as Ptr<u32>).read() };
}

export function bitsToF32(bits: u32): f32 {
  return unsafe { (ptrOf(bits) as Ptr<f32>).read() };
}

export function f64ToBits(x: f64): u64 {
  return unsafe { (ptrOf(x) as Ptr<u64>).read() };
}

export function bitsToF64(bits: u64): f64 {
  return unsafe { (ptrOf(bits) as Ptr<f64>).read() };
}

function isNaNF32(bits: u32): boolean {
  return (bits & 0x7f800000) === 0x7f800000 && (bits & 0x007fffff) !== 0;
}

function isNaNF64(bits: u64): boolean {
  return (
    (bits & (0x7ff0000000000000 as u64)) === (0x7ff0000000000000 as u64) &&
    (bits & (0x000fffffffffffff as u64)) !== 0
  );
}

const CANON_NAN_F32: u32 = 0x7fc00000;
const CANON_NAN_F64: u64 = 0x7ff8000000000000 as u64;

export class WasmMemory {
  data: u8[];
  pages: u32;
  maxPages: u32;
  hasMax: boolean;
  maxBytesLimit: u64;

  constructor(
    initialPages: u32,
    hasMax: boolean,
    maxPages: u32,
    maxBytesLimit: u64,
  ) {
    this.pages = initialPages;
    this.hasMax = hasMax;
    this.maxPages = maxPages;
    this.maxBytesLimit = maxBytesLimit;
    const byteLen = (initialPages as u64) * WASM_PAGE_SIZE;
    this.data = new Array(byteLen as i64).fill(0 as u8);
  }

  sizePages(): u32 {
    return this.pages;
  }

  byteLength(): usize {
    return this.data.length;
  }

  grow(this: Mut<this>, delta: u32): u32 {
    const oldPages = this.pages;
    const newPages64 = (oldPages as u64) + (delta as u64);
    if (newPages64 > (WASM_MAX_PAGES as u64)) return 0xffffffff as u32;
    const newPages = newPages64 as u32;
    if (this.hasMax && newPages > this.maxPages) return 0xffffffff as u32;
    const newByteLen = newPages64 * WASM_PAGE_SIZE;
    if (this.maxBytesLimit > 0 && newByteLen > this.maxBytesLimit) {
      return 0xffffffff as u32;
    }
    const extra = (delta as u64) * WASM_PAGE_SIZE;
    for (let i: u64 = 0; i < extra; i++) {
      this.data.push(0 as u8);
    }
    this.pages = newPages;
    return oldPages;
  }

  checkBounds(addr: u32, offset: u32, width: u64): i64 {
    const ea = (addr as u64) + (offset as u64);
    const end = ea + width;
    if (end > (this.data.length as u64)) return -1;
    return ea as i64;
  }

  loadU8(ea: usize): u8 {
    return this.data[ea]!;
  }

  loadU16(ea: usize): u16 {
    const b0 = this.data[ea]! as u16;
    const b1 = this.data[ea + 1]! as u16;
    return b0 | (b1 << 8);
  }

  loadU32(ea: usize): u32 {
    const b0 = this.data[ea]! as u32;
    const b1 = this.data[ea + 1]! as u32;
    const b2 = this.data[ea + 2]! as u32;
    const b3 = this.data[ea + 3]! as u32;
    return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24);
  }

  loadU64(ea: usize): u64 {
    const lo = this.loadU32(ea) as u64;
    const hi = this.loadU32(ea + 4) as u64;
    return lo | (hi << 32);
  }

  storeU8(this: Mut<this>, ea: usize, v: u8): void {
    this.data[ea] = v;
  }

  storeU16(this: Mut<this>, ea: usize, v: u16): void {
    this.data[ea] = (v & 0xff) as u8;
    this.data[ea + 1] = ((v >> 8) & 0xff) as u8;
  }

  storeU32(this: Mut<this>, ea: usize, v: u32): void {
    this.data[ea] = (v & 0xff) as u8;
    this.data[ea + 1] = ((v >> 8) & 0xff) as u8;
    this.data[ea + 2] = ((v >> 16) & 0xff) as u8;
    this.data[ea + 3] = ((v >> 24) & 0xff) as u8;
  }

  storeU64(this: Mut<this>, ea: usize, v: u64): void {
    this.storeU32(ea, (v & 0xffffffff) as u32);
    this.storeU32(ea + 4, ((v >> 32) & 0xffffffff) as u32);
  }
}

export class WasmTable {
  elems: i32[];
  hasMax: boolean;
  max: u32;

  constructor(initialSize: u32, hasMax: boolean, max: u32) {
    this.elems = new Array(initialSize as i64).fill(-1 as i32);
    this.hasMax = hasMax;
    this.max = max;
  }

  size(): u32 {
    return this.elems.length as u32;
  }
}

export type WasmGlobalInst = {
  valType: u8;
  mutable: boolean;
  bits: u64;
};

export type WasmHostResult =
  { ok: true; values: WasmVal[] } | { ok: false; error: string };

export type WasmHostFunc = (
  mem: Mut<WasmMemory>,
  args: Ref<WasmVal[]>,
) => WasmHostResult;

export type ExecResult =
  | { ok: true; values: WasmVal[]; fuelRemaining: i64 }
  | { ok: false; error: string; fuelRemaining: i64 };

export class WasmInstance {
  module: WasmModule;
  memories: WasmMemory[];
  tables: WasmTable[];
  globals: WasmGlobalInst[];
  allFuncTypeIndices: u32[];
  exportFuncs: Map<string, u32>;
  exportGlobals: Map<string, u32>;
  exportTables: Map<string, u32>;
  exportMemories: Map<string, u32>;
  maxCallDepth: i64;

  constructor(
    module: WasmModule,
    memories: WasmMemory[],
    tables: WasmTable[],
    globals: WasmGlobalInst[],
    allFuncTypeIndices: u32[],
    exportFuncs: Map<string, u32>,
    exportGlobals: Map<string, u32>,
    exportTables: Map<string, u32>,
    exportMemories: Map<string, u32>,
    maxCallDepth: i64,
  ) {
    this.module = module;
    this.memories = memories;
    this.tables = tables;
    this.globals = globals;
    this.allFuncTypeIndices = allFuncTypeIndices;
    this.exportFuncs = exportFuncs;
    this.exportGlobals = exportGlobals;
    this.exportTables = exportTables;
    this.exportMemories = exportMemories;
    this.maxCallDepth = maxCallDepth;
  }
}

class ExecState {
  fuelEnabled: boolean;
  fuel: i64;

  constructor(fuel: i64) {
    this.fuelEnabled = fuel >= 0;
    this.fuel = fuel >= 0 ? fuel : 0;
  }
}

type Label = {
  isLoop: boolean;
  startPc: u32;
  endPc: u32;
  stackHeight: usize;
  arity: usize;
};

// Bit-manipulation helpers.
function clz32(x: u32): u32 {
  if (x === 0) return 32;
  let n: u32 = 0;
  let v = x;
  while ((v & 0x80000000) === 0) {
    n += 1;
    v = v << 1;
  }
  return n;
}

function ctz32(x: u32): u32 {
  if (x === 0) return 32;
  let n: u32 = 0;
  let v = x;
  while ((v & 1) === 0) {
    n += 1;
    v = v >> 1;
  }
  return n;
}

function popcnt32(x: u32): u32 {
  let n: u32 = 0;
  let v = x;
  while (v !== 0) {
    n += v & 1;
    v = v >> 1;
  }
  return n;
}

function clz64(x: u64): u64 {
  if (x === 0) return 64;
  let n: u64 = 0;
  let v = x;
  const topBit: u64 = (1 as u64) << 63;
  while ((v & topBit) === 0) {
    n += 1;
    v = v << 1;
  }
  return n;
}

function ctz64(x: u64): u64 {
  if (x === 0) return 64;
  let n: u64 = 0;
  let v = x;
  while ((v & 1) === 0) {
    n += 1;
    v = v >> 1;
  }
  return n;
}

function popcnt64(x: u64): u64 {
  let n: u64 = 0;
  let v = x;
  while (v !== 0) {
    n += v & 1;
    v = v >> 1;
  }
  return n;
}

// IEEE-754 round-to-nearest-even for f64 (used by f32.nearest and f64.nearest).
function nearestF64(x: f64): f64 {
  const bits = f64ToBits(x);
  if (isNaNF64(bits)) return bitsToF64(CANON_NAN_F64);
  if (x === 0.0 || !Number.isFinite(x)) return x;
  const ax = Math.abs(x);
  if (ax >= 4503599627370496.0) return x;
  const fl = Math.floor(ax);
  const diff = ax - fl;
  let res = fl;
  if (diff > 0.5) {
    res = fl + 1.0;
  } else if (diff === 0.5) {
    const flInt = fl as i64;
    if ((flInt & 1) !== 0) res = fl + 1.0;
  }
  const signBit = bits & ((1 as u64) << 63);
  return bitsToF64(f64ToBits(res) | signBit);
}

function nearestF32(x: f32): f32 {
  const bits = f32ToBits(x);
  if (isNaNF32(bits)) return bitsToF32(CANON_NAN_F32);
  const d = x as f64;
  if (d === 0.0 || !Number.isFinite(d)) return x;
  const r = nearestF64(d) as f32;
  const signBit = bits & 0x80000000;
  return bitsToF32(f32ToBits(r) | signBit);
}

function wasmMinF32(aBits: u32, bBits: u32): u32 {
  if (isNaNF32(aBits) || isNaNF32(bBits)) return CANON_NAN_F32;
  const a = bitsToF32(aBits);
  const b = bitsToF32(bBits);
  if (a === (0.0 as f32) && b === (0.0 as f32)) {
    return (aBits | bBits) & 0x80000000;
  }
  return a < b ? aBits : bBits;
}

function wasmMaxF32(aBits: u32, bBits: u32): u32 {
  if (isNaNF32(aBits) || isNaNF32(bBits)) return CANON_NAN_F32;
  const a = bitsToF32(aBits);
  const b = bitsToF32(bBits);
  if (a === (0.0 as f32) && b === (0.0 as f32)) {
    return aBits & bBits & 0x80000000;
  }
  return a > b ? aBits : bBits;
}

function wasmMinF64(aBits: u64, bBits: u64): u64 {
  if (isNaNF64(aBits) || isNaNF64(bBits)) return CANON_NAN_F64;
  const a = bitsToF64(aBits);
  const b = bitsToF64(bBits);
  if (a === 0.0 && b === 0.0) {
    return (aBits | bBits) & ((1 as u64) << 63);
  }
  return a < b ? aBits : bBits;
}

function wasmMaxF64(aBits: u64, bBits: u64): u64 {
  if (isNaNF64(aBits) || isNaNF64(bBits)) return CANON_NAN_F64;
  const a = bitsToF64(aBits);
  const b = bitsToF64(bBits);
  if (a === 0.0 && b === 0.0) {
    return aBits & bBits & ((1 as u64) << 63);
  }
  return a > b ? aBits : bBits;
}

function sameFuncType(a: Ref<WasmFuncType>, b: Ref<WasmFuncType>): boolean {
  if (a.params.length !== b.params.length) return false;
  if (a.results.length !== b.results.length) return false;
  for (let i: usize = 0; i < a.params.length; i++) {
    if (a.params[i]! !== b.params[i]!) return false;
  }
  for (let i: usize = 0; i < a.results.length; i++) {
    if (a.results[i]! !== b.results[i]!) return false;
  }
  return true;
}

// Executes a function by index within `inst`, with raw u64 argument bit patterns.
export function executeFunction(
  inst: Mut<WasmInstance>,
  funcIdx: u32,
  args: Ref<WasmVal[]>,
  fuel: i64,
  hostFuncs: Ref<Map<u32, WasmHostFunc>>,
): ExecResult {
  let state = new ExecState(fuel);
  let argBits: u64[] = [];
  for (let i: usize = 0; i < args.length; i++) {
    argBits.push(args[i]!.bits);
  }
  const res = execFuncInternal(inst, funcIdx, argBits, state, 0, hostFuncs);
  if (!res.ok) {
    return { ok: false, error: res.error, fuelRemaining: state.fuel };
  }
  const typeIdx = inst.allFuncTypeIndices[funcIdx as usize]!;
  const ftype: Ref<WasmFuncType> = inst.module.types[typeIdx as usize]!;
  let values: WasmVal[] = [];
  for (let i: usize = 0; i < ftype.results.length; i++) {
    values.push({ kind: ftype.results[i]!, bits: res.values[i]! });
  }
  return { ok: true, values, fuelRemaining: state.fuel };
}

type InternalResult =
  { ok: true; values: u64[] } | { ok: false; error: string };

function execFuncInternal(
  inst: Mut<WasmInstance>,
  funcIdx: u32,
  argBits: Ref<u64[]>,
  state: Mut<ExecState>,
  depth: i64,
  hostFuncs: Ref<Map<u32, WasmHostFunc>>,
): InternalResult {
  if (depth >= inst.maxCallDepth) {
    return { ok: false, error: "wasm operand stack overflow" };
  }
  if (state.fuelEnabled) {
    if (state.fuel <= 0) {
      return { ok: false, error: "the plugin ran out of fuel" };
    }
    state.fuel -= 1;
  }

  // Imported function dispatch.
  if (funcIdx < inst.module.numImportedFuncs) {
    const hostFn = hostFuncs.get(funcIdx);
    if (hostFn === undefined) {
      return { ok: false, error: "unlinked import function called" };
    }
    const typeIdx = inst.allFuncTypeIndices[funcIdx as usize]!;
    const ftype: Ref<WasmFuncType> = inst.module.types[typeIdx as usize]!;
    let typedArgs: WasmVal[] = [];
    for (let i: usize = 0; i < ftype.params.length; i++) {
      typedArgs.push({ kind: ftype.params[i]!, bits: argBits[i]! });
    }
    let hostRes: WasmHostResult = { ok: false, error: "unreachable" };
    if (inst.memories.length > 0) {
      hostRes = hostFn!(inst.memories[0]!, typedArgs);
    } else {
      let dummyMem = new WasmMemory(0, true, 0, 0);
      hostRes = hostFn!(dummyMem, typedArgs);
    }
    if (!hostRes.ok) {
      return { ok: false, error: hostRes.error };
    }
    if (hostRes.values.length !== ftype.results.length) {
      return {
        ok: false,
        error: "host function returned wrong number of results",
      };
    }
    let outBits: u64[] = [];
    for (let i: usize = 0; i < hostRes.values.length; i++) {
      outBits.push(hostRes.values[i]!.bits);
    }
    return { ok: true, values: outBits };
  }

  const localFuncIdx = (funcIdx - inst.module.numImportedFuncs) as usize;
  const typeIdx = inst.module.bodies[localFuncIdx]!.typeIdx;
  const numResults = inst.module.types[typeIdx as usize]!.results.length;
  const numLocals = inst.module.bodies[localFuncIdx]!.locals.length;
  const codeLen = inst.module.bodies[localFuncIdx]!.code.length as u32;

  // Initialize locals: parameters followed by zero-initialized declared locals.
  let locals: u64[] = new Array(numLocals as i64).fill(0 as u64);
  for (let i: usize = 0; i < argBits.length; i++) {
    locals[i] = argBits[i]!;
  }

  let stack: u64[] = [];
  let labels: Label[] = [
    {
      isLoop: false,
      startPc: 0,
      endPc: codeLen > 0 ? codeLen - 1 : 0,
      stackHeight: 0,
      arity: numResults,
    },
  ];

  let pc: u32 = 0;

  while (pc < codeLen) {
    if (state.fuelEnabled) {
      if (state.fuel <= 0) {
        return { ok: false, error: "the plugin ran out of fuel" };
      }
      state.fuel -= 1;
    }

    const op = inst.module.bodies[localFuncIdx]!.code[pc as usize]!.op;
    const immA = inst.module.bodies[localFuncIdx]!.code[pc as usize]!.immA;
    const immB = inst.module.bodies[localFuncIdx]!.code[pc as usize]!.immB;
    const immC = inst.module.bodies[localFuncIdx]!.code[pc as usize]!.immC;

    if (op === OP_NOP) {
      pc += 1;
    } else if (op === OP_UNREACHABLE) {
      return { ok: false, error: "unreachable" };
    } else if (op === OP_BLOCK) {
      const paramCnt = (immA >> 32) as usize;
      const resultCnt = (immA & 0xffffffff) as usize;
      labels.push({
        isLoop: false,
        startPc: pc + 1,
        endPc: immC,
        stackHeight: stack.length - paramCnt,
        arity: resultCnt,
      });
      pc += 1;
    } else if (op === OP_LOOP) {
      const paramCnt = (immA >> 32) as usize;
      labels.push({
        isLoop: true,
        startPc: pc + 1,
        endPc: immC,
        stackHeight: stack.length - paramCnt,
        arity: paramCnt,
      });
      pc += 1;
    } else if (op === OP_IF) {
      const cond = (stack.pop()! as u32) !== 0;
      const paramCnt = (immA >> 32) as usize;
      const resultCnt = (immA & 0xffffffff) as usize;
      if (cond) {
        labels.push({
          isLoop: false,
          startPc: pc + 1,
          endPc: immC,
          stackHeight: stack.length - paramCnt,
          arity: resultCnt,
        });
        pc += 1;
      } else if (immB > 0) {
        labels.push({
          isLoop: false,
          startPc: immB + 1,
          endPc: immC,
          stackHeight: stack.length - paramCnt,
          arity: resultCnt,
        });
        pc = immB + 1;
      } else {
        pc = immC + 1;
      }
    } else if (op === OP_ELSE) {
      labels.pop();
      pc = immC + 1;
    } else if (op === OP_END) {
      labels.pop();
      if (labels.length === 0) {
        return { ok: true, values: stack };
      }
      pc += 1;
    } else if (op === OP_BR || op === OP_BR_IF || op === OP_BR_TABLE) {
      let take = true;
      let targetDepth: usize = 0;
      if (op === OP_BR) {
        targetDepth = immA as usize;
      } else if (op === OP_BR_IF) {
        const cond = (stack.pop()! as u32) !== 0;
        if (!cond) {
          take = false;
        } else {
          targetDepth = immA as usize;
        }
      } else {
        const idx = stack.pop()! as u32;
        const bt: Ref<WasmBrTable> =
          inst.module.bodies[localFuncIdx]!.brTables[immA as usize]!;
        if ((idx as usize) < bt.targets.length) {
          targetDepth = bt.targets[idx as usize]! as usize;
        } else {
          targetDepth = bt.defaultTarget as usize;
        }
      }
      if (!take) {
        pc += 1;
      } else {
        const targetIdx = labels.length - 1 - targetDepth;
        const targetIsLoop = labels[targetIdx]!.isLoop;
        const targetStartPc = labels[targetIdx]!.startPc;
        const targetEndPc = labels[targetIdx]!.endPc;
        const arity = labels[targetIdx]!.arity;
        const base = labels[targetIdx]!.stackHeight;
        if (arity > 0) {
          const srcStart = stack.length - arity;
          if (srcStart !== base) {
            for (let k: usize = 0; k < arity; k++) {
              stack[base + k] = stack[srcStart + k]!;
            }
          }
        }
        while (stack.length > base + arity) {
          stack.pop();
        }
        if (targetIsLoop) {
          while (labels.length > targetIdx + 1) {
            labels.pop();
          }
          pc = targetStartPc;
        } else {
          while (labels.length > targetIdx) {
            labels.pop();
          }
          if (labels.length === 0) {
            return { ok: true, values: stack };
          }
          pc = targetEndPc + 1;
        }
      }
    } else if (op === OP_RETURN) {
      const arity = numResults;
      let retVals: u64[] = [];
      const start = stack.length - arity;
      for (let i: usize = 0; i < arity; i++) {
        retVals.push(stack[start + i]!);
      }
      return { ok: true, values: retVals };
    } else if (op === OP_CALL) {
      const calleeIdx = immA as u32;
      const calleeTypeIdx = inst.allFuncTypeIndices[calleeIdx as usize]!;
      const nParams = inst.module.types[calleeTypeIdx as usize]!.params.length;
      let callArgs: u64[] = new Array(nParams as i64).fill(0 as u64);
      let k = nParams;
      while (k > 0) {
        k -= 1;
        callArgs[k] = stack.pop()!;
      }
      const callRes = execFuncInternal(
        inst,
        calleeIdx,
        callArgs,
        state,
        depth + 1,
        hostFuncs,
      );
      if (!callRes.ok) return callRes;
      for (let i: usize = 0; i < callRes.values.length; i++) {
        stack.push(callRes.values[i]!);
      }
      pc += 1;
    } else if (op === OP_CALL_INDIRECT) {
      const expectedTypeIdx = immA as u32;
      const elemIdx = stack.pop()! as u32;
      if (inst.tables.length === 0) {
        return { ok: false, error: "undefined element" };
      }
      if ((elemIdx as usize) >= inst.tables[0]!.elems.length) {
        return { ok: false, error: "undefined element" };
      }
      const targetFunc = inst.tables[0]!.elems[elemIdx as usize]!;
      if (targetFunc < 0) {
        return { ok: false, error: "uninitialized element" };
      }
      const calleeIdx = targetFunc as u32;
      const actualTypeIdx = inst.allFuncTypeIndices[calleeIdx as usize]!;
      if (
        !sameFuncType(
          inst.module.types[expectedTypeIdx as usize]!,
          inst.module.types[actualTypeIdx as usize]!,
        )
      ) {
        return { ok: false, error: "indirect call type mismatch" };
      }
      const nParams = inst.module.types[actualTypeIdx as usize]!.params.length;
      let callArgs: u64[] = new Array(nParams as i64).fill(0 as u64);
      let k = nParams;
      while (k > 0) {
        k -= 1;
        callArgs[k] = stack.pop()!;
      }
      const callRes = execFuncInternal(
        inst,
        calleeIdx,
        callArgs,
        state,
        depth + 1,
        hostFuncs,
      );
      if (!callRes.ok) return callRes;
      for (let i: usize = 0; i < callRes.values.length; i++) {
        stack.push(callRes.values[i]!);
      }
      pc += 1;
    } else if (op === OP_DROP) {
      stack.pop();
      pc += 1;
    } else if (op === OP_SELECT) {
      const c = (stack.pop()! as u32) !== 0;
      const v2 = stack.pop()!;
      const v1 = stack.pop()!;
      stack.push(c ? v1 : v2);
      pc += 1;
    } else if (op === OP_LOCAL_GET) {
      stack.push(locals[immA as usize]!);
      pc += 1;
    } else if (op === OP_LOCAL_SET) {
      locals[immA as usize] = stack.pop()!;
      pc += 1;
    } else if (op === OP_LOCAL_TEE) {
      const v = stack[stack.length - 1]!;
      locals[immA as usize] = v;
      pc += 1;
    } else if (op === OP_GLOBAL_GET) {
      stack.push(inst.globals[immA as usize]!.bits);
      pc += 1;
    } else if (op === OP_GLOBAL_SET) {
      inst.globals[immA as usize]!.bits = stack.pop()!;
      pc += 1;
    } else if (op >= OP_I32_LOAD && op <= OP_I64_STORE32) {
      const offset = immA as u32;
      if (op <= OP_I64_LOAD32_U) {
        const addr = stack.pop()! as u32;
        const width: u64 =
          op === OP_I32_LOAD8_S ||
          op === OP_I32_LOAD8_U ||
          op === OP_I64_LOAD8_S ||
          op === OP_I64_LOAD8_U
            ? 1
            : op === OP_I32_LOAD16_S ||
                op === OP_I32_LOAD16_U ||
                op === OP_I64_LOAD16_S ||
                op === OP_I64_LOAD16_U
              ? 2
              : op === OP_I32_LOAD ||
                  op === OP_F32_LOAD ||
                  op === OP_I64_LOAD32_S ||
                  op === OP_I64_LOAD32_U
                ? 4
                : 8;
        const ea = inst.memories[0]!.checkBounds(addr, offset, width);
        if (ea < 0) return { ok: false, error: "out of bounds memory access" };
        const e = ea as usize;
        if (op === OP_I32_LOAD || op === OP_F32_LOAD) {
          stack.push(inst.memories[0]!.loadU32(e) as u64);
        } else if (op === OP_I64_LOAD || op === OP_F64_LOAD) {
          stack.push(inst.memories[0]!.loadU64(e));
        } else if (op === OP_I32_LOAD8_S) {
          const s = inst.memories[0]!.loadU8(e) as i8 as i32;
          stack.push(s as u32 as u64);
        } else if (op === OP_I32_LOAD8_U) {
          stack.push(inst.memories[0]!.loadU8(e) as u64);
        } else if (op === OP_I32_LOAD16_S) {
          const s = inst.memories[0]!.loadU16(e) as i16 as i32;
          stack.push(s as u32 as u64);
        } else if (op === OP_I32_LOAD16_U) {
          stack.push(inst.memories[0]!.loadU16(e) as u64);
        } else if (op === OP_I64_LOAD8_S) {
          const s = inst.memories[0]!.loadU8(e) as i8 as i64;
          stack.push(s as u64);
        } else if (op === OP_I64_LOAD8_U) {
          stack.push(inst.memories[0]!.loadU8(e) as u64);
        } else if (op === OP_I64_LOAD16_S) {
          const s = inst.memories[0]!.loadU16(e) as i16 as i64;
          stack.push(s as u64);
        } else if (op === OP_I64_LOAD16_U) {
          stack.push(inst.memories[0]!.loadU16(e) as u64);
        } else if (op === OP_I64_LOAD32_S) {
          const s = inst.memories[0]!.loadU32(e) as i32 as i64;
          stack.push(s as u64);
        } else {
          stack.push(inst.memories[0]!.loadU32(e) as u64);
        }
      } else {
        const val = stack.pop()!;
        const addr = stack.pop()! as u32;
        const width: u64 =
          op === OP_I32_STORE8 || op === OP_I64_STORE8
            ? 1
            : op === OP_I32_STORE16 || op === OP_I64_STORE16
              ? 2
              : op === OP_I32_STORE ||
                  op === OP_F32_STORE ||
                  op === OP_I64_STORE32
                ? 4
                : 8;
        const ea = inst.memories[0]!.checkBounds(addr, offset, width);
        if (ea < 0) return { ok: false, error: "out of bounds memory access" };
        const e = ea as usize;
        if (op === OP_I32_STORE8 || op === OP_I64_STORE8) {
          inst.memories[0]!.storeU8(e, (val & 0xff) as u8);
        } else if (op === OP_I32_STORE16 || op === OP_I64_STORE16) {
          inst.memories[0]!.storeU16(e, (val & 0xffff) as u16);
        } else if (
          op === OP_I32_STORE ||
          op === OP_F32_STORE ||
          op === OP_I64_STORE32
        ) {
          inst.memories[0]!.storeU32(e, (val & 0xffffffff) as u32);
        } else {
          inst.memories[0]!.storeU64(e, val);
        }
      }
      pc += 1;
    } else if (op === OP_MEMORY_SIZE) {
      stack.push(inst.memories[0]!.sizePages() as u64);
      pc += 1;
    } else if (op === OP_MEMORY_GROW) {
      const delta = stack.pop()! as u32;
      const prev = inst.memories[0]!.grow(delta);
      stack.push(prev as u64);
      pc += 1;
    } else if (
      op === OP_I32_CONST ||
      op === OP_I64_CONST ||
      op === OP_F32_CONST ||
      op === OP_F64_CONST
    ) {
      stack.push(immA);
      pc += 1;
    } else {
      const numErr = execNumericOp(op, stack);
      if (numErr !== "") {
        return { ok: false, error: numErr };
      }
      pc += 1;
    }
  }

  return { ok: true, values: stack };
}

function execNumericOp(op: u8, stack: Mut<u64[]>): string {
  // i32 comparisons.
  if (op === OP_I32_EQZ) {
    const a = stack.pop()! as u32;
    stack.push(a === 0 ? 1 : 0);
    return "";
  }
  if (op >= OP_I32_EQ && op <= OP_I32_GE_U) {
    const b = stack.pop()! as u32;
    const a = stack.pop()! as u32;
    let res = false;
    if (op === OP_I32_EQ) res = a === b;
    else if (op === OP_I32_NE) res = a !== b;
    else if (op === OP_I32_LT_S) res = (a as i32) < (b as i32);
    else if (op === OP_I32_LT_U) res = a < b;
    else if (op === OP_I32_GT_S) res = (a as i32) > (b as i32);
    else if (op === OP_I32_GT_U) res = a > b;
    else if (op === OP_I32_LE_S) res = (a as i32) <= (b as i32);
    else if (op === OP_I32_LE_U) res = a <= b;
    else if (op === OP_I32_GE_S) res = (a as i32) >= (b as i32);
    else res = a >= b;
    stack.push(res ? 1 : 0);
    return "";
  }

  // i64 comparisons.
  if (op === OP_I64_EQZ) {
    const a = stack.pop()!;
    stack.push(a === 0 ? 1 : 0);
    return "";
  }
  if (op >= OP_I64_EQ && op <= OP_I64_GE_U) {
    const b = stack.pop()!;
    const a = stack.pop()!;
    let res = false;
    if (op === OP_I64_EQ) res = a === b;
    else if (op === OP_I64_NE) res = a !== b;
    else if (op === OP_I64_LT_S) res = (a as i64) < (b as i64);
    else if (op === OP_I64_LT_U) res = a < b;
    else if (op === OP_I64_GT_S) res = (a as i64) > (b as i64);
    else if (op === OP_I64_GT_U) res = a > b;
    else if (op === OP_I64_LE_S) res = (a as i64) <= (b as i64);
    else if (op === OP_I64_LE_U) res = a <= b;
    else if (op === OP_I64_GE_S) res = (a as i64) >= (b as i64);
    else res = a >= b;
    stack.push(res ? 1 : 0);
    return "";
  }

  // f32 comparisons.
  if (op >= OP_F32_EQ && op <= OP_F32_GE) {
    const b = bitsToF32(stack.pop()! as u32);
    const a = bitsToF32(stack.pop()! as u32);
    let res = false;
    if (op === OP_F32_EQ) res = a === b;
    else if (op === OP_F32_NE) res = a !== b;
    else if (op === OP_F32_LT) res = a < b;
    else if (op === OP_F32_GT) res = a > b;
    else if (op === OP_F32_LE) res = a <= b;
    else res = a >= b;
    stack.push(res ? 1 : 0);
    return "";
  }

  // f64 comparisons.
  if (op >= OP_F64_EQ && op <= OP_F64_GE) {
    const b = bitsToF64(stack.pop()!);
    const a = bitsToF64(stack.pop()!);
    let res = false;
    if (op === OP_F64_EQ) res = a === b;
    else if (op === OP_F64_NE) res = a !== b;
    else if (op === OP_F64_LT) res = a < b;
    else if (op === OP_F64_GT) res = a > b;
    else if (op === OP_F64_LE) res = a <= b;
    else res = a >= b;
    stack.push(res ? 1 : 0);
    return "";
  }

  // i32 unary & binary.
  if (op === OP_I32_CLZ) {
    const x = stack.pop()! as u32;
    stack.push(clz32(x) as u64);
    return "";
  }
  if (op === OP_I32_CTZ) {
    const x = stack.pop()! as u32;
    stack.push(ctz32(x) as u64);
    return "";
  }
  if (op === OP_I32_POPCNT) {
    const x = stack.pop()! as u32;
    stack.push(popcnt32(x) as u64);
    return "";
  }
  if (op >= OP_I32_ADD && op <= OP_I32_ROTR) {
    const b = stack.pop()! as u32;
    const a = stack.pop()! as u32;
    if (op === OP_I32_ADD) {
      stack.push(a.wrappingAdd(b) as u64);
    } else if (op === OP_I32_SUB) {
      stack.push(a.wrappingSub(b) as u64);
    } else if (op === OP_I32_MUL) {
      stack.push(a.wrappingMul(b) as u64);
    } else if (op === OP_I32_DIV_S) {
      if (b === 0) return "integer divide by zero";
      if (a === 0x80000000 && b === 0xffffffff) return "integer overflow";
      stack.push(((a as i32) / (b as i32)) as u32 as u64);
    } else if (op === OP_I32_DIV_U) {
      if (b === 0) return "integer divide by zero";
      stack.push((a / b) as u64);
    } else if (op === OP_I32_REM_S) {
      if (b === 0) return "integer divide by zero";
      if (a === 0x80000000 && b === 0xffffffff) {
        stack.push(0);
      } else {
        stack.push(((a as i32) % (b as i32)) as u32 as u64);
      }
    } else if (op === OP_I32_REM_U) {
      if (b === 0) return "integer divide by zero";
      stack.push((a % b) as u64);
    } else if (op === OP_I32_AND) {
      stack.push((a & b) as u64);
    } else if (op === OP_I32_OR) {
      stack.push((a | b) as u64);
    } else if (op === OP_I32_XOR) {
      stack.push((a ^ b) as u64);
    } else if (op === OP_I32_SHL) {
      stack.push((a << (b & 31)) as u64);
    } else if (op === OP_I32_SHR_S) {
      stack.push(((a as i32) >> ((b & 31) as i32)) as u32 as u64);
    } else if (op === OP_I32_SHR_U) {
      stack.push((a >> (b & 31)) as u64);
    } else if (op === OP_I32_ROTL) {
      const k = b & 31;
      const r = k === 0 ? a : (a << k) | (a >> (32 - k));
      stack.push(r as u64);
    } else {
      const k = b & 31;
      const r = k === 0 ? a : (a >> k) | (a << (32 - k));
      stack.push(r as u64);
    }
    return "";
  }

  // i64 unary & binary.
  if (op === OP_I64_CLZ) {
    const x = stack.pop()!;
    stack.push(clz64(x));
    return "";
  }
  if (op === OP_I64_CTZ) {
    const x = stack.pop()!;
    stack.push(ctz64(x));
    return "";
  }
  if (op === OP_I64_POPCNT) {
    const x = stack.pop()!;
    stack.push(popcnt64(x));
    return "";
  }
  if (op >= OP_I64_ADD && op <= OP_I64_ROTR) {
    const b = stack.pop()!;
    const a = stack.pop()!;
    if (op === OP_I64_ADD) {
      stack.push(a.wrappingAdd(b));
    } else if (op === OP_I64_SUB) {
      stack.push(a.wrappingSub(b));
    } else if (op === OP_I64_MUL) {
      stack.push(a.wrappingMul(b));
    } else if (op === OP_I64_DIV_S) {
      if (b === 0) return "integer divide by zero";
      if (a === (1 as u64) << 63 && b === (-1 as i64 as u64)) {
        return "integer overflow";
      }
      stack.push(((a as i64) / (b as i64)) as u64);
    } else if (op === OP_I64_DIV_U) {
      if (b === 0) return "integer divide by zero";
      stack.push(a / b);
    } else if (op === OP_I64_REM_S) {
      if (b === 0) return "integer divide by zero";
      if (a === (1 as u64) << 63 && b === (-1 as i64 as u64)) {
        stack.push(0);
      } else {
        stack.push(((a as i64) % (b as i64)) as u64);
      }
    } else if (op === OP_I64_REM_U) {
      if (b === 0) return "integer divide by zero";
      stack.push(a % b);
    } else if (op === OP_I64_AND) {
      stack.push(a & b);
    } else if (op === OP_I64_OR) {
      stack.push(a | b);
    } else if (op === OP_I64_XOR) {
      stack.push(a ^ b);
    } else if (op === OP_I64_SHL) {
      stack.push(a << (b & 63));
    } else if (op === OP_I64_SHR_S) {
      stack.push(((a as i64) >> ((b & 63) as i64)) as u64);
    } else if (op === OP_I64_SHR_U) {
      stack.push(a >> (b & 63));
    } else if (op === OP_I64_ROTL) {
      const k = b & 63;
      const r = k === 0 ? a : (a << k) | (a >> (64 - k));
      stack.push(r);
    } else {
      const k = b & 63;
      const r = k === 0 ? a : (a >> k) | (a << (64 - k));
      stack.push(r);
    }
    return "";
  }

  // f32 unary.
  if (op >= OP_F32_ABS && op <= OP_F32_SQRT) {
    const aBits = stack.pop()! as u32;
    if (op === OP_F32_ABS) {
      stack.push((aBits & 0x7fffffff) as u64);
    } else if (op === OP_F32_NEG) {
      stack.push((aBits ^ 0x80000000) as u64);
    } else if (op === OP_F32_CEIL) {
      const r = Math.ceil(bitsToF32(aBits) as f64) as f32;
      stack.push(f32ToBits(r) as u64);
    } else if (op === OP_F32_FLOOR) {
      const r = Math.floor(bitsToF32(aBits) as f64) as f32;
      stack.push(f32ToBits(r) as u64);
    } else if (op === OP_F32_TRUNC) {
      const r = Math.trunc(bitsToF32(aBits) as f64) as f32;
      stack.push(f32ToBits(r) as u64);
    } else if (op === OP_F32_NEAREST) {
      stack.push(f32ToBits(nearestF32(bitsToF32(aBits))) as u64);
    } else {
      const r = Math.sqrt(bitsToF32(aBits) as f64) as f32;
      stack.push(f32ToBits(r) as u64);
    }
    return "";
  }

  // f32 binary.
  if (op >= OP_F32_ADD && op <= OP_F32_COPYSIGN) {
    const bBits = stack.pop()! as u32;
    const aBits = stack.pop()! as u32;
    if (op === OP_F32_ADD) {
      stack.push(f32ToBits(bitsToF32(aBits) + bitsToF32(bBits)) as u64);
    } else if (op === OP_F32_SUB) {
      stack.push(f32ToBits(bitsToF32(aBits) - bitsToF32(bBits)) as u64);
    } else if (op === OP_F32_MUL) {
      stack.push(f32ToBits(bitsToF32(aBits) * bitsToF32(bBits)) as u64);
    } else if (op === OP_F32_DIV) {
      stack.push(f32ToBits(bitsToF32(aBits) / bitsToF32(bBits)) as u64);
    } else if (op === OP_F32_MIN) {
      stack.push(wasmMinF32(aBits, bBits) as u64);
    } else if (op === OP_F32_MAX) {
      stack.push(wasmMaxF32(aBits, bBits) as u64);
    } else {
      stack.push(((aBits & 0x7fffffff) | (bBits & 0x80000000)) as u64);
    }
    return "";
  }

  // f64 unary.
  if (op >= OP_F64_ABS && op <= OP_F64_SQRT) {
    const aBits = stack.pop()!;
    if (op === OP_F64_ABS) {
      stack.push(aBits & (0x7fffffffffffffff as u64));
    } else if (op === OP_F64_NEG) {
      stack.push(aBits ^ ((1 as u64) << 63));
    } else if (op === OP_F64_CEIL) {
      stack.push(f64ToBits(Math.ceil(bitsToF64(aBits))));
    } else if (op === OP_F64_FLOOR) {
      stack.push(f64ToBits(Math.floor(bitsToF64(aBits))));
    } else if (op === OP_F64_TRUNC) {
      stack.push(f64ToBits(Math.trunc(bitsToF64(aBits))));
    } else if (op === OP_F64_NEAREST) {
      stack.push(f64ToBits(nearestF64(bitsToF64(aBits))));
    } else {
      stack.push(f64ToBits(Math.sqrt(bitsToF64(aBits))));
    }
    return "";
  }

  // f64 binary.
  if (op >= OP_F64_ADD && op <= OP_F64_COPYSIGN) {
    const bBits = stack.pop()!;
    const aBits = stack.pop()!;
    if (op === OP_F64_ADD) {
      stack.push(f64ToBits(bitsToF64(aBits) + bitsToF64(bBits)));
    } else if (op === OP_F64_SUB) {
      stack.push(f64ToBits(bitsToF64(aBits) - bitsToF64(bBits)));
    } else if (op === OP_F64_MUL) {
      stack.push(f64ToBits(bitsToF64(aBits) * bitsToF64(bBits)));
    } else if (op === OP_F64_DIV) {
      stack.push(f64ToBits(bitsToF64(aBits) / bitsToF64(bBits)));
    } else if (op === OP_F64_MIN) {
      stack.push(wasmMinF64(aBits, bBits));
    } else if (op === OP_F64_MAX) {
      stack.push(wasmMaxF64(aBits, bBits));
    } else {
      stack.push(
        (aBits & (0x7fffffffffffffff as u64)) | (bBits & ((1 as u64) << 63)),
      );
    }
    return "";
  }

  // Conversions and reinterprets.
  const a = stack.pop()!;
  if (op === OP_I32_WRAP_I64) {
    stack.push(a & 0xffffffff);
  } else if (op === OP_I32_TRUNC_F32_S) {
    const bits = a as u32;
    if (isNaNF32(bits)) return "invalid conversion to integer";
    const x = bitsToF32(bits) as f64;
    if (x < -2147483648.0 || x >= 2147483648.0) return "integer overflow";
    stack.push(x as i32 as u32 as u64);
  } else if (op === OP_I32_TRUNC_F32_U) {
    const bits = a as u32;
    if (isNaNF32(bits)) return "invalid conversion to integer";
    const x = bitsToF32(bits) as f64;
    if (x <= -1.0 || x >= 4294967296.0) return "integer overflow";
    stack.push(x as u32 as u64);
  } else if (op === OP_I32_TRUNC_F64_S) {
    if (isNaNF64(a)) return "invalid conversion to integer";
    const x = bitsToF64(a);
    if (x <= -2147483649.0 || x >= 2147483648.0) return "integer overflow";
    stack.push(x as i32 as u32 as u64);
  } else if (op === OP_I32_TRUNC_F64_U) {
    if (isNaNF64(a)) return "invalid conversion to integer";
    const x = bitsToF64(a);
    if (x <= -1.0 || x >= 4294967296.0) return "integer overflow";
    stack.push(x as u32 as u64);
  } else if (op === OP_I64_EXTEND_I32_S) {
    const s = a as u32 as i32 as i64;
    stack.push(s as u64);
  } else if (op === OP_I64_EXTEND_I32_U) {
    stack.push(a & 0xffffffff);
  } else if (op === OP_I64_TRUNC_F32_S) {
    const bits = a as u32;
    if (isNaNF32(bits)) return "invalid conversion to integer";
    const x = bitsToF32(bits) as f64;
    if (x < -9223372036854775808.0 || x >= 9223372036854775808.0) {
      return "integer overflow";
    }
    stack.push(x as i64 as u64);
  } else if (op === OP_I64_TRUNC_F32_U) {
    const bits = a as u32;
    if (isNaNF32(bits)) return "invalid conversion to integer";
    const x = bitsToF32(bits) as f64;
    if (x <= -1.0 || x >= 18446744073709551616.0) return "integer overflow";
    stack.push(x as u64);
  } else if (op === OP_I64_TRUNC_F64_S) {
    if (isNaNF64(a)) return "invalid conversion to integer";
    const x = bitsToF64(a);
    if (x < -9223372036854775808.0 || x >= 9223372036854775808.0) {
      return "integer overflow";
    }
    stack.push(x as i64 as u64);
  } else if (op === OP_I64_TRUNC_F64_U) {
    if (isNaNF64(a)) return "invalid conversion to integer";
    const x = bitsToF64(a);
    if (x <= -1.0 || x >= 18446744073709551616.0) return "integer overflow";
    stack.push(x as u64);
  } else if (op === OP_F32_CONVERT_I32_S) {
    const v = a as u32 as i32 as f32;
    stack.push(f32ToBits(v) as u64);
  } else if (op === OP_F32_CONVERT_I32_U) {
    const v = a as u32 as f32;
    stack.push(f32ToBits(v) as u64);
  } else if (op === OP_F32_CONVERT_I64_S) {
    const v = a as i64 as f32;
    stack.push(f32ToBits(v) as u64);
  } else if (op === OP_F32_CONVERT_I64_U) {
    const v = a as f32;
    stack.push(f32ToBits(v) as u64);
  } else if (op === OP_F32_DEMOTE_F64) {
    const v = bitsToF64(a) as f32;
    stack.push(f32ToBits(v) as u64);
  } else if (op === OP_F64_CONVERT_I32_S) {
    const v = a as u32 as i32 as f64;
    stack.push(f64ToBits(v));
  } else if (op === OP_F64_CONVERT_I32_U) {
    const v = a as u32 as f64;
    stack.push(f64ToBits(v));
  } else if (op === OP_F64_CONVERT_I64_S) {
    const v = a as i64 as f64;
    stack.push(f64ToBits(v));
  } else if (op === OP_F64_CONVERT_I64_U) {
    const v = a as f64;
    stack.push(f64ToBits(v));
  } else if (op === OP_F64_PROMOTE_F32) {
    const v = bitsToF32(a as u32) as f64;
    stack.push(f64ToBits(v));
  } else if (op === OP_I32_REINTERPRET_F32 || op === OP_F32_REINTERPRET_I32) {
    stack.push(a & 0xffffffff);
  } else if (op === OP_I64_REINTERPRET_F64 || op === OP_F64_REINTERPRET_I64) {
    stack.push(a);
  } else if (op === OP_I32_EXTEND8_S) {
    const s = (a & 0xff) as u8 as i8 as i32;
    stack.push(s as u32 as u64);
  } else if (op === OP_I32_EXTEND16_S) {
    const s = (a & 0xffff) as u16 as i16 as i32;
    stack.push(s as u32 as u64);
  } else if (op === OP_I64_EXTEND8_S) {
    const s = (a & 0xff) as u8 as i8 as i64;
    stack.push(s as u64);
  } else if (op === OP_I64_EXTEND16_S) {
    const s = (a & 0xffff) as u16 as i16 as i64;
    stack.push(s as u64);
  } else if (op === OP_I64_EXTEND32_S) {
    const s = (a & 0xffffffff) as u32 as i32 as i64;
    stack.push(s as u64);
  } else {
    return `unimplemented opcode 0x${op.toString(16)}`;
  }
  return "";
}
