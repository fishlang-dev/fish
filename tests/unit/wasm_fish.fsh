// Comprehensive unit tests for the pure-Fish WebAssembly 1.0 interpreter:
// binary decoding & validation, execution of all MVP instruction categories,
// fuel metering, memory limits, call-depth limiting, host import callbacks,
// and the C-ABI runtime bridge.

import {
  decodeModule,
  KIND_FUNC,
  KIND_GLOBAL,
  KIND_MEM,
  KIND_TABLE,
  OP_BLOCK,
  OP_BR,
  OP_BR_IF,
  OP_BR_TABLE,
  OP_CALL,
  OP_CALL_INDIRECT,
  OP_DROP,
  OP_ELSE,
  OP_END,
  OP_F32_ADD,
  OP_F32_CONST,
  OP_F32_CONVERT_I32_S,
  OP_F32_DEMOTE_F64,
  OP_F32_LOAD,
  OP_F32_MAX,
  OP_F32_MIN,
  OP_F32_NEAREST,
  OP_F32_SQRT,
  OP_F32_STORE,
  OP_F64_ABS,
  OP_F64_ADD,
  OP_F64_CEIL,
  OP_F64_CONST,
  OP_F64_COPYSIGN,
  OP_F64_DIV,
  OP_F64_FLOOR,
  OP_F64_LOAD,
  OP_F64_MAX,
  OP_F64_MIN,
  OP_F64_MUL,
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
  OP_I32_CLZ,
  OP_I32_CONST,
  OP_I32_CTZ,
  OP_I32_DIV_S,
  OP_I32_DIV_U,
  OP_I32_EQ,
  OP_I32_EQZ,
  OP_I32_GE_S,
  OP_I32_GT_S,
  OP_I32_LE_S,
  OP_I32_LOAD,
  OP_I32_LOAD16_S,
  OP_I32_LOAD16_U,
  OP_I32_LOAD8_S,
  OP_I32_LOAD8_U,
  OP_I32_LT_S,
  OP_I32_MUL,
  OP_I32_POPCNT,
  OP_I32_REINTERPRET_F32,
  OP_I32_REM_S,
  OP_I32_ROTL,
  OP_I32_ROTR,
  OP_I32_SHL,
  OP_I32_SHR_S,
  OP_I32_SHR_U,
  OP_I32_STORE,
  OP_I32_STORE16,
  OP_I32_STORE8,
  OP_I32_SUB,
  OP_I32_TRUNC_F64_S,
  OP_I32_TRUNC_F64_U,
  OP_I32_WRAP_I64,
  OP_I64_ADD,
  OP_I64_CLZ,
  OP_I64_CONST,
  OP_I64_CTZ,
  OP_I64_DIV_S,
  OP_I64_EXTEND_I32_S,
  OP_I64_LOAD,
  OP_I64_LOAD32_S,
  OP_I64_LOAD32_U,
  OP_I64_MUL,
  OP_I64_POPCNT,
  OP_I64_REINTERPRET_F64,
  OP_I64_REM_S,
  OP_I64_ROTL,
  OP_I64_ROTR,
  OP_I64_STORE,
  OP_IF,
  OP_LOCAL_GET,
  OP_LOCAL_SET,
  OP_LOCAL_TEE,
  OP_LOOP,
  OP_MEMORY_GROW,
  OP_MEMORY_SIZE,
  OP_RETURN,
  OP_SELECT,
  OP_UNREACHABLE,
  VAL_F32,
  VAL_F64,
  VAL_I32,
  VAL_I64,
} from "../../src/runtime/fish/wasm_decode.fsh";
import {
  callExport,
  callExportWithImports,
  getExportGlobal,
  getExportTableSize,
  instantiateModule,
  listExportFunctions,
  PluginRegistry,
  readMemory,
  setExportGlobal,
  wasmF32,
  wasmF64,
  wasmI32,
  wasmI64,
  wasmValAsF32,
  wasmValAsF64,
  wasmValAsI32,
  wasmValAsI64,
  writeMemory,
  type WasmVal,
} from "../../src/runtime/fish/wasm_core.fsh";
import {
  fsh_rt_wasm_call,
  fsh_rt_wasm_exports,
  fsh_rt_wasm_load,
  fsh_rt_wasm_unload,
} from "../../src/runtime/fish/wasm.fsh";
import { f64ToBits } from "../../src/runtime/fish/wasm_exec.fsh";

// --- Tiny Wasm binary encoding helpers for tests ---

function uleb(v: u32): u8[] {
  let out: u8[] = [];
  let n = v;
  while (true) {
    let b = (n & 0x7f) as u8;
    n = n >> 7;
    if (n !== 0) b = b | 0x80;
    out.push(b);
    if (n === 0) break;
  }
  return out;
}

function sleb32(v: i32): u8[] {
  let out: u8[] = [];
  let n = v;
  while (true) {
    let b = (n & 0x7f) as u8;
    n = n >> 7;
    const done =
      (n === 0 && (b & 0x40) === 0) || (n === -1 && (b & 0x40) !== 0);
    if (!done) b = b | 0x80;
    out.push(b);
    if (done) break;
  }
  return out;
}

function sleb64(v: i64): u8[] {
  let out: u8[] = [];
  let n = v;
  while (true) {
    let b = (n & 0x7f) as u8;
    n = n >> 7;
    const done =
      (n === 0 && (b & 0x40) === 0) || (n === -1 && (b & 0x40) !== 0);
    if (!done) b = b | 0x80;
    out.push(b);
    if (done) break;
  }
  return out;
}

function f64Bytes(x: f64): u8[] {
  const bits = f64ToBits(x);
  let out: u8[] = [];
  for (let i: u64 = 0; i < 8; i++) {
    out.push(((bits >> (i * 8)) & 0xff) as u8);
  }
  return out;
}

function pushAll(dst: Mut<u8[]>, src: Ref<u8[]>): void {
  for (let i: usize = 0; i < src.length; i++) dst.push(src[i]!);
}

function strBytes(s: string): u8[] {
  const raw = new TextEncoder().encode(s);
  let out = uleb(raw.length as u32);
  pushAll(out, raw);
  return out;
}

function section(id: u8, body: Ref<u8[]>): u8[] {
  let out: u8[] = [id];
  pushAll(out, uleb(body.length as u32));
  pushAll(out, body);
  return out;
}

function vecSection(id: u8, items: Ref<u8[][]>): u8[] {
  let body = uleb(items.length as u32);
  for (let i: usize = 0; i < items.length; i++) {
    pushAll(body, items[i]!);
  }
  return section(id, body);
}

function funcType(params: Ref<u8[]>, results: Ref<u8[]>): u8[] {
  let out: u8[] = [0x60];
  pushAll(out, uleb(params.length as u32));
  pushAll(out, params);
  pushAll(out, uleb(results.length as u32));
  pushAll(out, results);
  return out;
}

function exportEntry(name: string, kind: u8, idx: u32): u8[] {
  let out = strBytes(name);
  out.push(kind);
  pushAll(out, uleb(idx));
  return out;
}

function codeBody(locals: Ref<u8[]>, instrs: Ref<u8[]>): u8[] {
  let body: u8[] = [];
  if (locals.length === 0) {
    body.push(0);
  } else {
    pushAll(body, uleb(locals.length as u32));
    for (let i: usize = 0; i < locals.length; i++) {
      body.push(1);
      body.push(locals[i]!);
    }
  }
  pushAll(body, instrs);
  body.push(OP_END);
  let out = uleb(body.length as u32);
  pushAll(out, body);
  return out;
}

function wasmModule(sections: Ref<u8[][]>): u8[] {
  let out: u8[] = [0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00];
  for (let i: usize = 0; i < sections.length; i++) {
    pushAll(out, sections[i]!);
  }
  return out;
}

// Reference plugin module from tests/programs/wasm_plugins.fsh:
// exports add, mul, mix, pair, spin, grow, trap, deep.
const PLUGIN_MODULE: u8[] = [
  0, 97, 115, 109, 1, 0, 0, 0, 1, 33, 6, 96, 2, 127, 127, 1, 127, 96, 2, 126,
  126, 1, 126, 96, 2, 125, 124, 1, 124, 96, 1, 127, 2, 127, 125, 96, 0, 0, 96,
  1, 127, 1, 127, 3, 9, 8, 0, 1, 2, 3, 4, 5, 4, 5, 5, 4, 1, 1, 1, 4, 7, 54, 8,
  3, 97, 100, 100, 0, 0, 3, 109, 117, 108, 0, 1, 3, 109, 105, 120, 0, 2, 4, 112,
  97, 105, 114, 0, 3, 4, 115, 112, 105, 110, 0, 4, 4, 103, 114, 111, 119, 0, 5,
  4, 116, 114, 97, 112, 0, 6, 4, 100, 101, 101, 112, 0, 7, 10, 62, 8, 7, 0, 32,
  0, 32, 1, 106, 11, 7, 0, 32, 0, 32, 1, 126, 11, 8, 0, 32, 0, 187, 32, 1, 160,
  11, 9, 0, 32, 0, 67, 0, 0, 0, 63, 11, 7, 0, 3, 64, 12, 0, 11, 11, 6, 0, 32, 0,
  64, 0, 11, 3, 0, 0, 11, 6, 0, 32, 0, 16, 7, 11, 0, 14, 4, 110, 97, 109, 101,
  1, 7, 1, 7, 4, 100, 101, 101, 112,
];

// ============================================================================
// 1. Decoding & Validation Tests
// ============================================================================

test("decoder rejects bad magic, bad version, and truncated binaries", () => {
  const rEmpty = decodeModule([]);
  assert(!rEmpty.ok && rEmpty.error.includes("magic header"), "empty");

  const rMagic = decodeModule([1, 2, 3, 4, 1, 0, 0, 0]);
  assert(!rMagic.ok && rMagic.error.includes("magic header"), "bad magic");

  const rVer = decodeModule([0, 97, 115, 109, 9, 0, 0, 0]);
  assert(!rVer.ok && rVer.error.includes("unknown binary version"), "bad ver");

  // Truncated LEB128 in section length.
  const rTrunc = decodeModule([0, 97, 115, 109, 1, 0, 0, 0, 1, 0x80]);
  assert(!rTrunc.ok, "truncated LEB128");

  // Overlong LEB128 (>5 bytes for u32).
  const rOver = decodeModule([
    0, 97, 115, 109, 1, 0, 0, 0, 1, 0x80, 0x80, 0x80, 0x80, 0x80, 0x00,
  ]);
  assert(!rOver.ok && rOver.error.includes("too long"), "overlong LEB128");

  // Unknown section ID.
  const rSec = decodeModule([0, 97, 115, 109, 1, 0, 0, 0, 12, 0]);
  assert(!rSec.ok, "unknown section id");

  // Out-of-order sections (Function before Type).
  const rOrder = wasmModule([
    vecSection(3, [[0]]),
    vecSection(1, [funcType([], [])]),
  ]);
  const rOrderRes = decodeModule(rOrder);
  assert(!rOrderRes.ok, "out of order sections");
});

test("validator rejects type mismatches, stack underflow, bad branch depth, and OOB indices", () => {
  // Type mismatch: function expects i32, pushes i64.
  const badType = wasmModule([
    vecSection(1, [funcType([], [VAL_I32])]),
    vecSection(3, [[0]]),
    vecSection(10, [codeBody([], [OP_I64_CONST, 1])]),
  ]);
  const rBadType = decodeModule(badType);
  assert(!rBadType.ok && rBadType.error.includes("type mismatch"), "bad type");

  // Operand stack underflow: i32.add with only one operand.
  const underflow = wasmModule([
    vecSection(1, [funcType([], [VAL_I32])]),
    vecSection(3, [[0]]),
    vecSection(10, [codeBody([], [OP_I32_CONST, 1, OP_I32_ADD])]),
  ]);
  const rUnder = decodeModule(underflow);
  assert(!rUnder.ok && rUnder.error.includes("underflow"), "stack underflow");

  // Invalid branch depth: br 2 inside function with only depth 0.
  const badBr = wasmModule([
    vecSection(1, [funcType([], [])]),
    vecSection(3, [[0]]),
    vecSection(10, [codeBody([], [OP_BR, 2])]),
  ]);
  const rBr = decodeModule(badBr);
  assert(!rBr.ok && rBr.error.includes("unknown label"), "invalid br depth");

  // OOB local index.
  const badLocal = wasmModule([
    vecSection(1, [funcType([], [VAL_I32])]),
    vecSection(3, [[0]]),
    vecSection(10, [codeBody([], [OP_LOCAL_GET, 3])]),
  ]);
  const rLocal = decodeModule(badLocal);
  assert(!rLocal.ok && rLocal.error.includes("unknown local"), "OOB local");

  // OOB function index in call.
  const badCall = wasmModule([
    vecSection(1, [funcType([], [])]),
    vecSection(3, [[0]]),
    vecSection(10, [codeBody([], [OP_CALL, 5])]),
  ]);
  const rCall = decodeModule(badCall);
  assert(!rCall.ok && rCall.error.includes("unknown function"), "OOB func");

  // Memory instruction when module has no memory.
  const noMem = wasmModule([
    vecSection(1, [funcType([], [VAL_I32])]),
    vecSection(3, [[0]]),
    vecSection(10, [codeBody([], [OP_I32_CONST, 0, OP_I32_LOAD, 2, 0])]),
  ]);
  const rNoMem = decodeModule(noMem);
  assert(!rNoMem.ok && rNoMem.error.includes("unknown memory"), "no memory");

  // Duplicate export names.
  const dupExp = wasmModule([
    vecSection(1, [funcType([], [])]),
    vecSection(3, [[0]]),
    vecSection(7, [
      exportEntry("f", KIND_FUNC, 0),
      exportEntry("f", KIND_FUNC, 0),
    ]),
    vecSection(10, [codeBody([], [])]),
  ]);
  const rDup = decodeModule(dupExp);
  assert(!rDup.ok && rDup.error.includes("duplicate export"), "dup export");
});

// ============================================================================
// 2. Execution Tests (Control Flow, Recursion, Loops, br_table, call_indirect)
// ============================================================================

test("executes reference plugin module calls, multi-value returns, fuel, memory, and stack limits", () => {
  const instRes = instantiateModule(PLUGIN_MODULE, { maxMemoryPages: 2 });
  assert(instRes.ok, instRes.ok ? "" : instRes.error);
  let inst = instRes.instance;

  const funcs = listExportFunctions(inst);
  assert(funcs.length === 8, `expected 8 exports, got ${funcs.length}`);
  assert(funcs[0]!.name === "add", "first export is add");

  // Wrapping i32 addition: 2 + 40 = 42, INT32_MAX + 1 = INT32_MIN.
  const r1 = callExport(inst, "add", [wasmI32(2), wasmI32(40)]);
  assert(r1.ok && wasmValAsI32(r1.values[0]!) === 42, "2 + 40");
  const r2 = callExport(inst, "add", [wasmI32(2147483647), wasmI32(1)]);
  assert(r2.ok && wasmValAsI32(r2.values[0]!) === -2147483648, "i32 wrap");

  // i64 multiplication.
  const r3 = callExport(inst, "mul", [wasmI64(3000000000), wasmI64(3)]);
  assert(r3.ok && wasmValAsI64(r3.values[0]!) === 9000000000, "i64 mul");

  // f32 promote + f64 add.
  const r4 = callExport(inst, "mix", [wasmF32(1.5), wasmF64(0.25)]);
  assert(r4.ok && wasmValAsF64(r4.values[0]!) === 1.75, "f32+f64 mix");

  // Multi-value return [i32, f32].
  const r5 = callExport(inst, "pair", [wasmI32(7)]);
  assert(
    r5.ok &&
      r5.values.length === 2 &&
      wasmValAsI32(r5.values[0]!) === 7 &&
      wasmValAsF32(r5.values[1]!) === (0.5 as f32),
    "multi-value pair",
  );

  const noArgs: WasmVal[] = [];
  // Fuel exhaustion on infinite loop.
  const rSpin = callExport(inst, "spin", noArgs, 10000);
  assert(
    !rSpin.ok && rSpin.error === "the plugin ran out of fuel",
    `spin error: ${rSpin.ok ? "ok" : rSpin.error}`,
  );
  assert(rSpin.fuelRemaining === 0, "fuel drained to 0");

  // memory.grow within and past maxMemoryPages = 2.
  const rGrow1 = callExport(inst, "grow", [wasmI32(1)]);
  assert(rGrow1.ok && wasmValAsI32(rGrow1.values[0]!) === 1, "grow 1 -> old 1");
  const rGrow2 = callExport(inst, "grow", [wasmI32(1)]);
  assert(
    rGrow2.ok && wasmValAsI32(rGrow2.values[0]!) === -1,
    "grow past maxMemoryPages -> -1",
  );

  // unreachable trap.
  const rTrap = callExport(inst, "trap", noArgs);
  assert(!rTrap.ok && rTrap.error === "unreachable", "trap unreachable");

  // Infinite recursion hits call-stack depth limit.
  const rDeep = callExport(inst, "deep", [wasmI32(0)]);
  assert(
    !rDeep.ok && rDeep.error === "wasm operand stack overflow",
    `deep error: ${rDeep.ok ? "ok" : rDeep.error}`,
  );

  // Instance remains usable after traps.
  const rAfter = callExport(inst, "add", [wasmI32(1), wasmI32(1)]);
  assert(rAfter.ok && wasmValAsI32(rAfter.values[0]!) === 2, "call after trap");
});

test("executes recursive Fibonacci and iterative loop", () => {
  // func fib(n: i32) -> i32:
  //   if n <= 1: return n
  //   return fib(n - 1) + fib(n - 2)
  const fibCode: u8[] = [
    OP_LOCAL_GET,
    0,
    OP_I32_CONST,
    1,
    OP_I32_LE_S,
    OP_IF,
    VAL_I32,
    OP_LOCAL_GET,
    0,
    OP_ELSE,
    OP_LOCAL_GET,
    0,
    OP_I32_CONST,
    1,
    OP_I32_SUB,
    OP_CALL,
    0,
    OP_LOCAL_GET,
    0,
    OP_I32_CONST,
    2,
    OP_I32_SUB,
    OP_CALL,
    0,
    OP_I32_ADD,
    OP_END,
  ];

  // func sum(n: i32) -> i32: iterative loop summing 1..n
  // locals: 0=n, 1=acc, 2=i
  const sumCode: u8[] = [
    OP_BLOCK,
    0x40,
    OP_LOOP,
    0x40,
    OP_LOCAL_GET,
    2,
    OP_LOCAL_GET,
    0,
    OP_I32_GT_S,
    OP_BR_IF,
    1,
    OP_LOCAL_GET,
    1,
    OP_LOCAL_GET,
    2,
    OP_I32_ADD,
    OP_LOCAL_SET,
    1,
    OP_LOCAL_GET,
    2,
    OP_I32_CONST,
    1,
    OP_I32_ADD,
    OP_LOCAL_SET,
    2,
    OP_BR,
    0,
    OP_END,
    OP_END,
    OP_LOCAL_GET,
    1,
  ];

  const mod = wasmModule([
    vecSection(1, [funcType([VAL_I32], [VAL_I32])]),
    vecSection(3, [[0], [0]]),
    vecSection(7, [
      exportEntry("fib", KIND_FUNC, 0),
      exportEntry("sum", KIND_FUNC, 1),
    ]),
    vecSection(10, [
      codeBody([], fibCode),
      codeBody([VAL_I32, VAL_I32], sumCode),
    ]),
  ]);

  const instRes = instantiateModule(mod);
  assert(instRes.ok, instRes.ok ? "" : instRes.error);
  let inst = instRes.instance;

  const f10 = callExport(inst, "fib", [wasmI32(10)]);
  assert(f10.ok && wasmValAsI32(f10.values[0]!) === 55, "fib(10) = 55");
  const f15 = callExport(inst, "fib", [wasmI32(15)]);
  assert(f15.ok && wasmValAsI32(f15.values[0]!) === 610, "fib(15) = 610");

  const s100 = callExport(inst, "sum", [wasmI32(100)]);
  assert(s100.ok && wasmValAsI32(s100.values[0]!) === 5050, "sum(100) = 5050");
});

function expectI32(
  res:
    | { ok: true; values: WasmVal[]; fuelRemaining: i64 }
    | { ok: false; error: string; fuelRemaining: i64 },
  label: string,
): i32 {
  assert(res.ok, `${label}: ${res.ok ? "" : res.error}`);
  return wasmValAsI32(res.values[0]!);
}

function expectF64(
  res:
    | { ok: true; values: WasmVal[]; fuelRemaining: i64 }
    | { ok: false; error: string; fuelRemaining: i64 },
  label: string,
): f64 {
  assert(res.ok, `${label}: ${res.ok ? "" : res.error}`);
  return wasmValAsF64(res.values[0]!);
}

test("executes br_table switch dispatch", () => {
  // switch(x): 0 -> 10, 1 -> 20, 2 -> 30, default -> 99
  const swCode: u8[] = [
    OP_BLOCK,
    0x40,
    OP_BLOCK,
    0x40,
    OP_BLOCK,
    0x40,
    OP_BLOCK,
    0x40,
    OP_LOCAL_GET,
    0,
    OP_BR_TABLE,
    3,
    0,
    1,
    2,
    3,
    OP_END,
    OP_I32_CONST,
    10,
    OP_RETURN,
    OP_END,
    OP_I32_CONST,
    20,
    OP_RETURN,
    OP_END,
    OP_I32_CONST,
    30,
    OP_RETURN,
    OP_END,
    ...[OP_I32_CONST, ...sleb32(99)],
  ];

  const mod = wasmModule([
    vecSection(1, [funcType([VAL_I32], [VAL_I32])]),
    vecSection(3, [[0]]),
    vecSection(7, [exportEntry("sw", KIND_FUNC, 0)]),
    vecSection(10, [codeBody([], swCode)]),
  ]);

  const instRes = instantiateModule(mod);
  assert(instRes.ok, instRes.ok ? "" : instRes.error);
  let inst = instRes.instance;

  assert(
    expectI32(callExport(inst, "sw", [wasmI32(0)]), "case 0") === 10,
    "case 0",
  );
  assert(
    expectI32(callExport(inst, "sw", [wasmI32(1)]), "case 1") === 20,
    "case 1",
  );
  assert(
    expectI32(callExport(inst, "sw", [wasmI32(2)]), "case 2") === 30,
    "case 2",
  );
  assert(
    expectI32(callExport(inst, "sw", [wasmI32(7)]), "default") === 99,
    "default",
  );
});

test("executes call_indirect via function table and traps on bad slot or signature", () => {
  // Type 0: (i32) -> i32; Type 1: () -> i32
  // Func 0 (type 0): x + 1
  // Func 1 (type 0): x * 2
  // Func 2 (type 1): 42
  // Func 3 (type 0): call_indirect type 0 on table[slot] with arg 10
  // Table size 4, elem segment at offset 0: [0, 1, 2] (slot 3 uninitialized)
  const mod = wasmModule([
    vecSection(1, [funcType([VAL_I32], [VAL_I32]), funcType([], [VAL_I32])]),
    vecSection(3, [[0], [0], [1], [0]]),
    vecSection(4, [[0x70, 0x00, 4]]),
    vecSection(7, [
      exportEntry("dispatch", KIND_FUNC, 3),
      exportEntry("tbl", KIND_TABLE, 0),
    ]),
    vecSection(9, [[0, OP_I32_CONST, 0, OP_END, 3, 0, 1, 2]]),
    vecSection(10, [
      codeBody([], [OP_LOCAL_GET, 0, OP_I32_CONST, 1, OP_I32_ADD]),
      codeBody([], [OP_LOCAL_GET, 0, OP_I32_CONST, 2, OP_I32_MUL]),
      codeBody([], [OP_I32_CONST, 42]),
      codeBody([], [OP_I32_CONST, 10, OP_LOCAL_GET, 0, OP_CALL_INDIRECT, 0, 0]),
    ]),
  ]);

  const instRes = instantiateModule(mod);
  assert(instRes.ok, instRes.ok ? "" : instRes.error);
  let inst = instRes.instance;

  assert(getExportTableSize(inst, "tbl") === 4, "exported table size");

  const r0 = callExport(inst, "dispatch", [wasmI32(0)]);
  assert(r0.ok && wasmValAsI32(r0.values[0]!) === 11, "table[0](10) = 11");
  const r1 = callExport(inst, "dispatch", [wasmI32(1)]);
  assert(r1.ok && wasmValAsI32(r1.values[0]!) === 20, "table[1](10) = 20");

  // Type mismatch on slot 2.
  const r2 = callExport(inst, "dispatch", [wasmI32(2)]);
  assert(
    !r2.ok && r2.error.includes("type mismatch"),
    "indirect type mismatch",
  );

  // Uninitialized slot 3.
  const r3 = callExport(inst, "dispatch", [wasmI32(3)]);
  assert(!r3.ok && r3.error.includes("uninitialized"), "uninitialized elem");

  // Out-of-bounds slot 9.
  const r9 = callExport(inst, "dispatch", [wasmI32(9)]);
  assert(!r9.ok && r9.error.includes("undefined"), "OOB elem");
});

// ============================================================================
// 3. Linear Memory, Limits, Data Segments, Globals, and Start Function
// ============================================================================

test("executes linear memory load/store, data segments, globals, start function, and OOB traps", () => {
  // Memory: 1 page (min 1, max 3).
  // Global 0 (mut i32) initialized to 100.
  // Start func (func 0): sets global 0 to 123 and writes 0x12345678 at mem[16].
  // Data segment at offset 0: "fish" (4 bytes).
  // Func 1: load_i32(addr) -> i32
  // Func 2: store_i32(addr, val)
  // Func 3: load8_s(addr) -> i32
  // Func 4: mem_size() -> i32
  // Func 5: mem_grow(delta) -> i32
  let startCode: u8[] = [
    OP_I32_CONST,
    ...sleb32(123),
    OP_GLOBAL_SET,
    0,
    OP_I32_CONST,
    16,
    OP_I32_CONST,
    ...sleb32(0x12345678),
    OP_I32_STORE,
    2,
    0,
  ];

  const mod = wasmModule([
    vecSection(1, [
      funcType([], []),
      funcType([VAL_I32], [VAL_I32]),
      funcType([VAL_I32, VAL_I32], []),
      funcType([], [VAL_I32]),
    ]),
    vecSection(3, [[0], [1], [2], [1], [3], [1]]),
    vecSection(5, [[0x01, 1, 3]]),
    vecSection(6, [[VAL_I32, 1, OP_I32_CONST, ...sleb32(100), OP_END]]),
    vecSection(7, [
      exportEntry("load32", KIND_FUNC, 1),
      exportEntry("store32", KIND_FUNC, 2),
      exportEntry("load8s", KIND_FUNC, 3),
      exportEntry("msize", KIND_FUNC, 4),
      exportEntry("mgrow", KIND_FUNC, 5),
      exportEntry("counter", KIND_GLOBAL, 0),
      exportEntry("memory", KIND_MEM, 0),
    ]),
    section(8, [0]),
    vecSection(10, [
      codeBody([], startCode),
      codeBody([], [OP_LOCAL_GET, 0, OP_I32_LOAD, 2, 0]),
      codeBody([], [OP_LOCAL_GET, 0, OP_LOCAL_GET, 1, OP_I32_STORE, 2, 0]),
      codeBody([], [OP_LOCAL_GET, 0, OP_I32_LOAD8_S, 0, 0]),
      codeBody([], [OP_MEMORY_SIZE, 0]),
      codeBody([], [OP_LOCAL_GET, 0, OP_MEMORY_GROW, 0]),
    ]),
    vecSection(11, [[0, OP_I32_CONST, 0, OP_END, 4, 102, 105, 115, 104]]),
  ]);

  // Reject when maxMemoryBytes < initial 65536 bytes.
  const tooSmall = instantiateModule(mod, { maxMemoryBytes: 32768 });
  assert(
    !tooSmall.ok && tooSmall.error.includes("maxMemoryBytes"),
    "maxMemoryBytes init reject",
  );

  // Instantiate with maxMemoryBytes = 131072 (2 pages).
  const instRes = instantiateModule(mod, { maxMemoryBytes: 131072 });
  assert(instRes.ok, instRes.ok ? "" : instRes.error);
  let inst = instRes.instance;

  // Verify start function ran and modified exported global + memory.
  const g0 = getExportGlobal(inst, "counter");
  assert(g0 !== undefined && wasmValAsI32(g0!) === 123, "start updated global");
  const setG = setExportGlobal(inst, "counter", wasmI32(456));
  assert(setG.ok, "setExportGlobal");
  assert(
    wasmValAsI32(getExportGlobal(inst, "counter")!) === 456,
    "updated global",
  );

  // Verify data segment "fish" at offset 0.
  const slice = readMemory(inst, 0, 4);
  assert(
    slice.ok && new TextDecoder().decode(slice.bytes) === "fish",
    "data segment",
  );

  // Verify start wrote 0x12345678 little-endian at offset 16.
  const rVal = callExport(inst, "load32", [wasmI32(16)]);
  assert(
    rVal.ok && wasmValAsI32(rVal.values[0]!) === 0x12345678,
    "start store32",
  );

  // Signed 8-bit load of 0xfe -> -2.
  const wr = writeMemory(inst, 32, [0xfe as u8]);
  assert(wr.ok, "writeMemory");
  const r8 = callExport(inst, "load8s", [wasmI32(32)]);
  assert(r8.ok && wasmValAsI32(r8.values[0]!) === -2, "load8_s sign extension");

  // Out-of-bounds memory access traps.
  const oob = callExport(inst, "load32", [wasmI32(65534)]);
  assert(!oob.ok && oob.error.includes("out of bounds"), "OOB load traps");

  // memory.grow respects maxMemoryBytes (2 pages).
  const noArgs: WasmVal[] = [];
  assert(
    expectI32(callExport(inst, "mgrow", [wasmI32(1)]), "grow to 2") === 1,
    "grow to 2 pages",
  );
  assert(
    expectI32(callExport(inst, "msize", noArgs), "msize") === 2,
    "size is 2 pages",
  );
  assert(
    expectI32(callExport(inst, "mgrow", [wasmI32(1)]), "grow past limit") ===
      -1,
    "grow to 3 rejected by maxMemoryBytes",
  );
});

// ============================================================================
// 4. Numeric Edge Cases (i32/i64 div/rem traps, bitwise, f32/f64 ops & trunc)
// ============================================================================

test("handles i32/i64 div/rem traps, rotates, clz/ctz/popcnt, and f64 ops/conversions", () => {
  const mod = wasmModule([
    vecSection(1, [
      funcType([VAL_I32, VAL_I32], [VAL_I32]),
      funcType([VAL_I64, VAL_I64], [VAL_I64]),
      funcType([VAL_I32], [VAL_I32]),
      funcType([VAL_F64], [VAL_I32]),
      funcType([VAL_F64, VAL_F64], [VAL_F64]),
      funcType([VAL_F64], [VAL_F64]),
    ]),
    vecSection(3, [
      [0], // 0: i32_div_s
      [0], // 1: i32_rem_s
      [1], // 2: i64_div_s
      [0], // 3: i32_rotl
      [2], // 4: i32_clz
      [2], // 5: i32_ctz
      [2], // 6: i32_popcnt
      [3], // 7: i32_trunc_f64_s
      [4], // 8: f64_min
      [5], // 9: f64_nearest
    ]),
    vecSection(7, [
      exportEntry("i32_div_s", KIND_FUNC, 0),
      exportEntry("i32_rem_s", KIND_FUNC, 1),
      exportEntry("i64_div_s", KIND_FUNC, 2),
      exportEntry("i32_rotl", KIND_FUNC, 3),
      exportEntry("i32_clz", KIND_FUNC, 4),
      exportEntry("i32_ctz", KIND_FUNC, 5),
      exportEntry("i32_popcnt", KIND_FUNC, 6),
      exportEntry("trunc_s", KIND_FUNC, 7),
      exportEntry("f64_min", KIND_FUNC, 8),
      exportEntry("f64_nearest", KIND_FUNC, 9),
    ]),
    vecSection(10, [
      codeBody([], [OP_LOCAL_GET, 0, OP_LOCAL_GET, 1, OP_I32_DIV_S]),
      codeBody([], [OP_LOCAL_GET, 0, OP_LOCAL_GET, 1, OP_I32_REM_S]),
      codeBody([], [OP_LOCAL_GET, 0, OP_LOCAL_GET, 1, OP_I64_DIV_S]),
      codeBody([], [OP_LOCAL_GET, 0, OP_LOCAL_GET, 1, OP_I32_ROTL]),
      codeBody([], [OP_LOCAL_GET, 0, OP_I32_CLZ]),
      codeBody([], [OP_LOCAL_GET, 0, OP_I32_CTZ]),
      codeBody([], [OP_LOCAL_GET, 0, OP_I32_POPCNT]),
      codeBody([], [OP_LOCAL_GET, 0, OP_I32_TRUNC_F64_S]),
      codeBody([], [OP_LOCAL_GET, 0, OP_LOCAL_GET, 1, OP_F64_MIN]),
      codeBody([], [OP_LOCAL_GET, 0, OP_F64_NEAREST]),
    ]),
  ]);

  const instRes = instantiateModule(mod);
  assert(instRes.ok, instRes.ok ? "" : instRes.error);
  let inst = instRes.instance;

  // i32 div_s traps on 0 and INT32_MIN / -1.
  const d0 = callExport(inst, "i32_div_s", [wasmI32(10), wasmI32(0)]);
  assert(!d0.ok && d0.error.includes("divide by zero"), "i32 div by 0");
  const dMin = callExport(inst, "i32_div_s", [
    wasmI32(-2147483648),
    wasmI32(-1),
  ]);
  assert(!dMin.ok && dMin.error.includes("overflow"), "i32 INT_MIN / -1");

  // i32 rem_s of INT32_MIN % -1 is 0 (must not trap!).
  const remMin = callExport(inst, "i32_rem_s", [
    wasmI32(-2147483648),
    wasmI32(-1),
  ]);
  assert(
    remMin.ok && wasmValAsI32(remMin.values[0]!) === 0,
    "INT32_MIN % -1 = 0",
  );

  // i64 div_s traps on 0 and INT64_MIN / -1.
  const i64Min: i64 = ((1 as u64) << 63) as i64;
  const d64Min = callExport(inst, "i64_div_s", [wasmI64(i64Min), wasmI64(-1)]);
  assert(!d64Min.ok && d64Min.error.includes("overflow"), "i64 INT_MIN / -1");

  // Bitwise: rotl, clz, ctz, popcnt.
  assert(
    expectI32(
      callExport(inst, "i32_rotl", [wasmI32(0x80000001 as i32), wasmI32(1)]),
      "rotl",
    ) === 3,
    "rotl",
  );
  assert(
    expectI32(callExport(inst, "i32_clz", [wasmI32(1)]), "clz") === 31,
    "clz(1)",
  );
  assert(
    expectI32(callExport(inst, "i32_ctz", [wasmI32(16)]), "ctz") === 4,
    "ctz(16)",
  );
  assert(
    expectI32(callExport(inst, "i32_popcnt", [wasmI32(0x0f0f)]), "popcnt") ===
      8,
    "popcnt",
  );

  // Float conversions & traps.
  assert(
    expectI32(callExport(inst, "trunc_s", [wasmF64(-42.9)]), "trunc") === -42,
    "trunc -42.9",
  );
  const truncNaN = callExport(inst, "trunc_s", [wasmF64(0.0 / 0.0)]);
  assert(
    !truncNaN.ok && truncNaN.error.includes("invalid conversion"),
    "trunc NaN trap",
  );
  const truncOv = callExport(inst, "trunc_s", [wasmF64(1e20)]);
  assert(
    !truncOv.ok && truncOv.error.includes("overflow"),
    "trunc overflow trap",
  );

  // f64.min(-0.0, +0.0) == -0.0; f64.nearest ties-to-even (2.5 -> 2.0, 3.5 -> 4.0).
  const minZ = callExport(inst, "f64_min", [wasmF64(-0.0), wasmF64(0.0)]);
  assert(
    minZ.ok && f64ToBits(wasmValAsF64(minZ.values[0]!)) === (1 as u64) << 63,
    "min(-0, +0) = -0",
  );
  assert(
    expectF64(
      callExport(inst, "f64_nearest", [wasmF64(2.5)]),
      "nearest 2.5",
    ) === 2.0,
    "nearest 2.5 -> 2",
  );
  assert(
    expectF64(
      callExport(inst, "f64_nearest", [wasmF64(3.5)]),
      "nearest 3.5",
    ) === 4.0,
    "nearest 3.5 -> 4",
  );
});

// ============================================================================
// 5. Host Import Callbacks (Wasm <-> Fish Host Memory Interaction)
// ============================================================================

test("links host import callbacks that read and write Wasm linear memory", () => {
  // Import env.uppercase(ptr: i32, len: i32) -> i32 (func 0)
  // Export run(ptr: i32, len: i32) -> i32 (func 1): calls func 0
  let impEntry = strBytes("env");
  pushAll(impEntry, strBytes("uppercase"));
  impEntry.push(KIND_FUNC);
  impEntry.push(0);

  const mod = wasmModule([
    vecSection(1, [funcType([VAL_I32, VAL_I32], [VAL_I32])]),
    vecSection(2, [impEntry]),
    vecSection(3, [[0]]),
    vecSection(5, [[0x00, 1]]),
    vecSection(7, [
      exportEntry("run", KIND_FUNC, 1),
      exportEntry("memory", KIND_MEM, 0),
    ]),
    vecSection(10, [
      codeBody([], [OP_LOCAL_GET, 0, OP_LOCAL_GET, 1, OP_CALL, 0]),
    ]),
  ]);

  const instRes = instantiateModule(mod, {
    imports: [
      {
        module: "env",
        name: "uppercase",
        handler: (mem, args) => {
          const ptr = wasmValAsI32(args[0]!) as u32;
          const len = wasmValAsI32(args[1]!) as u32;
          const ea = mem.checkBounds(ptr, 0, len as u64);
          if (ea < 0) return { ok: false, error: "host OOB" };
          let changed: i32 = 0;
          for (let i: usize = 0; i < (len as usize); i++) {
            const b = mem.data[(ea as usize) + i]!;
            if (b >= 97 && b <= 122) {
              mem.data[(ea as usize) + i] = (b - 32) as u8;
              changed += 1;
            }
          }
          return { ok: true, values: [wasmI32(changed)] };
        },
      },
    ],
  });
  assert(instRes.ok, instRes.ok ? "" : instRes.error);
  let inst = instRes.instance;
  const hostFuncs = instRes.hostFuncs;

  const inputBytes = new TextEncoder().encode("hello fish!");
  const wRes = writeMemory(inst, 64, inputBytes);
  assert(wRes.ok, "write input");

  const callRes = callExportWithImports(
    inst,
    "run",
    [wasmI32(64), wasmI32(inputBytes.length as i32)],
    hostFuncs,
    -1,
  );
  assert(
    callRes.ok && wasmValAsI32(callRes.values[0]!) === 9,
    "9 letters uppercased",
  );

  const outRes = readMemory(inst, 64, inputBytes.length as u32);
  assert(
    outRes.ok && new TextDecoder().decode(outRes.bytes) === "HELLO FISH!",
    "memory mutated by host callback",
  );
});

// ============================================================================
// 6. C-ABI Entry Points (fsh_rt_wasm_load / exports / call / unload)
// ============================================================================

test("C-ABI entry points load, inspect exports, call with fuel, trap, and unload", () => {
  let errBuf: u8[] = new Array(256).fill(0 as u8);
  const handle = unsafe {
    fsh_rt_wasm_load(
      ptrOf(PLUGIN_MODULE[0]),
      PLUGIN_MODULE.length as i64,
      2,
      mutPtrOf(errBuf[0]),
      256,
    )
  };
  assert(handle > 0, "C-ABI load succeeded");

  let expBuf: u8[] = new Array(512).fill(0 as u8);
  const expLen = unsafe {
    fsh_rt_wasm_exports(handle, mutPtrOf(expBuf[0]), 512)
  };
  assert(expLen > 0 && expLen < 512, `exports len ${expLen}`);

  // Call add(19, 23) -> 42.
  let kinds: i64[] = [0, 0];
  let ints: i64[] = [19, 23];
  let floats: f64[] = [0.0, 0.0];
  let outInts: i64[] = [0];
  let outFloats: f64[] = [0.0];
  const stAdd = unsafe {
    fsh_rt_wasm_call(
      handle,
      cString("add"),
      ptrOf(kinds[0]),
      ptrOf(ints[0]),
      ptrOf(floats[0]),
      2,
      mutPtrOf(outInts[0]),
      mutPtrOf(outFloats[0]),
      1,
      10000,
      mutPtrOf(errBuf[0]),
      256,
    )
  };
  assert(stAdd === 0 && outInts[0]! === 42, "C-ABI call add");

  // Call spin() with fuel = 500 -> traps with out of fuel.
  const stSpin = unsafe {
    fsh_rt_wasm_call(
      handle,
      cString("spin"),
      ptrOf(kinds[0]),
      ptrOf(ints[0]),
      ptrOf(floats[0]),
      0,
      mutPtrOf(outInts[0]),
      mutPtrOf(outFloats[0]),
      0,
      500,
      mutPtrOf(errBuf[0]),
      256,
    )
  };
  const spinErr = unsafe { fromCString(ptrOf(errBuf[0])) };
  assert(
    stSpin === -1 && spinErr === "the plugin ran out of fuel",
    `C-ABI spin error: ${spinErr}`,
  );

  // Unload handle.
  unsafe {
    fsh_rt_wasm_unload(handle);
  }
});

test("rejects oversized table limits, reuses PluginRegistry slots on unload, and rejects null C-ABI buffers", () => {
  // 1. Oversized table initial size (> WASM_MAX_TABLE_ELEMENTS = 100000) rejected at decode.
  let bigTableEntry: u8[] = [0x70, 0x00];
  pushAll(bigTableEntry, uleb(200000));
  const bigTableMod = wasmModule([vecSection(4, [bigTableEntry])]);
  const rBigTable = decodeModule(bigTableMod);
  assert(
    !rBigTable.ok && rBigTable.error.includes("table size must be at most"),
    `oversized table: ${rBigTable.ok ? "ok" : rBigTable.error}`,
  );

  // 2. PluginRegistry drops unloaded instances and reuses freed slots.
  let reg = new PluginRegistry();
  const h1 = reg.load(PLUGIN_MODULE, 2);
  assert(h1.ok, "load h1");
  const h2 = reg.load(PLUGIN_MODULE, 2);
  assert(h2.ok, "load h2");
  assert(reg.activeCount() === 2 && reg.slotCount() === 2, "2 active, 2 slots");
  reg.unload(h1.handle);
  assert(
    reg.activeCount() === 1 && reg.slotCount() === 2,
    "1 active after unload",
  );
  const callUnloaded = reg.call(h1.handle, "add", [wasmI32(1), wasmI32(2)], -1);
  assert(
    !callUnloaded.ok && callUnloaded.error.includes("invalid"),
    "unloaded handle fails",
  );
  const h3 = reg.load(PLUGIN_MODULE, 2);
  assert(h3.ok, "load h3");
  assert(reg.activeCount() === 2 && reg.slotCount() === 2, "reused freed slot");
  reg.unload(h2.handle);
  reg.unload(h3.handle);
  assert(reg.activeCount() === 0, "all unloaded");

  // 3. C-ABI fsh_rt_wasm_call rejects null kinds/arg/result buffers cleanly without crashing.
  let errBuf: u8[] = new Array(256).fill(0 as u8);
  const handle = unsafe {
    fsh_rt_wasm_load(
      ptrOf(PLUGIN_MODULE[0]),
      PLUGIN_MODULE.length as i64,
      2,
      mutPtrOf(errBuf[0]),
      256,
    )
  };
  assert(handle > 0, "load for null-buffer test");

  let kinds: i64[] = [0, 0];
  let ints: i64[] = [1, 2];
  let floats: f64[] = [0.0, 0.0];
  let outInts: i64[] = [0];
  let outFloats: f64[] = [0.0];

  const nullKinds = unsafe {
    fsh_rt_wasm_call(
      handle,
      cString("add"),
      nullPtr<i64>() as Ptr<i64>,
      ptrOf(ints[0]),
      ptrOf(floats[0]),
      2,
      mutPtrOf(outInts[0]),
      mutPtrOf(outFloats[0]),
      1,
      1000,
      mutPtrOf(errBuf[0]),
      256,
    )
  };
  assert(nullKinds === -1, "null kinds rejected");

  const nullInts = unsafe {
    fsh_rt_wasm_call(
      handle,
      cString("add"),
      ptrOf(kinds[0]),
      nullPtr<i64>() as Ptr<i64>,
      ptrOf(floats[0]),
      2,
      mutPtrOf(outInts[0]),
      mutPtrOf(outFloats[0]),
      1,
      1000,
      mutPtrOf(errBuf[0]),
      256,
    )
  };
  assert(nullInts === -1, "null ints rejected");

  const nullOutInts = unsafe {
    fsh_rt_wasm_call(
      handle,
      cString("add"),
      ptrOf(kinds[0]),
      ptrOf(ints[0]),
      ptrOf(floats[0]),
      2,
      nullPtr<i64>(),
      mutPtrOf(outFloats[0]),
      1,
      1000,
      mutPtrOf(errBuf[0]),
      256,
    )
  };
  assert(nullOutInts === -1, "null outInts rejected");

  unsafe {
    fsh_rt_wasm_unload(handle);
  }
});
