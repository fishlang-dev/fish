// Pure-Fish WebAssembly 1.0 binary format decoder and structural/type validator.
// Decodes core Wasm modules into flat pre-decoded instruction streams with
// precomputed structured control-flow targets and full stack-polymorphic validation.

// Value type encodings (WebAssembly 1.0).
export const VAL_UNKNOWN: u8 = 0x00;
export const VAL_I32: u8 = 0x7f;
export const VAL_I64: u8 = 0x7e;
export const VAL_F32: u8 = 0x7d;
export const VAL_F64: u8 = 0x7c;

// External kind encodings (imports & exports).
export const KIND_FUNC: u8 = 0x00;
export const KIND_TABLE: u8 = 0x01;
export const KIND_MEM: u8 = 0x02;
export const KIND_GLOBAL: u8 = 0x03;

// Init expression kinds.
export const INIT_CONST: u8 = 0;
export const INIT_GLOBAL: u8 = 1;

// Maximum linear memory pages (65536 * 64 KiB = 4 GiB) and table elements.
export const WASM_MAX_PAGES: u32 = 65536;
export const WASM_MAX_TABLE_ELEMENTS: u32 = 100000;
export const WASM_PAGE_SIZE: u64 = 65536;
export const WASM_MAX_LOCALS: u32 = 50000;

// Control opcodes.
export const OP_UNREACHABLE: u8 = 0x00;
export const OP_NOP: u8 = 0x01;
export const OP_BLOCK: u8 = 0x02;
export const OP_LOOP: u8 = 0x03;
export const OP_IF: u8 = 0x04;
export const OP_ELSE: u8 = 0x05;
export const OP_END: u8 = 0x0b;
export const OP_BR: u8 = 0x0c;
export const OP_BR_IF: u8 = 0x0d;
export const OP_BR_TABLE: u8 = 0x0e;
export const OP_RETURN: u8 = 0x0f;
export const OP_CALL: u8 = 0x10;
export const OP_CALL_INDIRECT: u8 = 0x11;

// Parametric opcodes.
export const OP_DROP: u8 = 0x1a;
export const OP_SELECT: u8 = 0x1b;

// Variable opcodes.
export const OP_LOCAL_GET: u8 = 0x20;
export const OP_LOCAL_SET: u8 = 0x21;
export const OP_LOCAL_TEE: u8 = 0x22;
export const OP_GLOBAL_GET: u8 = 0x23;
export const OP_GLOBAL_SET: u8 = 0x24;

// Memory opcodes.
export const OP_I32_LOAD: u8 = 0x28;
export const OP_I64_LOAD: u8 = 0x29;
export const OP_F32_LOAD: u8 = 0x2a;
export const OP_F64_LOAD: u8 = 0x2b;
export const OP_I32_LOAD8_S: u8 = 0x2c;
export const OP_I32_LOAD8_U: u8 = 0x2d;
export const OP_I32_LOAD16_S: u8 = 0x2e;
export const OP_I32_LOAD16_U: u8 = 0x2f;
export const OP_I64_LOAD8_S: u8 = 0x30;
export const OP_I64_LOAD8_U: u8 = 0x31;
export const OP_I64_LOAD16_S: u8 = 0x32;
export const OP_I64_LOAD16_U: u8 = 0x33;
export const OP_I64_LOAD32_S: u8 = 0x34;
export const OP_I64_LOAD32_U: u8 = 0x35;
export const OP_I32_STORE: u8 = 0x36;
export const OP_I64_STORE: u8 = 0x37;
export const OP_F32_STORE: u8 = 0x38;
export const OP_F64_STORE: u8 = 0x39;
export const OP_I32_STORE8: u8 = 0x3a;
export const OP_I32_STORE16: u8 = 0x3b;
export const OP_I64_STORE8: u8 = 0x3c;
export const OP_I64_STORE16: u8 = 0x3d;
export const OP_I64_STORE32: u8 = 0x3e;
export const OP_MEMORY_SIZE: u8 = 0x3f;
export const OP_MEMORY_GROW: u8 = 0x40;

// Numeric constant opcodes.
export const OP_I32_CONST: u8 = 0x41;
export const OP_I64_CONST: u8 = 0x42;
export const OP_F32_CONST: u8 = 0x43;
export const OP_F64_CONST: u8 = 0x44;

// Comparison opcodes.
export const OP_I32_EQZ: u8 = 0x45;
export const OP_I32_EQ: u8 = 0x46;
export const OP_I32_NE: u8 = 0x47;
export const OP_I32_LT_S: u8 = 0x48;
export const OP_I32_LT_U: u8 = 0x49;
export const OP_I32_GT_S: u8 = 0x4a;
export const OP_I32_GT_U: u8 = 0x4b;
export const OP_I32_LE_S: u8 = 0x4c;
export const OP_I32_LE_U: u8 = 0x4d;
export const OP_I32_GE_S: u8 = 0x4e;
export const OP_I32_GE_U: u8 = 0x4f;

export const OP_I64_EQZ: u8 = 0x50;
export const OP_I64_EQ: u8 = 0x51;
export const OP_I64_NE: u8 = 0x52;
export const OP_I64_LT_S: u8 = 0x53;
export const OP_I64_LT_U: u8 = 0x54;
export const OP_I64_GT_S: u8 = 0x55;
export const OP_I64_GT_U: u8 = 0x56;
export const OP_I64_LE_S: u8 = 0x57;
export const OP_I64_LE_U: u8 = 0x58;
export const OP_I64_GE_S: u8 = 0x59;
export const OP_I64_GE_U: u8 = 0x5a;

export const OP_F32_EQ: u8 = 0x5b;
export const OP_F32_NE: u8 = 0x5c;
export const OP_F32_LT: u8 = 0x5d;
export const OP_F32_GT: u8 = 0x5e;
export const OP_F32_LE: u8 = 0x5f;
export const OP_F32_GE: u8 = 0x60;

export const OP_F64_EQ: u8 = 0x61;
export const OP_F64_NE: u8 = 0x62;
export const OP_F64_LT: u8 = 0x63;
export const OP_F64_GT: u8 = 0x64;
export const OP_F64_LE: u8 = 0x65;
export const OP_F64_GE: u8 = 0x66;

// i32 arithmetic & bitwise.
export const OP_I32_CLZ: u8 = 0x67;
export const OP_I32_CTZ: u8 = 0x68;
export const OP_I32_POPCNT: u8 = 0x69;
export const OP_I32_ADD: u8 = 0x6a;
export const OP_I32_SUB: u8 = 0x6b;
export const OP_I32_MUL: u8 = 0x6c;
export const OP_I32_DIV_S: u8 = 0x6d;
export const OP_I32_DIV_U: u8 = 0x6e;
export const OP_I32_REM_S: u8 = 0x6f;
export const OP_I32_REM_U: u8 = 0x70;
export const OP_I32_AND: u8 = 0x71;
export const OP_I32_OR: u8 = 0x72;
export const OP_I32_XOR: u8 = 0x73;
export const OP_I32_SHL: u8 = 0x74;
export const OP_I32_SHR_S: u8 = 0x75;
export const OP_I32_SHR_U: u8 = 0x76;
export const OP_I32_ROTL: u8 = 0x77;
export const OP_I32_ROTR: u8 = 0x78;

// i64 arithmetic & bitwise.
export const OP_I64_CLZ: u8 = 0x79;
export const OP_I64_CTZ: u8 = 0x7a;
export const OP_I64_POPCNT: u8 = 0x7b;
export const OP_I64_ADD: u8 = 0x7c;
export const OP_I64_SUB: u8 = 0x7d;
export const OP_I64_MUL: u8 = 0x7e;
export const OP_I64_DIV_S: u8 = 0x7f;
export const OP_I64_DIV_U: u8 = 0x80;
export const OP_I64_REM_S: u8 = 0x81;
export const OP_I64_REM_U: u8 = 0x82;
export const OP_I64_AND: u8 = 0x83;
export const OP_I64_OR: u8 = 0x84;
export const OP_I64_XOR: u8 = 0x85;
export const OP_I64_SHL: u8 = 0x86;
export const OP_I64_SHR_S: u8 = 0x87;
export const OP_I64_SHR_U: u8 = 0x88;
export const OP_I64_ROTL: u8 = 0x89;
export const OP_I64_ROTR: u8 = 0x8a;

// f32 numeric.
export const OP_F32_ABS: u8 = 0x8b;
export const OP_F32_NEG: u8 = 0x8c;
export const OP_F32_CEIL: u8 = 0x8d;
export const OP_F32_FLOOR: u8 = 0x8e;
export const OP_F32_TRUNC: u8 = 0x8f;
export const OP_F32_NEAREST: u8 = 0x90;
export const OP_F32_SQRT: u8 = 0x91;
export const OP_F32_ADD: u8 = 0x92;
export const OP_F32_SUB: u8 = 0x93;
export const OP_F32_MUL: u8 = 0x94;
export const OP_F32_DIV: u8 = 0x95;
export const OP_F32_MIN: u8 = 0x96;
export const OP_F32_MAX: u8 = 0x97;
export const OP_F32_COPYSIGN: u8 = 0x98;

// f64 numeric.
export const OP_F64_ABS: u8 = 0x99;
export const OP_F64_NEG: u8 = 0x9a;
export const OP_F64_CEIL: u8 = 0x9b;
export const OP_F64_FLOOR: u8 = 0x9c;
export const OP_F64_TRUNC: u8 = 0x9d;
export const OP_F64_NEAREST: u8 = 0x9e;
export const OP_F64_SQRT: u8 = 0x9f;
export const OP_F64_ADD: u8 = 0xa0;
export const OP_F64_SUB: u8 = 0xa1;
export const OP_F64_MUL: u8 = 0xa2;
export const OP_F64_DIV: u8 = 0xa3;
export const OP_F64_MIN: u8 = 0xa4;
export const OP_F64_MAX: u8 = 0xa5;
export const OP_F64_COPYSIGN: u8 = 0xa6;

// Conversions & reinterprets.
export const OP_I32_WRAP_I64: u8 = 0xa7;
export const OP_I32_TRUNC_F32_S: u8 = 0xa8;
export const OP_I32_TRUNC_F32_U: u8 = 0xa9;
export const OP_I32_TRUNC_F64_S: u8 = 0xaa;
export const OP_I32_TRUNC_F64_U: u8 = 0xab;
export const OP_I64_EXTEND_I32_S: u8 = 0xac;
export const OP_I64_EXTEND_I32_U: u8 = 0xad;
export const OP_I64_TRUNC_F32_S: u8 = 0xae;
export const OP_I64_TRUNC_F32_U: u8 = 0xaf;
export const OP_I64_TRUNC_F64_S: u8 = 0xb0;
export const OP_I64_TRUNC_F64_U: u8 = 0xb1;
export const OP_F32_CONVERT_I32_S: u8 = 0xb2;
export const OP_F32_CONVERT_I32_U: u8 = 0xb3;
export const OP_F32_CONVERT_I64_S: u8 = 0xb4;
export const OP_F32_CONVERT_I64_U: u8 = 0xb5;
export const OP_F32_DEMOTE_F64: u8 = 0xb6;
export const OP_F64_CONVERT_I32_S: u8 = 0xb7;
export const OP_F64_CONVERT_I32_U: u8 = 0xb8;
export const OP_F64_CONVERT_I64_S: u8 = 0xb9;
export const OP_F64_CONVERT_I64_U: u8 = 0xba;
export const OP_F64_PROMOTE_F32: u8 = 0xbb;
export const OP_I32_REINTERPRET_F32: u8 = 0xbc;
export const OP_I64_REINTERPRET_F64: u8 = 0xbd;
export const OP_F32_REINTERPRET_I32: u8 = 0xbe;
export const OP_F64_REINTERPRET_I64: u8 = 0xbf;

// Sign-extension ops (standard extension).
export const OP_I32_EXTEND8_S: u8 = 0xc0;
export const OP_I32_EXTEND16_S: u8 = 0xc1;
export const OP_I64_EXTEND8_S: u8 = 0xc2;
export const OP_I64_EXTEND16_S: u8 = 0xc3;
export const OP_I64_EXTEND32_S: u8 = 0xc4;

export type WasmLimits = {
  min: u32;
  hasMax: boolean;
  max: u32;
};

export type WasmFuncType = {
  params: u8[];
  results: u8[];
};

export type WasmImport = {
  module: string;
  name: string;
  kind: u8;
  typeIdx: u32;
  tableLimits: WasmLimits;
  memLimits: WasmLimits;
  globalValType: u8;
  globalMutable: boolean;
};

export type WasmInitExpr = {
  kind: u8;
  valType: u8;
  bits: u64;
  globalIdx: u32;
};

export type WasmGlobalDef = {
  valType: u8;
  mutable: boolean;
  init: WasmInitExpr;
};

export type WasmExport = {
  name: string;
  kind: u8;
  index: u32;
};

export type WasmElemSeg = {
  tableIdx: u32;
  offset: WasmInitExpr;
  funcIndices: u32[];
};

export type WasmDataSeg = {
  memIdx: u32;
  offset: WasmInitExpr;
  data: u8[];
};

export type WasmBrTable = {
  targets: u32[];
  defaultTarget: u32;
};

export type WasmInstr = {
  op: u8;
  immA: u64;
  immB: u32;
  immC: u32;
};

export type WasmFuncBody = {
  typeIdx: u32;
  locals: u8[];
  code: WasmInstr[];
  brTables: WasmBrTable[];
};

export type WasmModule = {
  types: WasmFuncType[];
  imports: WasmImport[];
  numImportedFuncs: u32;
  numImportedTables: u32;
  numImportedMems: u32;
  numImportedGlobals: u32;
  funcTypeIndices: u32[];
  tables: WasmLimits[];
  memories: WasmLimits[];
  globals: WasmGlobalDef[];
  exports: WasmExport[];
  hasStart: boolean;
  startFunc: u32;
  elements: WasmElemSeg[];
  bodies: WasmFuncBody[];
  dataSegs: WasmDataSeg[];
};

export type DecodeResult =
  { ok: true; module: WasmModule } | { ok: false; error: string };

class ByteReader {
  bytes: u8[];
  pos: usize;
  end: usize;

  constructor(bytes: u8[], pos: usize, end: usize) {
    this.bytes = bytes;
    this.pos = pos;
    this.end = end;
  }

  remaining(): usize {
    return this.end - this.pos;
  }

  readByte(this: Mut<this>): i32 {
    if (this.pos >= this.end) return -1;
    const b = this.bytes[this.pos]!;
    this.pos += 1;
    return b as i32;
  }

  readU32LE(this: Mut<this>): i64 {
    if (this.end - this.pos < 4) return -1;
    const b0 = this.bytes[this.pos]! as u64;
    const b1 = this.bytes[this.pos + 1]! as u64;
    const b2 = this.bytes[this.pos + 2]! as u64;
    const b3 = this.bytes[this.pos + 3]! as u64;
    this.pos += 4;
    return (b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)) as i64;
  }

  readU64LE(this: Mut<this>): { ok: true; val: u64 } | { ok: false } {
    if (this.end - this.pos < 8) return { ok: false };
    let v: u64 = 0;
    for (let i: usize = 0; i < 8; i++) {
      v = v | ((this.bytes[this.pos + i]! as u64) << ((i * 8) as u64));
    }
    this.pos += 8;
    return { ok: true, val: v };
  }

  readVarU32(
    this: Mut<this>,
  ): { ok: true; val: u32 } | { ok: false; error: string } {
    let result: u32 = 0;
    let shift: u32 = 0;
    let count: u32 = 0;
    while (true) {
      if (this.pos >= this.end) {
        return { ok: false, error: "unexpected end of section or function" };
      }
      const b = this.bytes[this.pos]!;
      this.pos += 1;
      count += 1;
      if (count > 5) {
        return { ok: false, error: "integer representation too long" };
      }
      if (count === 5) {
        if ((b & 0x80) !== 0) {
          return { ok: false, error: "integer representation too long" };
        }
        if ((b & 0xf0) !== 0) {
          return { ok: false, error: "integer too large" };
        }
      }
      result = result | (((b & 0x7f) as u32) << shift);
      if ((b & 0x80) === 0) {
        return { ok: true, val: result };
      }
      shift += 7;
    }
  }

  readVarI32(
    this: Mut<this>,
  ): { ok: true; val: i32 } | { ok: false; error: string } {
    let result: u32 = 0;
    let shift: u32 = 0;
    let count: u32 = 0;
    while (true) {
      if (this.pos >= this.end) {
        return { ok: false, error: "unexpected end of section or function" };
      }
      const b = this.bytes[this.pos]!;
      this.pos += 1;
      count += 1;
      if (count > 5) {
        return { ok: false, error: "integer representation too long" };
      }
      if (count === 5) {
        if ((b & 0x80) !== 0) {
          return { ok: false, error: "integer representation too long" };
        }
        const sign = (b & 0x08) !== 0;
        const high = b & 0x78;
        if ((!sign && high !== 0) || (sign && high !== 0x78)) {
          return { ok: false, error: "integer too large" };
        }
      }
      result = result | (((b & 0x7f) as u32) << shift);
      shift += 7;
      if ((b & 0x80) === 0) {
        if (shift < 32 && (b & 0x40) !== 0) {
          result = result | ((0xffffffff as u32) << shift);
        }
        return { ok: true, val: result as i32 };
      }
    }
  }

  readVarI64(
    this: Mut<this>,
  ): { ok: true; val: i64 } | { ok: false; error: string } {
    let result: u64 = 0;
    let shift: u64 = 0;
    let count: u32 = 0;
    while (true) {
      if (this.pos >= this.end) {
        return { ok: false, error: "unexpected end of section or function" };
      }
      const b = this.bytes[this.pos]!;
      this.pos += 1;
      count += 1;
      if (count > 10) {
        return { ok: false, error: "integer representation too long" };
      }
      if (count === 10) {
        if ((b & 0x80) !== 0) {
          return { ok: false, error: "integer representation too long" };
        }
        const sign = (b & 0x01) !== 0;
        const high = b & 0x7f;
        if ((!sign && high !== 0x00) || (sign && high !== 0x7f)) {
          return { ok: false, error: "integer too large" };
        }
      }
      result = result | (((b & 0x7f) as u64) << shift);
      shift += 7;
      if ((b & 0x80) === 0) {
        if (shift < 64 && (b & 0x40) !== 0) {
          result = result | ((-1 as i64 as u64) << shift);
        }
        return { ok: true, val: result as i64 };
      }
    }
  }

  readVarS33(
    this: Mut<this>,
  ): { ok: true; val: i64 } | { ok: false; error: string } {
    let result: u64 = 0;
    let shift: u64 = 0;
    let count: u32 = 0;
    while (true) {
      if (this.pos >= this.end) {
        return { ok: false, error: "unexpected end of section or function" };
      }
      const b = this.bytes[this.pos]!;
      this.pos += 1;
      count += 1;
      if (count > 5) {
        return { ok: false, error: "integer representation too long" };
      }
      if (count === 5) {
        if ((b & 0x80) !== 0) {
          return { ok: false, error: "integer representation too long" };
        }
        const sign = (b & 0x10) !== 0;
        const high = b & 0x70;
        if ((!sign && high !== 0) || (sign && high !== 0x70)) {
          return { ok: false, error: "integer too large" };
        }
      }
      result = result | (((b & 0x7f) as u64) << shift);
      shift += 7;
      if ((b & 0x80) === 0) {
        if (shift < 64 && (b & 0x40) !== 0) {
          result = result | ((-1 as i64 as u64) << shift);
        }
        return { ok: true, val: result as i64 };
      }
    }
  }

  readName(
    this: Mut<this>,
  ): { ok: true; val: string } | { ok: false; error: string } {
    const lenRes = this.readVarU32();
    if (!lenRes.ok) return { ok: false, error: lenRes.error };
    const len = lenRes.val as usize;
    if (this.end - this.pos < len) {
      return { ok: false, error: "unexpected end of name" };
    }
    if (!isValidUtf8(this.bytes, this.pos, len)) {
      return { ok: false, error: "malformed UTF-8 encoding" };
    }
    const slice = this.bytes.slice(this.pos as i64, (this.pos + len) as i64);
    this.pos += len;
    return { ok: true, val: new TextDecoder().decode(slice) };
  }
}

function isValidUtf8(bytes: Ref<u8[]>, start: usize, len: usize): boolean {
  let i: usize = start;
  const end = start + len;
  while (i < end) {
    const b0 = bytes[i]!;
    if (b0 < 0x80) {
      i += 1;
    } else if (b0 >= 0xc2 && b0 <= 0xdf) {
      if (i + 1 >= end) return false;
      const b1 = bytes[i + 1]!;
      if ((b1 & 0xc0) !== 0x80) return false;
      i += 2;
    } else if (b0 >= 0xe0 && b0 <= 0xef) {
      if (i + 2 >= end) return false;
      const b1 = bytes[i + 1]!;
      const b2 = bytes[i + 2]!;
      if ((b1 & 0xc0) !== 0x80 || (b2 & 0xc0) !== 0x80) return false;
      if (b0 === 0xe0 && b1 < 0xa0) return false;
      if (b0 === 0xed && b1 >= 0xa0) return false;
      i += 3;
    } else if (b0 >= 0xf0 && b0 <= 0xf4) {
      if (i + 3 >= end) return false;
      const b1 = bytes[i + 1]!;
      const b2 = bytes[i + 2]!;
      const b3 = bytes[i + 3]!;
      if (
        (b1 & 0xc0) !== 0x80 ||
        (b2 & 0xc0) !== 0x80 ||
        (b3 & 0xc0) !== 0x80
      ) {
        return false;
      }
      if (b0 === 0xf0 && b1 < 0x90) return false;
      if (b0 === 0xf4 && b1 >= 0x90) return false;
      i += 4;
    } else {
      return false;
    }
  }
  return true;
}

export function isValType(b: u8): boolean {
  return b === VAL_I32 || b === VAL_I64 || b === VAL_F32 || b === VAL_F64;
}

export function valTypeName(t: u8): string {
  if (t === VAL_I32) return "i32";
  if (t === VAL_I64) return "i64";
  if (t === VAL_F32) return "f32";
  if (t === VAL_F64) return "f64";
  return "unknown";
}

function readLimits(
  r: Mut<ByteReader>,
  maxBound: u32,
  label: string,
  unit: string,
): { ok: true; limits: WasmLimits } | { ok: false; error: string } {
  const flag = r.readByte();
  if (flag < 0) return { ok: false, error: "unexpected end of limits" };
  if (flag !== 0 && flag !== 1) {
    return { ok: false, error: "malformed limits flags" };
  }
  const minRes = r.readVarU32();
  if (!minRes.ok) return { ok: false, error: minRes.error };
  const min = minRes.val;
  if (min > maxBound) {
    return {
      ok: false,
      error: `${label} size must be at most ${maxBound} ${unit}`,
    };
  }
  if (flag === 1) {
    const maxRes = r.readVarU32();
    if (!maxRes.ok) return { ok: false, error: maxRes.error };
    const max = maxRes.val;
    if (max > maxBound) {
      return {
        ok: false,
        error: `${label} size must be at most ${maxBound} ${unit}`,
      };
    }
    if (min > max) {
      return {
        ok: false,
        error: "size minimum must not be greater than maximum",
      };
    }
    return { ok: true, limits: { min, hasMax: true, max } };
  }
  return { ok: true, limits: { min, hasMax: false, max: maxBound } };
}

function readInitExpr(
  r: Mut<ByteReader>,
  expectedType: u8,
  importedGlobals: Ref<WasmImport[]>,
): { ok: true; expr: WasmInitExpr } | { ok: false; error: string } {
  const op = r.readByte();
  if (op < 0) return { ok: false, error: "unexpected end of init expression" };
  let expr: WasmInitExpr = {
    kind: INIT_CONST,
    valType: VAL_I32,
    bits: 0,
    globalIdx: 0,
  };
  const opu = op as u8;
  if (opu === OP_I32_CONST) {
    const v = r.readVarI32();
    if (!v.ok) return { ok: false, error: v.error };
    expr = {
      kind: INIT_CONST,
      valType: VAL_I32,
      bits: v.val as u32 as u64,
      globalIdx: 0,
    };
  } else if (opu === OP_I64_CONST) {
    const v = r.readVarI64();
    if (!v.ok) return { ok: false, error: v.error };
    expr = {
      kind: INIT_CONST,
      valType: VAL_I64,
      bits: v.val as u64,
      globalIdx: 0,
    };
  } else if (opu === OP_F32_CONST) {
    const v = r.readU32LE();
    if (v < 0) return { ok: false, error: "unexpected end of f32.const" };
    expr = {
      kind: INIT_CONST,
      valType: VAL_F32,
      bits: v as u64,
      globalIdx: 0,
    };
  } else if (opu === OP_F64_CONST) {
    const v = r.readU64LE();
    if (!v.ok) return { ok: false, error: "unexpected end of f64.const" };
    expr = {
      kind: INIT_CONST,
      valType: VAL_F64,
      bits: v.val,
      globalIdx: 0,
    };
  } else if (opu === OP_GLOBAL_GET) {
    const idxRes = r.readVarU32();
    if (!idxRes.ok) return { ok: false, error: idxRes.error };
    const idx = idxRes.val;
    if ((idx as usize) >= importedGlobals.length) {
      return {
        ok: false,
        error: "constant expression required: unknown or non-imported global",
      };
    }
    const imp: Ref<WasmImport> = importedGlobals[idx as usize]!;
    if (imp.globalMutable) {
      return {
        ok: false,
        error: "constant expression required: global is mutable",
      };
    }
    expr = {
      kind: INIT_GLOBAL,
      valType: imp.globalValType,
      bits: 0,
      globalIdx: idx,
    };
  } else {
    return { ok: false, error: "constant expression required" };
  }

  const endOp = r.readByte();
  if (endOp !== (OP_END as i32)) {
    return { ok: false, error: "constant expression missing end opcode" };
  }
  if (expr.valType !== expectedType) {
    return {
      ok: false,
      error: `type mismatch in init expression: expected ${valTypeName(expectedType)}, got ${valTypeName(expr.valType)}`,
    };
  }
  return { ok: true, expr };
}

// Validation frame for structured control flow.
type CtrlFrame = {
  opcode: u8;
  startTypes: u8[];
  endTypes: u8[];
  height: usize;
  unreachable: boolean;
  instrPc: u32;
  elsePc: u32;
};

type GlobalMeta = {
  valType: u8;
  mutable: boolean;
};

class Validator {
  vals: u8[] = [];
  ctrls: CtrlFrame[] = [];

  pushVal(this: Mut<this>, t: u8): void {
    this.vals.push(t);
  }

  pushVals(this: Mut<this>, ts: Ref<u8[]>): void {
    for (let i: usize = 0; i < ts.length; i++) {
      this.vals.push(ts[i]!);
    }
  }

  popVal(
    this: Mut<this>,
  ): { ok: true; val: u8 } | { ok: false; error: string } {
    if (this.ctrls.length === 0) {
      return { ok: false, error: "control stack underflow" };
    }
    const frame: Ref<CtrlFrame> = this.ctrls[this.ctrls.length - 1]!;
    if (this.vals.length === frame.height && frame.unreachable) {
      return { ok: true, val: VAL_UNKNOWN };
    }
    if (this.vals.length === frame.height) {
      return { ok: false, error: "type mismatch: operand stack underflow" };
    }
    const top = this.vals.pop()!;
    return { ok: true, val: top };
  }

  popExpect(
    this: Mut<this>,
    expected: u8,
  ): { ok: true; val: u8 } | { ok: false; error: string } {
    const res = this.popVal();
    if (!res.ok) return res;
    const actual = res.val;
    if (
      actual !== expected &&
      actual !== VAL_UNKNOWN &&
      expected !== VAL_UNKNOWN
    ) {
      return {
        ok: false,
        error: `type mismatch: expected ${valTypeName(expected)}, got ${valTypeName(actual)}`,
      };
    }
    return { ok: true, val: actual === VAL_UNKNOWN ? expected : actual };
  }

  popVals(
    this: Mut<this>,
    expected: Ref<u8[]>,
  ): { ok: true } | { ok: false; error: string } {
    let i = expected.length;
    while (i > 0) {
      i -= 1;
      const r = this.popExpect(expected[i]!);
      if (!r.ok) return { ok: false, error: r.error };
    }
    return { ok: true };
  }

  pushCtrl(
    this: Mut<this>,
    opcode: u8,
    startTypes: u8[],
    endTypes: u8[],
    instrPc: u32,
  ): void {
    this.ctrls.push({
      opcode,
      startTypes: startTypes.clone(),
      endTypes: endTypes.clone(),
      height: this.vals.length,
      unreachable: false,
      instrPc,
      elsePc: 0,
    });
    this.pushVals(startTypes);
  }

  popCtrl(
    this: Mut<this>,
  ): { ok: true; frame: CtrlFrame } | { ok: false; error: string } {
    if (this.ctrls.length === 0) {
      return { ok: false, error: "control stack underflow" };
    }
    const frame = this.ctrls[this.ctrls.length - 1]!.clone();
    const popRes = this.popVals(frame.endTypes);
    if (!popRes.ok) return { ok: false, error: popRes.error };
    if (this.vals.length !== frame.height) {
      return {
        ok: false,
        error:
          "type mismatch: unexpected values remaining on stack at end of block",
      };
    }
    this.ctrls.pop();
    return { ok: true, frame };
  }

  setUnreachable(this: Mut<this>): void {
    const idx = this.ctrls.length - 1;
    const h = this.ctrls[idx]!.height;
    while (this.vals.length > h) {
      this.vals.pop();
    }
    this.ctrls[idx]!.unreachable = true;
  }

  labelTypes(
    depth: u32,
  ): { ok: true; types: u8[] } | { ok: false; error: string } {
    if ((depth as usize) >= this.ctrls.length) {
      return { ok: false, error: "unknown label" };
    }
    const frame: Ref<CtrlFrame> =
      this.ctrls[this.ctrls.length - 1 - (depth as usize)]!;
    if (frame.opcode === OP_LOOP) {
      return { ok: true, types: frame.startTypes.clone() };
    }
    return { ok: true, types: frame.endTypes.clone() };
  }
}

function sameTypes(a: Ref<u8[]>, b: Ref<u8[]>): boolean {
  if (a.length !== b.length) return false;
  for (let i: usize = 0; i < a.length; i++) {
    if (a[i]! !== b[i]!) return false;
  }
  return true;
}

function memAccessNaturalAlign(op: u8): u32 {
  if (
    op === OP_I32_LOAD8_S ||
    op === OP_I32_LOAD8_U ||
    op === OP_I64_LOAD8_S ||
    op === OP_I64_LOAD8_U ||
    op === OP_I32_STORE8 ||
    op === OP_I64_STORE8
  ) {
    return 0;
  }
  if (
    op === OP_I32_LOAD16_S ||
    op === OP_I32_LOAD16_U ||
    op === OP_I64_LOAD16_S ||
    op === OP_I64_LOAD16_U ||
    op === OP_I32_STORE16 ||
    op === OP_I64_STORE16
  ) {
    return 1;
  }
  if (
    op === OP_I32_LOAD ||
    op === OP_F32_LOAD ||
    op === OP_I64_LOAD32_S ||
    op === OP_I64_LOAD32_U ||
    op === OP_I32_STORE ||
    op === OP_F32_STORE ||
    op === OP_I64_STORE32
  ) {
    return 2;
  }
  return 3;
}

function decodeAndValidateBody(
  r: Mut<ByteReader>,
  typeIdx: u32,
  types: Ref<WasmFuncType[]>,
  allFuncTypeIndices: Ref<u32[]>,
  allGlobals: Ref<GlobalMeta[]>,
  hasMem: boolean,
  hasTable: boolean,
): { ok: true; body: WasmFuncBody } | { ok: false; error: string } {
  const funcType: Ref<WasmFuncType> = types[typeIdx as usize]!;

  // Decode local declarations.
  const localGroupCountRes = r.readVarU32();
  if (!localGroupCountRes.ok)
    return { ok: false, error: localGroupCountRes.error };
  let locals: u8[] = [];
  for (let i: usize = 0; i < funcType.params.length; i++) {
    locals.push(funcType.params[i]!);
  }
  let declaredLocals: u32 = 0;
  for (let g: u32 = 0; g < localGroupCountRes.val; g++) {
    const cntRes = r.readVarU32();
    if (!cntRes.ok) return { ok: false, error: cntRes.error };
    const cnt = cntRes.val;
    if (cnt > WASM_MAX_LOCALS || declaredLocals + cnt > WASM_MAX_LOCALS) {
      return { ok: false, error: "too many locals" };
    }
    const vt = r.readByte();
    if (vt < 0 || !isValType(vt as u8)) {
      return { ok: false, error: "invalid local value type" };
    }
    declaredLocals += cnt;
    for (let k: u32 = 0; k < cnt; k++) {
      locals.push(vt as u8);
    }
  }

  let code: WasmInstr[] = [];
  let brTables: WasmBrTable[] = [];
  let val = new Validator();
  val.pushCtrl(OP_BLOCK, [], funcType.results.clone(), 0);

  while (val.ctrls.length > 0) {
    const rawOp = r.readByte();
    if (rawOp < 0) {
      return { ok: false, error: "unexpected end of function body" };
    }
    const op = rawOp as u8;
    const pc = code.length as u32;

    if (op === OP_UNREACHABLE) {
      val.setUnreachable();
      code.push({ op, immA: 0, immB: 0, immC: 0 });
    } else if (op === OP_NOP) {
      code.push({ op, immA: 0, immB: 0, immC: 0 });
    } else if (op === OP_BLOCK || op === OP_LOOP || op === OP_IF) {
      // Decode block type.
      if (r.remaining() === 0) {
        return { ok: false, error: "unexpected end of block type" };
      }
      let bParams: u8[] = [];
      let bResults: u8[] = [];
      const peek = r.bytes[r.pos]!;
      if (peek === 0x40) {
        r.pos += 1;
      } else if (isValType(peek)) {
        r.pos += 1;
        bResults.push(peek);
      } else {
        const btRes = r.readVarS33();
        if (!btRes.ok) return { ok: false, error: btRes.error };
        if (btRes.val < 0 || (btRes.val as usize) >= types.length) {
          return { ok: false, error: "invalid block type index" };
        }
        const bt: Ref<WasmFuncType> = types[btRes.val as usize]!;
        bParams = bt.params.clone();
        bResults = bt.results.clone();
      }

      if (op === OP_IF) {
        const cRes = val.popExpect(VAL_I32);
        if (!cRes.ok) return { ok: false, error: cRes.error };
      }
      const pRes = val.popVals(bParams);
      if (!pRes.ok) return { ok: false, error: pRes.error };

      const packedArity =
        ((bParams.length as u64) << 32) | (bResults.length as u64);
      val.pushCtrl(op, bParams, bResults, pc);
      code.push({ op, immA: packedArity, immB: 0, immC: 0 });
    } else if (op === OP_ELSE) {
      const popRes = val.popCtrl();
      if (!popRes.ok) return { ok: false, error: popRes.error };
      const frame = popRes.frame;
      if (frame.opcode !== OP_IF) {
        return { ok: false, error: "else without matching if" };
      }
      val.pushCtrl(OP_ELSE, frame.startTypes, frame.endTypes, frame.instrPc);
      val.ctrls[val.ctrls.length - 1]!.elsePc = pc;
      code[frame.instrPc as usize]!.immB = pc;
      code.push({ op, immA: 0, immB: 0, immC: 0 });
    } else if (op === OP_END) {
      const popRes = val.popCtrl();
      if (!popRes.ok) return { ok: false, error: popRes.error };
      const frame = popRes.frame;
      if (
        frame.opcode === OP_IF &&
        !sameTypes(frame.startTypes, frame.endTypes)
      ) {
        return {
          ok: false,
          error:
            "type mismatch: if without else must have matching param and result types",
        };
      }
      val.pushVals(frame.endTypes);
      if (val.ctrls.length > 0) {
        // Patch matching block/loop/if (and else if present) with end PC.
        code[frame.instrPc as usize]!.immC = pc;
        if (frame.elsePc > 0) {
          code[frame.elsePc as usize]!.immC = pc;
        }
      }
      code.push({ op, immA: 0, immB: 0, immC: 0 });
    } else if (op === OP_BR) {
      const dRes = r.readVarU32();
      if (!dRes.ok) return { ok: false, error: dRes.error };
      const ltRes = val.labelTypes(dRes.val);
      if (!ltRes.ok) return { ok: false, error: ltRes.error };
      const pRes = val.popVals(ltRes.types);
      if (!pRes.ok) return { ok: false, error: pRes.error };
      val.setUnreachable();
      code.push({ op, immA: dRes.val as u64, immB: 0, immC: 0 });
    } else if (op === OP_BR_IF) {
      const dRes = r.readVarU32();
      if (!dRes.ok) return { ok: false, error: dRes.error };
      const ltRes = val.labelTypes(dRes.val);
      if (!ltRes.ok) return { ok: false, error: ltRes.error };
      const cRes = val.popExpect(VAL_I32);
      if (!cRes.ok) return { ok: false, error: cRes.error };
      const pRes = val.popVals(ltRes.types);
      if (!pRes.ok) return { ok: false, error: pRes.error };
      val.pushVals(ltRes.types);
      code.push({ op, immA: dRes.val as u64, immB: 0, immC: 0 });
    } else if (op === OP_BR_TABLE) {
      const cntRes = r.readVarU32();
      if (!cntRes.ok) return { ok: false, error: cntRes.error };
      let targets: u32[] = [];
      for (let i: u32 = 0; i < cntRes.val; i++) {
        const tRes = r.readVarU32();
        if (!tRes.ok) return { ok: false, error: tRes.error };
        targets.push(tRes.val);
      }
      const defRes = r.readVarU32();
      if (!defRes.ok) return { ok: false, error: defRes.error };
      const defTarget = defRes.val;
      const defLt = val.labelTypes(defTarget);
      if (!defLt.ok) return { ok: false, error: defLt.error };
      const arity = defLt.types.length;
      for (let i: usize = 0; i < targets.length; i++) {
        const tLt = val.labelTypes(targets[i]!);
        if (!tLt.ok) return { ok: false, error: tLt.error };
        if (tLt.types.length !== arity) {
          return {
            ok: false,
            error: "type mismatch: br_table target arity mismatch",
          };
        }
      }
      const cRes = val.popExpect(VAL_I32);
      if (!cRes.ok) return { ok: false, error: cRes.error };
      // Validate against each target's types (polymorphic stack check).
      for (let i: usize = 0; i < targets.length; i++) {
        const tLt = val.labelTypes(targets[i]!);
        if (!tLt.ok) return { ok: false, error: tLt.error };
        const pRes = val.popVals(tLt.types);
        if (!pRes.ok) return { ok: false, error: pRes.error };
        val.pushVals(tLt.types);
      }
      const defPop = val.popVals(defLt.types);
      if (!defPop.ok) return { ok: false, error: defPop.error };
      val.setUnreachable();
      const tableIdx = brTables.length as u64;
      brTables.push({ targets, defaultTarget: defTarget });
      code.push({ op, immA: tableIdx, immB: 0, immC: 0 });
    } else if (op === OP_RETURN) {
      const pRes = val.popVals(funcType.results);
      if (!pRes.ok) return { ok: false, error: pRes.error };
      val.setUnreachable();
      code.push({ op, immA: 0, immB: 0, immC: 0 });
    } else if (op === OP_CALL) {
      const idxRes = r.readVarU32();
      if (!idxRes.ok) return { ok: false, error: idxRes.error };
      if ((idxRes.val as usize) >= allFuncTypeIndices.length) {
        return { ok: false, error: "unknown function" };
      }
      const calleeType: Ref<WasmFuncType> =
        types[allFuncTypeIndices[idxRes.val as usize]! as usize]!;
      const pRes = val.popVals(calleeType.params);
      if (!pRes.ok) return { ok: false, error: pRes.error };
      val.pushVals(calleeType.results);
      code.push({ op, immA: idxRes.val as u64, immB: 0, immC: 0 });
    } else if (op === OP_CALL_INDIRECT) {
      const tIdxRes = r.readVarU32();
      if (!tIdxRes.ok) return { ok: false, error: tIdxRes.error };
      const tblByte = r.readByte();
      if (tblByte !== 0) {
        return { ok: false, error: "zero byte expected after call_indirect" };
      }
      if (!hasTable) {
        return { ok: false, error: "unknown table" };
      }
      if ((tIdxRes.val as usize) >= types.length) {
        return { ok: false, error: "unknown type" };
      }
      const cRes = val.popExpect(VAL_I32);
      if (!cRes.ok) return { ok: false, error: cRes.error };
      const calleeType: Ref<WasmFuncType> = types[tIdxRes.val as usize]!;
      const pRes = val.popVals(calleeType.params);
      if (!pRes.ok) return { ok: false, error: pRes.error };
      val.pushVals(calleeType.results);
      code.push({ op, immA: tIdxRes.val as u64, immB: 0, immC: 0 });
    } else if (op === OP_DROP) {
      const p = val.popVal();
      if (!p.ok) return { ok: false, error: p.error };
      code.push({ op, immA: 0, immB: 0, immC: 0 });
    } else if (op === OP_SELECT) {
      const cRes = val.popExpect(VAL_I32);
      if (!cRes.ok) return { ok: false, error: cRes.error };
      const t1 = val.popVal();
      if (!t1.ok) return { ok: false, error: t1.error };
      const t2 = val.popExpect(t1.val);
      if (!t2.ok) return { ok: false, error: t2.error };
      val.pushVal(t2.val);
      code.push({ op, immA: 0, immB: 0, immC: 0 });
    } else if (op === OP_LOCAL_GET) {
      const idxRes = r.readVarU32();
      if (!idxRes.ok) return { ok: false, error: idxRes.error };
      if ((idxRes.val as usize) >= locals.length) {
        return { ok: false, error: "unknown local" };
      }
      val.pushVal(locals[idxRes.val as usize]!);
      code.push({ op, immA: idxRes.val as u64, immB: 0, immC: 0 });
    } else if (op === OP_LOCAL_SET) {
      const idxRes = r.readVarU32();
      if (!idxRes.ok) return { ok: false, error: idxRes.error };
      if ((idxRes.val as usize) >= locals.length) {
        return { ok: false, error: "unknown local" };
      }
      const p = val.popExpect(locals[idxRes.val as usize]!);
      if (!p.ok) return { ok: false, error: p.error };
      code.push({ op, immA: idxRes.val as u64, immB: 0, immC: 0 });
    } else if (op === OP_LOCAL_TEE) {
      const idxRes = r.readVarU32();
      if (!idxRes.ok) return { ok: false, error: idxRes.error };
      if ((idxRes.val as usize) >= locals.length) {
        return { ok: false, error: "unknown local" };
      }
      const lt = locals[idxRes.val as usize]!;
      const p = val.popExpect(lt);
      if (!p.ok) return { ok: false, error: p.error };
      val.pushVal(lt);
      code.push({ op, immA: idxRes.val as u64, immB: 0, immC: 0 });
    } else if (op === OP_GLOBAL_GET) {
      const idxRes = r.readVarU32();
      if (!idxRes.ok) return { ok: false, error: idxRes.error };
      if ((idxRes.val as usize) >= allGlobals.length) {
        return { ok: false, error: "unknown global" };
      }
      val.pushVal(allGlobals[idxRes.val as usize]!.valType);
      code.push({ op, immA: idxRes.val as u64, immB: 0, immC: 0 });
    } else if (op === OP_GLOBAL_SET) {
      const idxRes = r.readVarU32();
      if (!idxRes.ok) return { ok: false, error: idxRes.error };
      if ((idxRes.val as usize) >= allGlobals.length) {
        return { ok: false, error: "unknown global" };
      }
      const g: Ref<GlobalMeta> = allGlobals[idxRes.val as usize]!;
      if (!g.mutable) {
        return { ok: false, error: "global is immutable" };
      }
      const p = val.popExpect(g.valType);
      if (!p.ok) return { ok: false, error: p.error };
      code.push({ op, immA: idxRes.val as u64, immB: 0, immC: 0 });
    } else if (op >= OP_I32_LOAD && op <= OP_I64_STORE32) {
      if (!hasMem) {
        return { ok: false, error: "unknown memory" };
      }
      const alignRes = r.readVarU32();
      if (!alignRes.ok) return { ok: false, error: alignRes.error };
      const offRes = r.readVarU32();
      if (!offRes.ok) return { ok: false, error: offRes.error };
      if (alignRes.val > memAccessNaturalAlign(op)) {
        return {
          ok: false,
          error: "alignment must not be larger than natural",
        };
      }
      if (op <= OP_I64_LOAD32_U) {
        const aRes = val.popExpect(VAL_I32);
        if (!aRes.ok) return { ok: false, error: aRes.error };
        let resType = VAL_I32;
        if (
          op === OP_I64_LOAD ||
          (op >= OP_I64_LOAD8_S && op <= OP_I64_LOAD32_U)
        ) {
          resType = VAL_I64;
        } else if (op === OP_F32_LOAD) {
          resType = VAL_F32;
        } else if (op === OP_F64_LOAD) {
          resType = VAL_F64;
        }
        val.pushVal(resType);
      } else {
        let valType = VAL_I32;
        if (
          op === OP_I64_STORE ||
          (op >= OP_I64_STORE8 && op <= OP_I64_STORE32)
        ) {
          valType = VAL_I64;
        } else if (op === OP_F32_STORE) {
          valType = VAL_F32;
        } else if (op === OP_F64_STORE) {
          valType = VAL_F64;
        }
        const vRes = val.popExpect(valType);
        if (!vRes.ok) return { ok: false, error: vRes.error };
        const aRes = val.popExpect(VAL_I32);
        if (!aRes.ok) return { ok: false, error: aRes.error };
      }
      code.push({ op, immA: offRes.val as u64, immB: alignRes.val, immC: 0 });
    } else if (op === OP_MEMORY_SIZE) {
      const memByte = r.readByte();
      if (memByte !== 0) {
        return { ok: false, error: "zero byte expected after memory.size" };
      }
      if (!hasMem) return { ok: false, error: "unknown memory" };
      val.pushVal(VAL_I32);
      code.push({ op, immA: 0, immB: 0, immC: 0 });
    } else if (op === OP_MEMORY_GROW) {
      const memByte = r.readByte();
      if (memByte !== 0) {
        return { ok: false, error: "zero byte expected after memory.grow" };
      }
      if (!hasMem) return { ok: false, error: "unknown memory" };
      const p = val.popExpect(VAL_I32);
      if (!p.ok) return { ok: false, error: p.error };
      val.pushVal(VAL_I32);
      code.push({ op, immA: 0, immB: 0, immC: 0 });
    } else if (op === OP_I32_CONST) {
      const v = r.readVarI32();
      if (!v.ok) return { ok: false, error: v.error };
      val.pushVal(VAL_I32);
      code.push({ op, immA: v.val as u32 as u64, immB: 0, immC: 0 });
    } else if (op === OP_I64_CONST) {
      const v = r.readVarI64();
      if (!v.ok) return { ok: false, error: v.error };
      val.pushVal(VAL_I64);
      code.push({ op, immA: v.val as u64, immB: 0, immC: 0 });
    } else if (op === OP_F32_CONST) {
      const v = r.readU32LE();
      if (v < 0) return { ok: false, error: "unexpected end of f32.const" };
      val.pushVal(VAL_F32);
      code.push({ op, immA: v as u64, immB: 0, immC: 0 });
    } else if (op === OP_F64_CONST) {
      const v = r.readU64LE();
      if (!v.ok) return { ok: false, error: "unexpected end of f64.const" };
      val.pushVal(VAL_F64);
      code.push({ op, immA: v.val, immB: 0, immC: 0 });
    } else {
      const checkRes = validateNumericOp(val, op);
      if (!checkRes.ok) return { ok: false, error: checkRes.error };
      code.push({ op, immA: 0, immB: 0, immC: 0 });
    }
  }

  if (r.remaining() !== 0) {
    return {
      ok: false,
      error: "section size mismatch: trailing bytes after function end",
    };
  }

  return {
    ok: true,
    body: {
      typeIdx,
      locals,
      code,
      brTables,
    },
  };
}

function validateUnary(
  val: Mut<Validator>,
  inType: u8,
  outType: u8,
): { ok: true } | { ok: false; error: string } {
  const p = val.popExpect(inType);
  if (!p.ok) return { ok: false, error: p.error };
  val.pushVal(outType);
  return { ok: true };
}

function validateBinary(
  val: Mut<Validator>,
  inType: u8,
  outType: u8,
): { ok: true } | { ok: false; error: string } {
  const b = val.popExpect(inType);
  if (!b.ok) return { ok: false, error: b.error };
  const a = val.popExpect(inType);
  if (!a.ok) return { ok: false, error: a.error };
  val.pushVal(outType);
  return { ok: true };
}

function validateNumericOp(
  val: Mut<Validator>,
  op: u8,
): { ok: true } | { ok: false; error: string } {
  if (op === OP_I32_EQZ) return validateUnary(val, VAL_I32, VAL_I32);
  if (op >= OP_I32_EQ && op <= OP_I32_GE_U) {
    return validateBinary(val, VAL_I32, VAL_I32);
  }
  if (op === OP_I64_EQZ) return validateUnary(val, VAL_I64, VAL_I32);
  if (op >= OP_I64_EQ && op <= OP_I64_GE_U) {
    return validateBinary(val, VAL_I64, VAL_I32);
  }
  if (op >= OP_F32_EQ && op <= OP_F32_GE) {
    return validateBinary(val, VAL_F32, VAL_I32);
  }
  if (op >= OP_F64_EQ && op <= OP_F64_GE) {
    return validateBinary(val, VAL_F64, VAL_I32);
  }
  if (op >= OP_I32_CLZ && op <= OP_I32_POPCNT) {
    return validateUnary(val, VAL_I32, VAL_I32);
  }
  if (op >= OP_I32_ADD && op <= OP_I32_ROTR) {
    return validateBinary(val, VAL_I32, VAL_I32);
  }
  if (op >= OP_I64_CLZ && op <= OP_I64_POPCNT) {
    return validateUnary(val, VAL_I64, VAL_I64);
  }
  if (op >= OP_I64_ADD && op <= OP_I64_ROTR) {
    return validateBinary(val, VAL_I64, VAL_I64);
  }
  if (op >= OP_F32_ABS && op <= OP_F32_SQRT) {
    return validateUnary(val, VAL_F32, VAL_F32);
  }
  if (op >= OP_F32_ADD && op <= OP_F32_COPYSIGN) {
    return validateBinary(val, VAL_F32, VAL_F32);
  }
  if (op >= OP_F64_ABS && op <= OP_F64_SQRT) {
    return validateUnary(val, VAL_F64, VAL_F64);
  }
  if (op >= OP_F64_ADD && op <= OP_F64_COPYSIGN) {
    return validateBinary(val, VAL_F64, VAL_F64);
  }
  if (op === OP_I32_WRAP_I64) return validateUnary(val, VAL_I64, VAL_I32);
  if (op === OP_I32_TRUNC_F32_S || op === OP_I32_TRUNC_F32_U) {
    return validateUnary(val, VAL_F32, VAL_I32);
  }
  if (op === OP_I32_TRUNC_F64_S || op === OP_I32_TRUNC_F64_U) {
    return validateUnary(val, VAL_F64, VAL_I32);
  }
  if (op === OP_I64_EXTEND_I32_S || op === OP_I64_EXTEND_I32_U) {
    return validateUnary(val, VAL_I32, VAL_I64);
  }
  if (op === OP_I64_TRUNC_F32_S || op === OP_I64_TRUNC_F32_U) {
    return validateUnary(val, VAL_F32, VAL_I64);
  }
  if (op === OP_I64_TRUNC_F64_S || op === OP_I64_TRUNC_F64_U) {
    return validateUnary(val, VAL_F64, VAL_I64);
  }
  if (op === OP_F32_CONVERT_I32_S || op === OP_F32_CONVERT_I32_U) {
    return validateUnary(val, VAL_I32, VAL_F32);
  }
  if (op === OP_F32_CONVERT_I64_S || op === OP_F32_CONVERT_I64_U) {
    return validateUnary(val, VAL_I64, VAL_F32);
  }
  if (op === OP_F32_DEMOTE_F64) return validateUnary(val, VAL_F64, VAL_F32);
  if (op === OP_F64_CONVERT_I32_S || op === OP_F64_CONVERT_I32_U) {
    return validateUnary(val, VAL_I32, VAL_F64);
  }
  if (op === OP_F64_CONVERT_I64_S || op === OP_F64_CONVERT_I64_U) {
    return validateUnary(val, VAL_I64, VAL_F64);
  }
  if (op === OP_F64_PROMOTE_F32) return validateUnary(val, VAL_F32, VAL_F64);
  if (op === OP_I32_REINTERPRET_F32)
    return validateUnary(val, VAL_F32, VAL_I32);
  if (op === OP_I64_REINTERPRET_F64)
    return validateUnary(val, VAL_F64, VAL_I64);
  if (op === OP_F32_REINTERPRET_I32)
    return validateUnary(val, VAL_I32, VAL_F32);
  if (op === OP_F64_REINTERPRET_I64)
    return validateUnary(val, VAL_I64, VAL_F64);
  if (op === OP_I32_EXTEND8_S || op === OP_I32_EXTEND16_S) {
    return validateUnary(val, VAL_I32, VAL_I32);
  }
  if (
    op === OP_I64_EXTEND8_S ||
    op === OP_I64_EXTEND16_S ||
    op === OP_I64_EXTEND32_S
  ) {
    return validateUnary(val, VAL_I64, VAL_I64);
  }
  return { ok: false, error: `illegal opcode 0x${op.toString(16)}` };
}

// Decodes and fully validates a WebAssembly 1.0 binary module.
export function decodeModule(bytes: Ref<u8[]>): DecodeResult {
  if (bytes.length < 4) {
    return {
      ok: false,
      error: "WASM module load failed: magic header not detected",
    };
  }
  if (
    bytes[0]! !== 0x00 ||
    bytes[1]! !== 0x61 ||
    bytes[2]! !== 0x73 ||
    bytes[3]! !== 0x6d
  ) {
    return {
      ok: false,
      error: "WASM module load failed: magic header not detected",
    };
  }
  if (bytes.length < 8) {
    return {
      ok: false,
      error: "WASM module load failed: unexpected end of header",
    };
  }
  if (
    bytes[4]! !== 0x01 ||
    bytes[5]! !== 0x00 ||
    bytes[6]! !== 0x00 ||
    bytes[7]! !== 0x00
  ) {
    return {
      ok: false,
      error: "WASM module load failed: unknown binary version",
    };
  }

  let ownedBytes: u8[] = [];
  for (let i: usize = 0; i < bytes.length; i++) {
    ownedBytes.push(bytes[i]!);
  }
  const totalLen = ownedBytes.length;
  let r = new ByteReader(ownedBytes, 8, totalLen);

  let types: WasmFuncType[] = [];
  let imports: WasmImport[] = [];
  let importedGlobals: WasmImport[] = [];
  let numImportedFuncs: u32 = 0;
  let numImportedTables: u32 = 0;
  let numImportedMems: u32 = 0;
  let numImportedGlobals: u32 = 0;
  let allFuncTypeIndices: u32[] = [];
  let funcTypeIndices: u32[] = [];
  let tables: WasmLimits[] = [];
  let memories: WasmLimits[] = [];
  let globals: WasmGlobalDef[] = [];
  let allGlobals: GlobalMeta[] = [];
  let exports: WasmExport[] = [];
  let hasStart = false;
  let startFunc: u32 = 0;
  let elements: WasmElemSeg[] = [];
  let bodies: WasmFuncBody[] = [];
  let dataSegs: WasmDataSeg[] = [];

  let lastSectionId: u8 = 0;

  while (r.remaining() > 0) {
    const rawId = r.readByte();
    if (rawId < 0) break;
    const secId = rawId as u8;
    const sizeRes = r.readVarU32();
    if (!sizeRes.ok) return { ok: false, error: sizeRes.error };
    const secSize = sizeRes.val as usize;
    if (r.remaining() < secSize) {
      return { ok: false, error: "unexpected end of section" };
    }
    const secEnd = r.pos + secSize;

    if (secId !== 0) {
      if (secId > 11) {
        return { ok: false, error: `malformed section id ${secId}` };
      }
      if (secId <= lastSectionId) {
        return {
          ok: false,
          error: "junk after last section: out-of-order section",
        };
      }
      lastSectionId = secId;
    }

    const secSlice = r.bytes.slice(r.pos as i64, secEnd as i64);
    let sr = new ByteReader(secSlice, 0, secSize);

    if (secId === 0) {
      // Custom section: validate its UTF-8 name, skip payload.
      const nameRes = sr.readName();
      if (!nameRes.ok) return { ok: false, error: nameRes.error };
      sr.pos = sr.end;
    } else if (secId === 1) {
      // Type section.
      const cntRes = sr.readVarU32();
      if (!cntRes.ok) return { ok: false, error: cntRes.error };
      for (let i: u32 = 0; i < cntRes.val; i++) {
        const form = sr.readByte();
        if (form !== 0x60) {
          return { ok: false, error: "invalid function type form" };
        }
        const pCnt = sr.readVarU32();
        if (!pCnt.ok) return { ok: false, error: pCnt.error };
        let params: u8[] = [];
        for (let j: u32 = 0; j < pCnt.val; j++) {
          const vt = sr.readByte();
          if (vt < 0 || !isValType(vt as u8)) {
            return { ok: false, error: "invalid parameter value type" };
          }
          params.push(vt as u8);
        }
        const rCnt = sr.readVarU32();
        if (!rCnt.ok) return { ok: false, error: rCnt.error };
        let results: u8[] = [];
        for (let j: u32 = 0; j < rCnt.val; j++) {
          const vt = sr.readByte();
          if (vt < 0 || !isValType(vt as u8)) {
            return { ok: false, error: "invalid result value type" };
          }
          results.push(vt as u8);
        }
        types.push({ params, results });
      }
    } else if (secId === 2) {
      // Import section.
      const cntRes = sr.readVarU32();
      if (!cntRes.ok) return { ok: false, error: cntRes.error };
      for (let i: u32 = 0; i < cntRes.val; i++) {
        const modName = sr.readName();
        if (!modName.ok) return { ok: false, error: modName.error };
        const fieldName = sr.readName();
        if (!fieldName.ok) return { ok: false, error: fieldName.error };
        const kind = sr.readByte();
        if (kind < 0 || kind > 3) {
          return { ok: false, error: "malformed import kind" };
        }
        let imp: WasmImport = {
          module: modName.val,
          name: fieldName.val,
          kind: kind as u8,
          typeIdx: 0,
          tableLimits: { min: 0, hasMax: false, max: 0 },
          memLimits: { min: 0, hasMax: false, max: 0 },
          globalValType: VAL_I32,
          globalMutable: false,
        };
        if (kind === (KIND_FUNC as i32)) {
          const ti = sr.readVarU32();
          if (!ti.ok) return { ok: false, error: ti.error };
          if ((ti.val as usize) >= types.length) {
            return { ok: false, error: "unknown type in function import" };
          }
          imp.typeIdx = ti.val;
          numImportedFuncs += 1;
          allFuncTypeIndices.push(ti.val);
        } else if (kind === (KIND_TABLE as i32)) {
          const elemType = sr.readByte();
          if (elemType !== 0x70) {
            return { ok: false, error: "invalid table element type" };
          }
          const lim = readLimits(
            sr,
            WASM_MAX_TABLE_ELEMENTS,
            "table",
            "elements",
          );
          if (!lim.ok) return { ok: false, error: lim.error };
          imp.tableLimits = lim.limits;
          numImportedTables += 1;
          if (numImportedTables > 1) {
            return { ok: false, error: "multiple tables are not supported" };
          }
        } else if (kind === (KIND_MEM as i32)) {
          const lim = readLimits(sr, WASM_MAX_PAGES, "memory", "pages");
          if (!lim.ok) return { ok: false, error: lim.error };
          imp.memLimits = lim.limits;
          numImportedMems += 1;
          if (numImportedMems > 1) {
            return { ok: false, error: "multiple memories are not supported" };
          }
        } else {
          const vt = sr.readByte();
          if (vt < 0 || !isValType(vt as u8)) {
            return { ok: false, error: "invalid global import value type" };
          }
          const mut = sr.readByte();
          if (mut !== 0 && mut !== 1) {
            return { ok: false, error: "invalid global mutability" };
          }
          imp.globalValType = vt as u8;
          imp.globalMutable = mut === 1;
          numImportedGlobals += 1;
          importedGlobals.push(imp.clone());
          allGlobals.push({ valType: vt as u8, mutable: mut === 1 });
        }
        imports.push(imp);
      }
    } else if (secId === 3) {
      // Function section.
      const cntRes = sr.readVarU32();
      if (!cntRes.ok) return { ok: false, error: cntRes.error };
      for (let i: u32 = 0; i < cntRes.val; i++) {
        const ti = sr.readVarU32();
        if (!ti.ok) return { ok: false, error: ti.error };
        if ((ti.val as usize) >= types.length) {
          return { ok: false, error: "unknown type in function section" };
        }
        funcTypeIndices.push(ti.val);
        allFuncTypeIndices.push(ti.val);
      }
    } else if (secId === 4) {
      // Table section.
      const cntRes = sr.readVarU32();
      if (!cntRes.ok) return { ok: false, error: cntRes.error };
      for (let i: u32 = 0; i < cntRes.val; i++) {
        const elemType = sr.readByte();
        if (elemType !== 0x70) {
          return { ok: false, error: "invalid table element type" };
        }
        const lim = readLimits(
          sr,
          WASM_MAX_TABLE_ELEMENTS,
          "table",
          "elements",
        );
        if (!lim.ok) return { ok: false, error: lim.error };
        tables.push(lim.limits);
      }
      if (numImportedTables + (tables.length as u32) > 1) {
        return { ok: false, error: "multiple tables are not supported" };
      }
    } else if (secId === 5) {
      // Memory section.
      const cntRes = sr.readVarU32();
      if (!cntRes.ok) return { ok: false, error: cntRes.error };
      for (let i: u32 = 0; i < cntRes.val; i++) {
        const lim = readLimits(sr, WASM_MAX_PAGES, "memory", "pages");
        if (!lim.ok) return { ok: false, error: lim.error };
        memories.push(lim.limits);
      }
      if (numImportedMems + (memories.length as u32) > 1) {
        return { ok: false, error: "multiple memories are not supported" };
      }
    } else if (secId === 6) {
      // Global section.
      const cntRes = sr.readVarU32();
      if (!cntRes.ok) return { ok: false, error: cntRes.error };
      for (let i: u32 = 0; i < cntRes.val; i++) {
        const vt = sr.readByte();
        if (vt < 0 || !isValType(vt as u8)) {
          return { ok: false, error: "invalid global value type" };
        }
        const mut = sr.readByte();
        if (mut !== 0 && mut !== 1) {
          return { ok: false, error: "invalid global mutability" };
        }
        const initRes = readInitExpr(sr, vt as u8, importedGlobals);
        if (!initRes.ok) return { ok: false, error: initRes.error };
        globals.push({
          valType: vt as u8,
          mutable: mut === 1,
          init: initRes.expr,
        });
        allGlobals.push({ valType: vt as u8, mutable: mut === 1 });
      }
    } else if (secId === 7) {
      // Export section.
      const cntRes = sr.readVarU32();
      if (!cntRes.ok) return { ok: false, error: cntRes.error };
      let seenNames = new Set<string>();
      const totalFuncs = numImportedFuncs + (funcTypeIndices.length as u32);
      const totalTables = numImportedTables + (tables.length as u32);
      const totalMems = numImportedMems + (memories.length as u32);
      const totalGlobals = numImportedGlobals + (globals.length as u32);
      for (let i: u32 = 0; i < cntRes.val; i++) {
        const nameRes = sr.readName();
        if (!nameRes.ok) return { ok: false, error: nameRes.error };
        if (seenNames.has(nameRes.val)) {
          return { ok: false, error: "duplicate export name" };
        }
        seenNames.add(nameRes.val);
        const kind = sr.readByte();
        if (kind < 0 || kind > 3) {
          return { ok: false, error: "malformed export kind" };
        }
        const idxRes = sr.readVarU32();
        if (!idxRes.ok) return { ok: false, error: idxRes.error };
        const idx = idxRes.val;
        if (kind === (KIND_FUNC as i32) && idx >= totalFuncs) {
          return { ok: false, error: "unknown function in export" };
        }
        if (kind === (KIND_TABLE as i32) && idx >= totalTables) {
          return { ok: false, error: "unknown table in export" };
        }
        if (kind === (KIND_MEM as i32) && idx >= totalMems) {
          return { ok: false, error: "unknown memory in export" };
        }
        if (kind === (KIND_GLOBAL as i32) && idx >= totalGlobals) {
          return { ok: false, error: "unknown global in export" };
        }
        exports.push({ name: nameRes.val, kind: kind as u8, index: idx });
      }
    } else if (secId === 8) {
      // Start section.
      const idxRes = sr.readVarU32();
      if (!idxRes.ok) return { ok: false, error: idxRes.error };
      const idx = idxRes.val;
      if ((idx as usize) >= allFuncTypeIndices.length) {
        return { ok: false, error: "unknown start function" };
      }
      const st: Ref<WasmFuncType> =
        types[allFuncTypeIndices[idx as usize]! as usize]!;
      if (st.params.length !== 0 || st.results.length !== 0) {
        return { ok: false, error: "start function must have type () -> ()" };
      }
      hasStart = true;
      startFunc = idx;
    } else if (secId === 9) {
      // Element section.
      const cntRes = sr.readVarU32();
      if (!cntRes.ok) return { ok: false, error: cntRes.error };
      const totalTables = numImportedTables + (tables.length as u32);
      const totalFuncs = numImportedFuncs + (funcTypeIndices.length as u32);
      for (let i: u32 = 0; i < cntRes.val; i++) {
        const tIdxRes = sr.readVarU32();
        if (!tIdxRes.ok) return { ok: false, error: tIdxRes.error };
        if (tIdxRes.val !== 0 || totalTables === 0) {
          return { ok: false, error: "unknown table in element segment" };
        }
        const offRes = readInitExpr(sr, VAL_I32, importedGlobals);
        if (!offRes.ok) return { ok: false, error: offRes.error };
        const fCntRes = sr.readVarU32();
        if (!fCntRes.ok) return { ok: false, error: fCntRes.error };
        let fIndices: u32[] = [];
        for (let j: u32 = 0; j < fCntRes.val; j++) {
          const fi = sr.readVarU32();
          if (!fi.ok) return { ok: false, error: fi.error };
          if (fi.val >= totalFuncs) {
            return { ok: false, error: "unknown function in element segment" };
          }
          fIndices.push(fi.val);
        }
        elements.push({
          tableIdx: tIdxRes.val,
          offset: offRes.expr,
          funcIndices: fIndices,
        });
      }
    } else if (secId === 10) {
      // Code section.
      const cntRes = sr.readVarU32();
      if (!cntRes.ok) return { ok: false, error: cntRes.error };
      if ((cntRes.val as usize) !== funcTypeIndices.length) {
        return {
          ok: false,
          error: "function and code section have inconsistent lengths",
        };
      }
      const hasMem = numImportedMems + (memories.length as u32) > 0;
      const hasTable = numImportedTables + (tables.length as u32) > 0;
      for (let i: u32 = 0; i < cntRes.val; i++) {
        const bodySizeRes = sr.readVarU32();
        if (!bodySizeRes.ok) return { ok: false, error: bodySizeRes.error };
        const bodySize = bodySizeRes.val as usize;
        if (sr.remaining() < bodySize) {
          return { ok: false, error: "unexpected end of code body" };
        }
        const bodyEnd = sr.pos + bodySize;
        const bodySlice = sr.bytes.slice(sr.pos as i64, bodyEnd as i64);
        let br = new ByteReader(bodySlice, 0, bodySize);
        const bodyRes = decodeAndValidateBody(
          br,
          funcTypeIndices[i as usize]!,
          types,
          allFuncTypeIndices,
          allGlobals,
          hasMem,
          hasTable,
        );
        if (!bodyRes.ok) return { ok: false, error: bodyRes.error };
        bodies.push(bodyRes.body);
        sr.pos = bodyEnd;
      }
    } else if (secId === 11) {
      // Data section.
      const cntRes = sr.readVarU32();
      if (!cntRes.ok) return { ok: false, error: cntRes.error };
      const totalMems = numImportedMems + (memories.length as u32);
      for (let i: u32 = 0; i < cntRes.val; i++) {
        const mIdxRes = sr.readVarU32();
        if (!mIdxRes.ok) return { ok: false, error: mIdxRes.error };
        if (mIdxRes.val !== 0 || totalMems === 0) {
          return { ok: false, error: "unknown memory in data segment" };
        }
        const offRes = readInitExpr(sr, VAL_I32, importedGlobals);
        if (!offRes.ok) return { ok: false, error: offRes.error };
        const dLenRes = sr.readVarU32();
        if (!dLenRes.ok) return { ok: false, error: dLenRes.error };
        const dLen = dLenRes.val as usize;
        if (sr.remaining() < dLen) {
          return { ok: false, error: "unexpected end of data segment" };
        }
        const segBytes = sr.bytes.slice(sr.pos as i64, (sr.pos + dLen) as i64);
        sr.pos += dLen;
        dataSegs.push({
          memIdx: mIdxRes.val,
          offset: offRes.expr,
          data: segBytes,
        });
      }
    }

    if (sr.pos !== sr.end) {
      return { ok: false, error: "section size mismatch" };
    }
    r.pos = secEnd;
  }

  if (funcTypeIndices.length !== bodies.length) {
    return {
      ok: false,
      error: "function and code section have inconsistent lengths",
    };
  }

  return {
    ok: true,
    module: {
      types,
      imports,
      numImportedFuncs,
      numImportedTables,
      numImportedMems,
      numImportedGlobals,
      funcTypeIndices,
      tables,
      memories,
      globals,
      exports,
      hasStart,
      startFunc,
      elements,
      bodies,
      dataSegs,
    },
  };
}
