// Pure-Fish WebAssembly host API: module instantiation, host function imports,
// linear memory slice read/write helpers, exported function/global/table access,
// and handle-based plugin registry for the C-ABI bridge.

import {
  decodeModule,
  INIT_CONST,
  KIND_FUNC,
  KIND_GLOBAL,
  KIND_MEM,
  KIND_TABLE,
  VAL_F32,
  VAL_F64,
  VAL_I32,
  VAL_I64,
  WASM_MAX_PAGES,
  WASM_PAGE_SIZE,
  type WasmDataSeg,
  type WasmElemSeg,
  type WasmExport,
  type WasmFuncType,
  type WasmGlobalDef,
  type WasmImport,
  type WasmInitExpr,
  type WasmLimits,
  type WasmModule,
} from "./wasm_decode.fsh";
import {
  DEFAULT_MAX_CALL_DEPTH,
  executeFunction,
  wasmF32,
  wasmF64,
  wasmI32,
  wasmI64,
  WasmInstance,
  WasmMemory,
  WasmTable,
  wasmValAsF32,
  wasmValAsF64,
  wasmValAsI32,
  wasmValAsI64,
  type ExecResult,
  type WasmGlobalInst,
  type WasmHostFunc,
  type WasmHostResult,
  type WasmVal,
} from "./wasm_exec.fsh";

export type WasmHostImport = {
  module: string;
  name: string;
  handler: WasmHostFunc;
};

export type WasmGlobalImport = {
  module: string;
  name: string;
  value: WasmVal;
};

export type WasmInstantiateOptions = {
  maxMemoryPages?: i64;
  maxMemoryBytes?: i64;
  maxCallDepth?: i64;
  startFuel?: i64;
  imports?: WasmHostImport[];
  globalImports?: WasmGlobalImport[];
};

export type InstantiateResult =
  | { ok: true; instance: WasmInstance; hostFuncs: Map<u32, WasmHostFunc> }
  | { ok: false; error: string };

export type MemoryReadResult =
  { ok: true; bytes: u8[] } | { ok: false; error: string };

export type MemoryWriteResult = { ok: true } | { ok: false; error: string };

export type ExportFuncInfo = {
  name: string;
  params: u8[];
  results: u8[];
};

function evalInitExpr(
  expr: Ref<WasmInitExpr>,
  globals: Ref<WasmGlobalInst[]>,
): u64 {
  if (expr.kind === INIT_CONST) {
    return expr.bits;
  }
  return globals[expr.globalIdx as usize]!.bits;
}

// Decodes, validates, and instantiates a WebAssembly 1.0 binary module.
export function instantiateModule(
  bytes: Ref<u8[]>,
  options: WasmInstantiateOptions = {},
): InstantiateResult {
  const decoded = decodeModule(bytes);
  if (!decoded.ok) {
    return { ok: false, error: decoded.error };
  }
  return instantiateDecoded(decoded.module, options);
}

// Instantiates an already decoded and validated WebAssembly module.
export function instantiateDecoded(
  mod: WasmModule,
  options: WasmInstantiateOptions = {},
): InstantiateResult {
  const maxMemPagesOpt = options.maxMemoryPages ?? 0;
  const maxMemBytesOpt = options.maxMemoryBytes ?? 0;
  const maxCallDepth = options.maxCallDepth ?? DEFAULT_MAX_CALL_DEPTH;
  const startFuel = options.startFuel ?? -1;

  // Compute effective memory byte cap.
  let maxBytesLimit: u64 = 0;
  if (maxMemPagesOpt > 0) {
    maxBytesLimit = (maxMemPagesOpt as u64) * WASM_PAGE_SIZE;
  }
  if (maxMemBytesOpt > 0) {
    const b = maxMemBytesOpt as u64;
    if (maxBytesLimit === 0 || b < maxBytesLimit) {
      maxBytesLimit = b;
    }
  }

  // Link imported functions and build complete function type index table.
  let hostFuncs = new Map<u32, WasmHostFunc>();
  let allFuncTypeIndices: u32[] = [];
  let memories: WasmMemory[] = [];
  let tables: WasmTable[] = [];
  let globals: WasmGlobalInst[] = [];

  let funcImportIdx: u32 = 0;
  for (let i: usize = 0; i < mod.imports.length; i++) {
    const imp: Ref<WasmImport> = mod.imports[i]!;
    if (imp.kind === KIND_FUNC) {
      allFuncTypeIndices.push(imp.typeIdx);
      if (options.imports !== undefined) {
        for (let j: usize = 0; j < options.imports!.length; j++) {
          const h: Ref<WasmHostImport> = options.imports![j]!;
          if (h.module === imp.module && h.name === imp.name) {
            hostFuncs.set(funcImportIdx, h.handler.clone());
            break;
          }
        }
      }
      funcImportIdx += 1;
    } else if (imp.kind === KIND_TABLE) {
      tables.push(
        new WasmTable(
          imp.tableLimits.min,
          imp.tableLimits.hasMax,
          imp.tableLimits.max,
        ),
      );
    } else if (imp.kind === KIND_MEM) {
      const startPages = imp.memLimits.min;
      if (maxMemPagesOpt > 0 && (startPages as i64) > maxMemPagesOpt) {
        return {
          ok: false,
          error: `the module starts with ${startPages} pages of memory, more than maxMemoryPages, ${maxMemPagesOpt}`,
        };
      }
      if (
        maxBytesLimit > 0 &&
        (startPages as u64) * WASM_PAGE_SIZE > maxBytesLimit
      ) {
        return {
          ok: false,
          error: `the module starts with ${(startPages as u64) * WASM_PAGE_SIZE} bytes of memory, more than maxMemoryBytes, ${maxBytesLimit}`,
        };
      }
      memories.push(
        new WasmMemory(
          startPages,
          imp.memLimits.hasMax,
          imp.memLimits.max,
          maxBytesLimit,
        ),
      );
    } else if (imp.kind === KIND_GLOBAL) {
      let bits: u64 = 0;
      if (options.globalImports !== undefined) {
        for (let j: usize = 0; j < options.globalImports!.length; j++) {
          const gi: Ref<WasmGlobalImport> = options.globalImports![j]!;
          if (gi.module === imp.module && gi.name === imp.name) {
            if (gi.value.kind !== imp.globalValType) {
              return {
                ok: false,
                error: `global import ${imp.module}.${imp.name} type mismatch`,
              };
            }
            bits = gi.value.bits;
            break;
          }
        }
      }
      globals.push({
        valType: imp.globalValType,
        mutable: imp.globalMutable,
        bits,
      });
    }
  }

  for (let i: usize = 0; i < mod.funcTypeIndices.length; i++) {
    allFuncTypeIndices.push(mod.funcTypeIndices[i]!);
  }

  // Instantiate defined tables.
  for (let i: usize = 0; i < mod.tables.length; i++) {
    const lim: Ref<WasmLimits> = mod.tables[i]!;
    tables.push(new WasmTable(lim.min, lim.hasMax, lim.max));
  }

  // Instantiate defined memories with limit checks.
  for (let i: usize = 0; i < mod.memories.length; i++) {
    const lim: Ref<WasmLimits> = mod.memories[i]!;
    const startPages = lim.min;
    if (maxMemPagesOpt > 0 && (startPages as i64) > maxMemPagesOpt) {
      return {
        ok: false,
        error: `the module starts with ${startPages} pages of memory, more than maxMemoryPages, ${maxMemPagesOpt}`,
      };
    }
    if (
      maxBytesLimit > 0 &&
      (startPages as u64) * WASM_PAGE_SIZE > maxBytesLimit
    ) {
      return {
        ok: false,
        error: `the module starts with ${(startPages as u64) * WASM_PAGE_SIZE} bytes of memory, more than maxMemoryBytes, ${maxBytesLimit}`,
      };
    }
    memories.push(
      new WasmMemory(startPages, lim.hasMax, lim.max, maxBytesLimit),
    );
  }

  // Instantiate defined globals.
  for (let i: usize = 0; i < mod.globals.length; i++) {
    const gd: Ref<WasmGlobalDef> = mod.globals[i]!;
    const bits = evalInitExpr(gd.init, globals);
    globals.push({
      valType: gd.valType,
      mutable: gd.mutable,
      bits,
    });
  }

  // Validate and apply active element segments.
  for (let i: usize = 0; i < mod.elements.length; i++) {
    const seg: Ref<WasmElemSeg> = mod.elements[i]!;
    const tblIdx = seg.tableIdx as usize;
    const offset = evalInitExpr(seg.offset, globals) as u32;
    const end = (offset as u64) + (seg.funcIndices.length as u64);
    if (end > (tables[tblIdx]!.elems.length as u64)) {
      return { ok: false, error: "elements segment does not fit" };
    }
    for (let j: usize = 0; j < seg.funcIndices.length; j++) {
      tables[tblIdx]!.elems[(offset as usize) + j] = seg.funcIndices[j]! as i32;
    }
  }

  // Validate and apply active data segments.
  for (let i: usize = 0; i < mod.dataSegs.length; i++) {
    const seg: Ref<WasmDataSeg> = mod.dataSegs[i]!;
    const memIdx = seg.memIdx as usize;
    const offset = evalInitExpr(seg.offset, globals) as u32;
    const end = (offset as u64) + (seg.data.length as u64);
    if (end > (memories[memIdx]!.data.length as u64)) {
      return { ok: false, error: "data segment does not fit" };
    }
    for (let j: usize = 0; j < seg.data.length; j++) {
      memories[memIdx]!.data[(offset as usize) + j] = seg.data[j]!;
    }
  }

  // Build export maps.
  let exportFuncs = new Map<string, u32>();
  let exportGlobals = new Map<string, u32>();
  let exportTables = new Map<string, u32>();
  let exportMemories = new Map<string, u32>();
  for (let i: usize = 0; i < mod.exports.length; i++) {
    const ex: Ref<WasmExport> = mod.exports[i]!;
    if (ex.kind === KIND_FUNC) exportFuncs.set(ex.name, ex.index);
    else if (ex.kind === KIND_GLOBAL) exportGlobals.set(ex.name, ex.index);
    else if (ex.kind === KIND_TABLE) exportTables.set(ex.name, ex.index);
    else if (ex.kind === KIND_MEM) exportMemories.set(ex.name, ex.index);
  }

  const hasStart = mod.hasStart;
  const startFunc = mod.startFunc;

  let inst = new WasmInstance(
    mod,
    memories,
    tables,
    globals,
    allFuncTypeIndices,
    exportFuncs,
    exportGlobals,
    exportTables,
    exportMemories,
    maxCallDepth,
  );

  // Run start function if present.
  if (hasStart) {
    const startRes = executeFunction(inst, startFunc, [], startFuel, hostFuncs);
    if (!startRes.ok) {
      return { ok: false, error: startRes.error };
    }
  }

  return { ok: true, instance: inst, hostFuncs };
}

// Invokes an exported function by name with typed arguments and optional fuel limit (-1 = unbounded).
export function callExport(
  inst: Mut<WasmInstance>,
  name: string,
  args: Ref<WasmVal[]>,
  fuel: i64 = -1,
): ExecResult {
  const empty = new Map<u32, WasmHostFunc>();
  return callExportWithImports(inst, name, args, empty, fuel);
}

// Invokes an exported function by name with linked host import callbacks.
export function callExportWithImports(
  inst: Mut<WasmInstance>,
  name: string,
  args: Ref<WasmVal[]>,
  hostFuncs: Ref<Map<u32, WasmHostFunc>>,
  fuel: i64 = -1,
): ExecResult {
  const fIdx = inst.exportFuncs.get(name);
  if (fIdx === undefined) {
    return {
      ok: false,
      error: "the plugin exports no such function",
      fuelRemaining: fuel >= 0 ? fuel : 0,
    };
  }
  const typeIdx = inst.allFuncTypeIndices[fIdx! as usize]!;
  const ftype: Ref<WasmFuncType> = inst.module.types[typeIdx as usize]!;
  if (args.length !== ftype.params.length) {
    return {
      ok: false,
      error: `wrong argument count: expected ${ftype.params.length}, got ${args.length}`,
      fuelRemaining: fuel >= 0 ? fuel : 0,
    };
  }
  for (let i: usize = 0; i < args.length; i++) {
    if (args[i]!.kind !== ftype.params[i]!) {
      return {
        ok: false,
        error: `argument ${i} type mismatch`,
        fuelRemaining: fuel >= 0 ? fuel : 0,
      };
    }
  }
  return executeFunction(inst, fIdx!, args, fuel, hostFuncs);
}

// Reads a slice of bytes from the instance's default linear memory.
export function readMemory(
  inst: Ref<WasmInstance>,
  offset: u32,
  length: u32,
): MemoryReadResult {
  if (inst.memories.length === 0) {
    return { ok: false, error: "instance has no linear memory" };
  }
  const mem: Ref<WasmMemory> = inst.memories[0]!;
  const ea = mem.checkBounds(offset, 0, length as u64);
  if (ea < 0) {
    return { ok: false, error: "out of bounds memory read" };
  }
  const start = ea as usize;
  let out: u8[] = [];
  for (let i: usize = 0; i < (length as usize); i++) {
    out.push(mem.data[start + i]!);
  }
  return { ok: true, bytes: out };
}

// Writes a slice of bytes into the instance's default linear memory.
export function writeMemory(
  inst: Mut<WasmInstance>,
  offset: u32,
  bytes: Ref<u8[]>,
): MemoryWriteResult {
  if (inst.memories.length === 0) {
    return { ok: false, error: "instance has no linear memory" };
  }
  const ea = inst.memories[0]!.checkBounds(offset, 0, bytes.length as u64);
  if (ea < 0) {
    return { ok: false, error: "out of bounds memory write" };
  }
  const start = ea as usize;
  for (let i: usize = 0; i < bytes.length; i++) {
    inst.memories[0]!.data[start + i] = bytes[i]!;
  }
  return { ok: true };
}

// Reads an exported global's current value.
export function getExportGlobal(
  inst: Ref<WasmInstance>,
  name: string,
): WasmVal | undefined {
  const idx = inst.exportGlobals.get(name);
  if (idx === undefined) return undefined;
  const g: Ref<WasmGlobalInst> = inst.globals[idx! as usize]!;
  return { kind: g.valType, bits: g.bits };
}

// Sets a mutable exported global's value.
export function setExportGlobal(
  inst: Mut<WasmInstance>,
  name: string,
  val: WasmVal,
): { ok: true } | { ok: false; error: string } {
  const idx = inst.exportGlobals.get(name);
  if (idx === undefined) {
    return { ok: false, error: `no exported global '${name}'` };
  }
  const g: Ref<WasmGlobalInst> = inst.globals[idx! as usize]!;
  if (!g.mutable) {
    return { ok: false, error: `exported global '${name}' is immutable` };
  }
  if (g.valType !== val.kind) {
    return { ok: false, error: `exported global '${name}' type mismatch` };
  }
  inst.globals[idx! as usize]!.bits = val.bits;
  return { ok: true };
}

// Returns the size of an exported table, or -1 if not found.
export function getExportTableSize(inst: Ref<WasmInstance>, name: string): i64 {
  const idx = inst.exportTables.get(name);
  if (idx === undefined) return -1;
  return inst.tables[idx! as usize]!.size() as i64;
}

// Lists all exported functions and their signatures in module export order.
export function listExportFunctions(inst: Ref<WasmInstance>): ExportFuncInfo[] {
  let out: ExportFuncInfo[] = [];
  for (let i: usize = 0; i < inst.module.exports.length; i++) {
    const ex: Ref<WasmExport> = inst.module.exports[i]!;
    if (ex.kind !== KIND_FUNC) continue;
    const typeIdx = inst.allFuncTypeIndices[ex.index as usize]!;
    const ft: Ref<WasmFuncType> = inst.module.types[typeIdx as usize]!;
    out.push({
      name: ex.name,
      params: ft.params.clone(),
      results: ft.results.clone(),
    });
  }
  return out;
}

function valTypeLetter(t: u8): u8 {
  if (t === VAL_I32) return 0x69; // 'i'
  if (t === VAL_I64) return 0x49; // 'I'
  if (t === VAL_F32) return 0x66; // 'f'
  if (t === VAL_F64) return 0x46; // 'F'
  return 0x3f; // '?'
}

// Encodes exported functions in the NUL-delimited format expected by std:wasm:
// `name \0 params \0 results \0` for each exported function.
export function encodeExportsBuffer(inst: Ref<WasmInstance>): u8[] {
  let out: u8[] = [];
  const funcs = listExportFunctions(inst);
  const enc = new TextEncoder();
  for (let i: usize = 0; i < funcs.length; i++) {
    const f: Ref<ExportFuncInfo> = funcs[i]!;
    const nameBytes = enc.encode(f.name);
    for (let j: usize = 0; j < nameBytes.length; j++) {
      out.push(nameBytes[j]!);
    }
    out.push(0);
    for (let j: usize = 0; j < f.params.length; j++) {
      out.push(valTypeLetter(f.params[j]!));
    }
    out.push(0);
    for (let j: usize = 0; j < f.results.length; j++) {
      out.push(valTypeLetter(f.results[j]!));
    }
    out.push(0);
  }
  return out;
}

// Thread-safe handle registry backing the C-ABI fsh_rt_wasm_* entry points.
export class PluginRegistry {
  nextHandle: i64 = 1;
  slots: WasmInstance[][] = [];
  freeSlots: usize[] = [];
  handleToSlot: Map<i64, usize> = new Map<i64, usize>();

  load(
    this: Mut<this>,
    bytes: Ref<u8[]>,
    pages: i64,
  ): { ok: true; handle: i64 } | { ok: false; error: string } {
    const res = instantiateModule(bytes, {
      maxMemoryPages: pages > 0 ? pages : undefined,
    });
    if (!res.ok) return { ok: false, error: res.error };
    const handle = this.nextHandle;
    this.nextHandle += 1;
    let slot: usize = 0;
    if (this.freeSlots.length > 0) {
      slot = this.freeSlots.pop()!;
      this.slots[slot] = [res.instance];
    } else {
      slot = this.slots.length;
      this.slots.push([res.instance]);
    }
    this.handleToSlot.set(handle, slot);
    return { ok: true, handle };
  }

  exportsBytes(handle: i64): u8[] {
    const slot = this.handleToSlot.get(handle);
    if (slot === undefined) return [];
    if (this.slots[slot!]!.length === 0) return [];
    return encodeExportsBuffer(this.slots[slot!]![0]!);
  }

  call(
    this: Mut<this>,
    handle: i64,
    name: string,
    args: Ref<WasmVal[]>,
    fuel: i64,
  ): ExecResult {
    const slot = this.handleToSlot.get(handle);
    if (slot === undefined || this.slots[slot!]!.length === 0) {
      return {
        ok: false,
        error: "invalid wasm plugin handle",
        fuelRemaining: 0,
      };
    }
    return callExport(this.slots[slot!]![0]!, name, args, fuel);
  }

  unload(this: Mut<this>, handle: i64): void {
    const slot = this.handleToSlot.get(handle);
    if (slot === undefined) return;
    this.handleToSlot.delete(handle);
    this.slots[slot!] = [];
    this.freeSlots.push(slot!);
  }

  activeCount(): usize {
    return this.handleToSlot.size;
  }

  slotCount(): usize {
    return this.slots.length;
  }
}

export {
  wasmI32,
  wasmI64,
  wasmF32,
  wasmF64,
  wasmValAsI32,
  wasmValAsI64,
  wasmValAsF32,
  wasmValAsF64,
  WasmInstance,
  WasmMemory,
  WasmTable,
  type ExecResult,
  type WasmHostFunc,
  type WasmHostResult,
  type WasmVal,
};
