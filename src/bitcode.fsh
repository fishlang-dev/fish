// Pure-Fish LLVM 15+ bitcode writer: bitstream encoder, high-level LLVM module
// builder (opaque pointers, types, constants, globals, functions, instructions,
// debug metadata, string/symbol tables), and LLVM IR text to bitcode converter.
import {
  B_ADD,
  B_AND,
  B_ASHR,
  B_FADD,
  B_FDIV,
  B_FMUL,
  B_FREM,
  B_FSUB,
  B_LSHR,
  B_MUL,
  B_OR,
  B_SDIV,
  B_SHL,
  B_SREM,
  B_SUB,
  B_UDIV,
  B_UREM,
  C_BITCAST,
  C_FPEXT,
  C_FPTOSI,
  C_FPTOUI,
  C_FPTRUNC,
  C_SEXT,
  C_SITOFP,
  C_TRUNC,
  C_UITOFP,
  C_ZEXT,
  F_FALSE,
  F_OEQ,
  F_OGE,
  F_OGT,
  F_OLE,
  F_OLT,
  F_ONE,
  F_ORD,
  F_UEQ,
  F_UGE,
  F_UGT,
  F_ULE,
  F_ULT,
  F_UNE,
  F_UNO,
  type Func,
  I_ALLOCA,
  I_BINARY,
  I_BR,
  I_CALL,
  I_CAST,
  I_CONDBR,
  I_EXTRACT,
  I_FCMP,
  I_FNEG,
  I_GEP,
  I_ICMP,
  I_INSERT,
  I_LOAD,
  I_PHI,
  I_RET,
  I_SELECT,
  I_STORE,
  I_SWITCH,
  I_UNREACHABLE,
  Ir,
  K_ARRAY,
  K_DOUBLE,
  K_FLOAT,
  K_INT,
  K_LABEL,
  K_PTR,
  K_STRUCT,
  K_VOID,
  O_BLOB,
  O_INT,
  O_LOCAL,
  O_SYM,
  O_ZERO,
  P_EQ,
  P_NE,
  P_SGE,
  P_SGT,
  P_SLE,
  P_SLT,
  P_UGE,
  P_UGT,
  P_ULE,
  P_ULT,
  T_VOID,
} from "./irread.fsh";

// ---- Bitstream constants ----

export const BC_MAGIC_0: u8 = 0x42; // 'B'
export const BC_MAGIC_1: u8 = 0x43; // 'C'
export const BC_MAGIC_2: u8 = 0xc0;
export const BC_MAGIC_3: u8 = 0xde;

export const ABBREV_END_BLOCK: i64 = 0;
export const ABBREV_ENTER_SUBBLOCK: i64 = 1;
export const ABBREV_DEFINE_ABBREV: i64 = 2;
export const ABBREV_UNABBREV_RECORD: i64 = 3;

export const ABBREV_OP_LITERAL: i64 = 0;
export const ABBREV_OP_FIXED: i64 = 1;
export const ABBREV_OP_VBR: i64 = 2;
export const ABBREV_OP_ARRAY: i64 = 3;
export const ABBREV_OP_CHAR6: i64 = 4;
export const ABBREV_OP_BLOB: i64 = 5;

// ---- LLVM Block IDs ----

export const BLOCK_INFO_ID: i64 = 0;
export const MODULE_BLOCK_ID: i64 = 8;
export const CONSTANTS_BLOCK_ID: i64 = 11;
export const FUNCTION_BLOCK_ID: i64 = 12;
export const IDENTIFICATION_BLOCK_ID: i64 = 13;
export const VALUE_SYMTAB_BLOCK_ID: i64 = 14;
export const METADATA_BLOCK_ID: i64 = 15;
export const METADATA_ATTACHMENT_ID: i64 = 16;
export const TYPE_BLOCK_ID_NEW: i64 = 17;
export const METADATA_KIND_BLOCK_ID: i64 = 22;
export const STRTAB_BLOCK_ID: i64 = 23;
export const SYMTAB_BLOCK_ID: i64 = 25;

// ---- Identification Block Codes ----

export const IDENTIFICATION_CODE_STRING: i64 = 1;
export const IDENTIFICATION_CODE_EPOCH: i64 = 2;

// ---- Module Block Codes ----

export const MODULE_CODE_VERSION: i64 = 1;
export const MODULE_CODE_TRIPLE: i64 = 2;
export const MODULE_CODE_DATALAYOUT: i64 = 3;
export const MODULE_CODE_GLOBALVAR: i64 = 7;
export const MODULE_CODE_FUNCTION: i64 = 8;
export const MODULE_CODE_SOURCE_FILENAME: i64 = 16;

// ---- Type Block Codes ----

export const TYPE_CODE_NUMENTRY: i64 = 1;
export const TYPE_CODE_VOID: i64 = 2;
export const TYPE_CODE_FLOAT: i64 = 3;
export const TYPE_CODE_DOUBLE: i64 = 4;
export const TYPE_CODE_LABEL: i64 = 5;
export const TYPE_CODE_OPAQUE: i64 = 6;
export const TYPE_CODE_INTEGER: i64 = 7;
export const TYPE_CODE_ARRAY: i64 = 11;
export const TYPE_CODE_METADATA: i64 = 16;
export const TYPE_CODE_STRUCT_ANON: i64 = 18;
export const TYPE_CODE_STRUCT_NAME: i64 = 19;
export const TYPE_CODE_STRUCT_NAMED: i64 = 20;
export const TYPE_CODE_FUNCTION: i64 = 21;
export const TYPE_CODE_OPAQUE_POINTER: i64 = 25;

// ---- Constants Block Codes ----

export const CST_CODE_SETTYPE: i64 = 1;
export const CST_CODE_NULL: i64 = 2;
export const CST_CODE_UNDEF: i64 = 3;
export const CST_CODE_INTEGER: i64 = 4;
export const CST_CODE_FLOAT: i64 = 6;
export const CST_CODE_AGGREGATE: i64 = 7;
export const CST_CODE_STRING: i64 = 8;
export const CST_CODE_CSTRING: i64 = 9;
export const CST_CODE_DATA: i64 = 22;
export const CST_CODE_POISON: i64 = 25;

// ---- Function Block Codes ----

export const FUNC_CODE_DECLAREBLOCKS: i64 = 1;
export const FUNC_CODE_INST_BINOP: i64 = 2;
export const FUNC_CODE_INST_CAST: i64 = 3;
export const FUNC_CODE_INST_RET: i64 = 10;
export const FUNC_CODE_INST_BR: i64 = 11;
export const FUNC_CODE_INST_SWITCH: i64 = 12;
export const FUNC_CODE_INST_UNREACHABLE: i64 = 15;
export const FUNC_CODE_INST_PHI: i64 = 16;
export const FUNC_CODE_INST_ALLOCA: i64 = 19;
export const FUNC_CODE_INST_LOAD: i64 = 20;
export const FUNC_CODE_INST_EXTRACTVAL: i64 = 26;
export const FUNC_CODE_INST_INSERTVAL: i64 = 27;
export const FUNC_CODE_INST_CMP2: i64 = 28;
export const FUNC_CODE_INST_VSELECT: i64 = 29;
export const FUNC_CODE_DEBUG_LOC_AGAIN: i64 = 33;
export const FUNC_CODE_INST_CALL: i64 = 34;
export const FUNC_CODE_DEBUG_LOC: i64 = 35;
export const FUNC_CODE_INST_GEP: i64 = 43;
export const FUNC_CODE_INST_STORE: i64 = 44;
export const FUNC_CODE_INST_UNOP: i64 = 56;

// ---- Value Symtab Codes ----

export const VST_CODE_ENTRY: i64 = 1;
export const VST_CODE_BBENTRY: i64 = 2;

// ---- Metadata Codes ----

export const METADATA_STRING_OLD: i64 = 1;
export const METADATA_VALUE: i64 = 2;
export const METADATA_NODE: i64 = 3;
export const METADATA_NAME: i64 = 4;
export const METADATA_KIND: i64 = 6;
export const METADATA_NAMED_NODE: i64 = 10;
export const METADATA_ATTACHMENT: i64 = 11;
export const METADATA_FILE: i64 = 16;
export const METADATA_SUBROUTINE_TYPE: i64 = 19;
export const METADATA_COMPILE_UNIT: i64 = 20;
export const METADATA_SUBPROGRAM: i64 = 21;

// ---- String & Symbol Table Codes ----

export const STRTAB_BLOB: i64 = 1;
export const SYMTAB_BLOB: i64 = 1;

// ---- LLVM Binary Opcodes ----

export const BINOP_ADD: i64 = 0;
export const BINOP_SUB: i64 = 1;
export const BINOP_MUL: i64 = 2;
export const BINOP_UDIV: i64 = 3;
export const BINOP_SDIV: i64 = 4;
export const BINOP_UREM: i64 = 5;
export const BINOP_SREM: i64 = 6;
export const BINOP_SHL: i64 = 7;
export const BINOP_LSHR: i64 = 8;
export const BINOP_ASHR: i64 = 9;
export const BINOP_AND: i64 = 10;
export const BINOP_OR: i64 = 11;
export const BINOP_XOR: i64 = 12;

export const UNOP_FNEG: i64 = 0;

// ---- LLVM Cast Opcodes ----

export const CAST_TRUNC: i64 = 0;
export const CAST_ZEXT: i64 = 1;
export const CAST_SEXT: i64 = 2;
export const CAST_FPTOUI: i64 = 3;
export const CAST_FPTOSI: i64 = 4;
export const CAST_UITOFP: i64 = 5;
export const CAST_SITOFP: i64 = 6;
export const CAST_FPTRUNC: i64 = 7;
export const CAST_FPEXT: i64 = 8;
export const CAST_PTRTOINT: i64 = 9;
export const CAST_INTTOPTR: i64 = 10;
export const CAST_BITCAST: i64 = 11;
export const CAST_ADDRSPACECAST: i64 = 12;

// ---- LLVM Comparison Predicates ----

export const FCMP_FALSE: i64 = 0;
export const FCMP_OEQ: i64 = 1;
export const FCMP_OGT: i64 = 2;
export const FCMP_OGE: i64 = 3;
export const FCMP_OLT: i64 = 4;
export const FCMP_OLE: i64 = 5;
export const FCMP_ONE: i64 = 6;
export const FCMP_ORD: i64 = 7;
export const FCMP_UNO: i64 = 8;
export const FCMP_UEQ: i64 = 9;
export const FCMP_UGT: i64 = 10;
export const FCMP_UGE: i64 = 11;
export const FCMP_ULT: i64 = 12;
export const FCMP_ULE: i64 = 13;
export const FCMP_UNE: i64 = 14;
export const FCMP_TRUE: i64 = 15;

export const ICMP_EQ: i64 = 32;
export const ICMP_NE: i64 = 33;
export const ICMP_UGT: i64 = 34;
export const ICMP_UGE: i64 = 35;
export const ICMP_ULT: i64 = 36;
export const ICMP_ULE: i64 = 37;
export const ICMP_SGT: i64 = 38;
export const ICMP_SGE: i64 = 39;
export const ICMP_SLT: i64 = 40;
export const ICMP_SLE: i64 = 41;

// ---- LLVM Linkages ----

export const LINKAGE_EXTERNAL: i64 = 0;
export const LINKAGE_WEAK_ANY: i64 = 1;
export const LINKAGE_APPENDING: i64 = 2;
export const LINKAGE_INTERNAL: i64 = 3;
export const LINKAGE_LINKONCE_ANY: i64 = 4;
export const LINKAGE_COMMON: i64 = 8;
export const LINKAGE_PRIVATE: i64 = 9;
export const LINKAGE_WEAK_ODR: i64 = 10;
export const LINKAGE_LINKONCE_ODR: i64 = 11;

// ---- Abbreviation Operands ----

export type AbbrevOp = {
  kind: i64;
  value: u64;
};

export function abbrevLit(value: u64): AbbrevOp {
  return { kind: ABBREV_OP_LITERAL, value };
}

export function abbrevFixed(width: i64): AbbrevOp {
  return { kind: ABBREV_OP_FIXED, value: width as u64 };
}

export function abbrevVbr(width: i64): AbbrevOp {
  return { kind: ABBREV_OP_VBR, value: width as u64 };
}

export function abbrevArray(): AbbrevOp {
  return { kind: ABBREV_OP_ARRAY, value: 0 };
}

export function abbrevChar6(): AbbrevOp {
  return { kind: ABBREV_OP_CHAR6, value: 0 };
}

export function abbrevBlob(): AbbrevOp {
  return { kind: ABBREV_OP_BLOB, value: 0 };
}

// ---- Low-level Bitstream Writer ----

type BlockFrame = {
  prevAbbrevWidth: i64;
  lenByteOffset: usize;
};

// Encodes signed integers for LLVM CST_CODE_INTEGER and PHI relative value IDs:
// non-negative v -> (v << 1), negative v -> ((-v) << 1) | 1.
export function encodeSignedVbr(val: i64): u64 {
  if (val >= 0) return (val as u64) << 1;
  const mag: u64 = (0 as u64).wrappingSub(val as u64);
  return (mag << 1) | 1;
}

// Encodes an ASCII byte into LLVM's 6-bit char6 alphabet (a-z, A-Z, 0-9, '.', '_').
// Returns -1 if the byte is outside the char6 alphabet.
export function encodeChar6(ch: i64): i64 {
  if (ch >= 97 && ch <= 122) return ch - 97;
  if (ch >= 65 && ch <= 90) return ch - 65 + 26;
  if (ch >= 48 && ch <= 57) return ch - 48 + 52;
  if (ch === 46) return 62;
  if (ch === 95) return 63;
  return -1;
}

// Encodes a power-of-two byte alignment as LLVM bitcode's log2(align) + 1 (0 for align 0).
export function encodeAlign(align: i64): u64 {
  if (align <= 0) return 0;
  let a = align;
  let p: u64 = 1;
  while (a > 1) {
    a = a >> 1;
    p = p + 1;
  }
  return p;
}

// Converts an IEEE 754 f64 value to its raw 64-bit unsigned integer bit pattern.
export function f64ToBits(val: f64): u64 {
  let view = new DataView(new ArrayBuffer(8));
  view.setFloat64(0, val, true);
  const lo = view.getUint32(0, true) as u64;
  const hi = view.getUint32(4, true) as u64;
  return lo | (hi << 32);
}

// Converts an IEEE 754 f32 value to its raw 32-bit unsigned integer bit pattern.
export function f32ToBits(val: f32): u64 {
  let view = new DataView(new ArrayBuffer(4));
  view.setFloat32(0, val as number, true);
  return view.getUint32(0, true) as u64;
}

export class BitWriter {
  bytes: u8[] = [];
  curByte: u64 = 0;
  curBits: i64 = 0;
  abbrevWidth: i64 = 2;
  blockStack: BlockFrame[] = [];

  // Writes the 4-byte LLVM bitcode magic header: 'B', 'C', 0xc0, 0xde.
  writeMagic(this: Mut<this>): void {
    this.bytes.push(BC_MAGIC_0);
    this.bytes.push(BC_MAGIC_1);
    this.bytes.push(BC_MAGIC_2);
    this.bytes.push(BC_MAGIC_3);
  }

  // Writes the lowest `width` bits of `val` in LSB-first order.
  writeBits(this: Mut<this>, val: u64, width: i64): void {
    let v = val;
    let remaining = width;
    while (remaining > 0) {
      const space = 8 - this.curBits;
      const take = remaining < space ? remaining : space;
      const mask: u64 = take === 64 ? 0xffffffffffffffff : ((1 as u64) << (take as u64)) - 1;
      this.curByte = this.curByte | ((v & mask) << (this.curBits as u64));
      this.curBits = this.curBits + take;
      v = v >> (take as u64);
      remaining = remaining - take;
      if (this.curBits === 8) {
        this.bytes.push((this.curByte & 0xff) as u8);
        this.curByte = 0;
        this.curBits = 0;
      }
    }
  }

  // Writes an unsigned integer using variable bit-rate (VBR-N) encoding.
  writeVbr(this: Mut<this>, val: u64, width: i64): void {
    const dataBits = width - 1;
    const threshold: u64 = (1 as u64) << (dataBits as u64);
    const mask: u64 = threshold - 1;
    let v = val;
    while (v >= threshold) {
      this.writeBits((v & mask) | threshold, width);
      v = v >> (dataBits as u64);
    }
    this.writeBits(v, width);
  }

  // Writes an unsigned integer in VBR6 encoding.
  writeVbr6(this: Mut<this>, val: u64): void {
    this.writeVbr(val, 6);
  }

  // Writes a single char6-encoded character.
  writeChar6(this: Mut<this>, ch: i64): void {
    const code = encodeChar6(ch);
    this.writeBits((code < 0 ? 63 : code) as u64, 6);
  }

  // Pads with zero bits to the next 32-bit word boundary.
  align32(this: Mut<this>): void {
    if (this.curBits > 0) {
      this.bytes.push((this.curByte & 0xff) as u8);
      this.curByte = 0;
      this.curBits = 0;
    }
    while ((this.bytes.length & 3) !== 0) {
      this.bytes.push(0);
    }
  }

  // Current bit position from the start of the stream.
  bitOffset(): i64 {
    return (this.bytes.length as i64) * 8 + this.curBits;
  }

  // Enters a subblock, reserving a 32-bit length word that `endBlock` backpatches.
  enterSubblock(this: Mut<this>, blockId: i64, newAbbrevWidth: i64): void {
    this.writeBits(ABBREV_ENTER_SUBBLOCK as u64, this.abbrevWidth);
    this.writeVbr(blockId as u64, 8);
    this.writeVbr(newAbbrevWidth as u64, 4);
    this.align32();
    const lenByteOffset = this.bytes.length;
    // Reserve 32-bit word count placeholder.
    this.bytes.push(0);
    this.bytes.push(0);
    this.bytes.push(0);
    this.bytes.push(0);
    this.blockStack.push({
      prevAbbrevWidth: this.abbrevWidth,
      lenByteOffset,
    });
    this.abbrevWidth = newAbbrevWidth;
  }

  // Closes the current subblock, aligns to 32 bits, and backpatches its 32-bit word count.
  endBlock(this: Mut<this>): void {
    this.writeBits(ABBREV_END_BLOCK as u64, this.abbrevWidth);
    this.align32();
    const frame = this.blockStack.pop()!;
    const bodyBytes = (this.bytes.length as i64) - (frame.lenByteOffset as i64) - 4;
    const words: u64 = (bodyBytes / 4) as u64;
    const off = frame.lenByteOffset;
    this.bytes[off] = (words & 0xff) as u8;
    this.bytes[off + 1] = ((words >> 8) & 0xff) as u8;
    this.bytes[off + 2] = ((words >> 16) & 0xff) as u8;
    this.bytes[off + 3] = ((words >> 24) & 0xff) as u8;
    this.abbrevWidth = frame.prevAbbrevWidth;
  }

  // Defines an abbreviation in the current block.
  defineAbbrev(this: Mut<this>, ops: Ref<AbbrevOp[]>): void {
    this.writeBits(ABBREV_DEFINE_ABBREV as u64, this.abbrevWidth);
    this.writeVbr(ops.length as u64, 5);
    for (let i: usize = 0; i < ops.length; i++) {
      const kind = ops[i]!.kind;
      const val = ops[i]!.value;
      if (kind === ABBREV_OP_LITERAL) {
        this.writeBits(1, 1);
        this.writeVbr(val, 8);
      } else {
        this.writeBits(0, 1);
        this.writeBits(kind as u64, 3);
        if (kind === ABBREV_OP_FIXED || kind === ABBREV_OP_VBR) {
          this.writeVbr(val, 5);
        }
      }
    }
  }

  // Emits an UNABBREV_RECORD with code and VBR6 operands.
  emitRecord(this: Mut<this>, code: i64, ops: Ref<u64[]>): void {
    this.writeBits(ABBREV_UNABBREV_RECORD as u64, this.abbrevWidth);
    this.writeVbr6(code as u64);
    this.writeVbr6(ops.length as u64);
    for (let i: usize = 0; i < ops.length; i++) {
      this.writeVbr6(ops[i]!);
    }
  }

  // Emits an abbreviated record whose sole non-literal operand is a Blob.
  emitBlobRecord(this: Mut<this>, abbrevId: i64, data: Ref<u8[]>): void {
    this.writeBits(abbrevId as u64, this.abbrevWidth);
    this.writeVbr6(data.length as u64);
    this.align32();
    for (let i: usize = 0; i < data.length; i++) {
      this.bytes.push(data[i]!);
    }
    this.align32();
  }

  // Flushes any partial byte and returns the encoded byte array.
  finish(this: Mut<this>): u8[] {
    if (this.curBits > 0) {
      this.bytes.push((this.curByte & 0xff) as u8);
      this.curByte = 0;
      this.curBits = 0;
    }
    return this.bytes.slice();
  }
}

// ---- Internal Data Structures for BitcodeModuleBuilder ----

const TY_VOID: i64 = 0;
const TY_FLOAT: i64 = 1;
const TY_DOUBLE: i64 = 2;
const TY_LABEL: i64 = 3;
const TY_METADATA: i64 = 4;
const TY_INT: i64 = 5;
const TY_PTR: i64 = 6;
const TY_ARRAY: i64 = 7;
const TY_STRUCT_ANON: i64 = 8;
const TY_STRUCT_NAMED: i64 = 9;
const TY_FUNCTION: i64 = 10;

type BcType = {
  kind: i64;
  bitsOrCount: i64;
  elemType: i64;
  packed: boolean;
  isVarArg: boolean;
  name: string;
  fields: i64[];
};

const CK_NULL: i64 = 0;
const CK_UNDEF: i64 = 1;
const CK_POISON: i64 = 2;
const CK_INT: i64 = 3;
const CK_FLOAT: i64 = 4;
const CK_STRING: i64 = 5;
const CK_CSTRING: i64 = 6;
const CK_AGGREGATE: i64 = 7;
const CK_DATA: i64 = 8;

type BcConst = {
  kind: i64;
  typeId: i64;
  intVal: i64;
  bitsVal: u64;
  bytes: u8[];
  elems: i64[];
  dataVals: u64[];
};

type BcGlobal = {
  name: string;
  strtabOff: i64;
  strtabLen: i64;
  valueType: i64;
  isConst: boolean;
  initConstIndex: i64; // -1 if extern / no init, else index into moduleConsts
  linkage: i64;
  align: i64;
  unnamedAddr: i64;
};

type BcInst = {
  op: i64;
  typeId: i64;
  hasResult: boolean;
  resultLocalId: i64;
  aux: i64;
  aux2: i64;
  operands: i64[];
  extra: i64[];
  dbgLine: i64;
  dbgCol: i64;
  dbgScope: i64; // 0-based metadata ID, -1 if none
};

const OP_BINOP: i64 = 1;
const OP_UNOP: i64 = 2;
const OP_CAST: i64 = 3;
const OP_CMP2: i64 = 4;
const OP_ALLOCA: i64 = 5;
const OP_LOAD: i64 = 6;
const OP_STORE: i64 = 7;
const OP_GEP: i64 = 8;
const OP_EXTRACTVAL: i64 = 9;
const OP_INSERTVAL: i64 = 10;
const OP_SELECT: i64 = 11;
const OP_PHI: i64 = 12;
const OP_CALL: i64 = 13;
const OP_BR: i64 = 14;
const OP_CONDBR: i64 = 15;
const OP_SWITCH: i64 = 16;
const OP_RET: i64 = 17;
const OP_RET_VOID: i64 = 18;
const OP_UNREACHABLE: i64 = 19;

type BcBlock = {
  name: string;
  insts: BcInst[];
};

// Local value references inside a BitcodeFunctionBuilder are encoded with tagged IDs:
//   tag >= 0:           module-level value ID (globals, functions, module constants)
//   -1 - idx:           function parameter idx (0..)
//   -1000000 - idx:     function-local constant idx (0..)
//   -2000000 - idx:     function-local instruction result idx (0..)
const TAG_PARAM_BASE: i64 = -1;
const TAG_CONST_BASE: i64 = -1000000;
const TAG_INST_BASE: i64 = -2000000;

export class BitcodeFunctionBuilder {
  name: string;
  strtabOff: i64 = 0;
  strtabLen: i64 = 0;
  fnTypeId: i64;
  retTypeId: i64;
  paramCount: i64;
  isProto: boolean;
  linkage: i64;
  valueId: i64; // module-level value ID of this function
  i32TypeId: i64;
  blocks: BcBlock[] = [];
  currentBlock: i64 = -1;
  localConsts: BcConst[] = [];
  nextLocalInstId: i64 = 0;
  i32OneConstIdx: i64 = -1;
  dbgSubprogramId: i64 = -1;
  curDbgLine: i64 = 0;
  curDbgCol: i64 = 0;
  curDbgScope: i64 = -1;

  constructor(
    name: string,
    fnTypeId: i64,
    retTypeId: i64,
    paramCount: i64,
    isProto: boolean,
    linkage: i64,
    valueId: i64,
    i32TypeId: i64,
  ) {
    this.name = name;
    this.fnTypeId = fnTypeId;
    this.retTypeId = retTypeId;
    this.paramCount = paramCount;
    this.isProto = isProto;
    this.linkage = linkage;
    this.valueId = valueId;
    this.i32TypeId = i32TypeId;
  }

  // Returns the value handle for parameter `index` (0-based).
  param(index: i64): i64 {
    return TAG_PARAM_BASE - index;
  }

  // Creates a new basic block and returns its 0-based block index.
  newBlock(this: Mut<this>, name: string = ""): i64 {
    const id = this.blocks.length as i64;
    this.blocks.push({ name, insts: [] });
    if (this.currentBlock < 0) this.currentBlock = id;
    return id;
  }

  // Moves the insertion point to `blockId`.
  positionAt(this: Mut<this>, blockId: i64): void {
    this.currentBlock = blockId;
  }

  // Sets the active debug location attached to subsequent instructions.
  setDebugLoc(this: Mut<this>, line: i64, col: i64, scopeMdId: i64): void {
    this.curDbgLine = line;
    this.curDbgCol = col;
    this.curDbgScope = scopeMdId;
  }

  // Clears the active debug location for subsequent instructions.
  clearDebugLoc(this: Mut<this>): void {
    this.curDbgLine = 0;
    this.curDbgCol = 0;
    this.curDbgScope = -1;
  }

  // ---- Function-local constants ----

  constInt(this: Mut<this>, typeId: i64, val: i64): i64 {
    for (let i: usize = 0; i < this.localConsts.length; i++) {
      if (
        this.localConsts[i]!.kind === CK_INT &&
        this.localConsts[i]!.typeId === typeId &&
        this.localConsts[i]!.intVal === val
      ) {
        return TAG_CONST_BASE - (i as i64);
      }
    }
    const idx = this.localConsts.length as i64;
    this.localConsts.push({
      kind: CK_INT,
      typeId,
      intVal: val,
      bitsVal: 0,
      bytes: [],
      elems: [],
      dataVals: [],
    });
    return TAG_CONST_BASE - idx;
  }

  constFloatBits(this: Mut<this>, typeId: i64, bits: u64): i64 {
    for (let i: usize = 0; i < this.localConsts.length; i++) {
      if (
        this.localConsts[i]!.kind === CK_FLOAT &&
        this.localConsts[i]!.typeId === typeId &&
        this.localConsts[i]!.bitsVal === bits
      ) {
        return TAG_CONST_BASE - (i as i64);
      }
    }
    const idx = this.localConsts.length as i64;
    this.localConsts.push({
      kind: CK_FLOAT,
      typeId,
      intVal: 0,
      bitsVal: bits,
      bytes: [],
      elems: [],
      dataVals: [],
    });
    return TAG_CONST_BASE - idx;
  }

  constDouble(this: Mut<this>, doubleTypeId: i64, val: f64): i64 {
    return this.constFloatBits(doubleTypeId, f64ToBits(val));
  }

  constFloat(this: Mut<this>, floatTypeId: i64, val: f32): i64 {
    return this.constFloatBits(floatTypeId, f32ToBits(val));
  }

  constNull(this: Mut<this>, typeId: i64): i64 {
    for (let i: usize = 0; i < this.localConsts.length; i++) {
      if (
        this.localConsts[i]!.kind === CK_NULL &&
        this.localConsts[i]!.typeId === typeId
      ) {
        return TAG_CONST_BASE - (i as i64);
      }
    }
    const idx = this.localConsts.length as i64;
    this.localConsts.push({
      kind: CK_NULL,
      typeId,
      intVal: 0,
      bitsVal: 0,
      bytes: [],
      elems: [],
      dataVals: [],
    });
    return TAG_CONST_BASE - idx;
  }

  constUndef(this: Mut<this>, typeId: i64): i64 {
    for (let i: usize = 0; i < this.localConsts.length; i++) {
      if (
        this.localConsts[i]!.kind === CK_UNDEF &&
        this.localConsts[i]!.typeId === typeId
      ) {
        return TAG_CONST_BASE - (i as i64);
      }
    }
    const idx = this.localConsts.length as i64;
    this.localConsts.push({
      kind: CK_UNDEF,
      typeId,
      intVal: 0,
      bitsVal: 0,
      bytes: [],
      elems: [],
      dataVals: [],
    });
    return TAG_CONST_BASE - idx;
  }

  constPoison(this: Mut<this>, typeId: i64): i64 {
    for (let i: usize = 0; i < this.localConsts.length; i++) {
      if (
        this.localConsts[i]!.kind === CK_POISON &&
        this.localConsts[i]!.typeId === typeId
      ) {
        return TAG_CONST_BASE - (i as i64);
      }
    }
    const idx = this.localConsts.length as i64;
    this.localConsts.push({
      kind: CK_POISON,
      typeId,
      intVal: 0,
      bitsVal: 0,
      bytes: [],
      elems: [],
      dataVals: [],
    });
    return TAG_CONST_BASE - idx;
  }

  // ---- Instruction Emission ----

  private pushInst(
    this: Mut<this>,
    op: i64,
    typeId: i64,
    hasResult: boolean,
    aux: i64,
    aux2: i64,
    operands: i64[],
    extra: i64[],
  ): i64 {
    if (this.currentBlock < 0) this.newBlock("entry");
    let localId: i64 = -1;
    let handle: i64 = -1;
    if (hasResult) {
      localId = this.nextLocalInstId;
      this.nextLocalInstId = this.nextLocalInstId + 1;
      handle = TAG_INST_BASE - localId;
    }
    this.blocks[this.currentBlock as usize]!.insts.push({
      op,
      typeId,
      hasResult,
      resultLocalId: localId,
      aux,
      aux2,
      operands,
      extra,
      dbgLine: this.curDbgLine,
      dbgCol: this.curDbgCol,
      dbgScope: this.curDbgScope,
    });
    return handle;
  }

  binop(this: Mut<this>, binopCode: i64, typeId: i64, lhs: i64, rhs: i64): i64 {
    return this.pushInst(OP_BINOP, typeId, true, binopCode, 0, [lhs, rhs], []);
  }

  add(this: Mut<this>, typeId: i64, lhs: i64, rhs: i64): i64 {
    return this.binop(BINOP_ADD, typeId, lhs, rhs);
  }

  sub(this: Mut<this>, typeId: i64, lhs: i64, rhs: i64): i64 {
    return this.binop(BINOP_SUB, typeId, lhs, rhs);
  }

  mul(this: Mut<this>, typeId: i64, lhs: i64, rhs: i64): i64 {
    return this.binop(BINOP_MUL, typeId, lhs, rhs);
  }

  sdiv(this: Mut<this>, typeId: i64, lhs: i64, rhs: i64): i64 {
    return this.binop(BINOP_SDIV, typeId, lhs, rhs);
  }

  udiv(this: Mut<this>, typeId: i64, lhs: i64, rhs: i64): i64 {
    return this.binop(BINOP_UDIV, typeId, lhs, rhs);
  }

  srem(this: Mut<this>, typeId: i64, lhs: i64, rhs: i64): i64 {
    return this.binop(BINOP_SREM, typeId, lhs, rhs);
  }

  urem(this: Mut<this>, typeId: i64, lhs: i64, rhs: i64): i64 {
    return this.binop(BINOP_UREM, typeId, lhs, rhs);
  }

  shl(this: Mut<this>, typeId: i64, lhs: i64, rhs: i64): i64 {
    return this.binop(BINOP_SHL, typeId, lhs, rhs);
  }

  lshr(this: Mut<this>, typeId: i64, lhs: i64, rhs: i64): i64 {
    return this.binop(BINOP_LSHR, typeId, lhs, rhs);
  }

  ashr(this: Mut<this>, typeId: i64, lhs: i64, rhs: i64): i64 {
    return this.binop(BINOP_ASHR, typeId, lhs, rhs);
  }

  and(this: Mut<this>, typeId: i64, lhs: i64, rhs: i64): i64 {
    return this.binop(BINOP_AND, typeId, lhs, rhs);
  }

  or(this: Mut<this>, typeId: i64, lhs: i64, rhs: i64): i64 {
    return this.binop(BINOP_OR, typeId, lhs, rhs);
  }

  xor(this: Mut<this>, typeId: i64, lhs: i64, rhs: i64): i64 {
    return this.binop(BINOP_XOR, typeId, lhs, rhs);
  }

  fadd(this: Mut<this>, typeId: i64, lhs: i64, rhs: i64): i64 {
    return this.binop(BINOP_ADD, typeId, lhs, rhs);
  }

  fsub(this: Mut<this>, typeId: i64, lhs: i64, rhs: i64): i64 {
    return this.binop(BINOP_SUB, typeId, lhs, rhs);
  }

  fmul(this: Mut<this>, typeId: i64, lhs: i64, rhs: i64): i64 {
    return this.binop(BINOP_MUL, typeId, lhs, rhs);
  }

  fdiv(this: Mut<this>, typeId: i64, lhs: i64, rhs: i64): i64 {
    return this.binop(BINOP_SDIV, typeId, lhs, rhs);
  }

  frem(this: Mut<this>, typeId: i64, lhs: i64, rhs: i64): i64 {
    return this.binop(BINOP_SREM, typeId, lhs, rhs);
  }

  fneg(this: Mut<this>, typeId: i64, val: i64): i64 {
    return this.pushInst(OP_UNOP, typeId, true, UNOP_FNEG, 0, [val], []);
  }

  icmp(this: Mut<this>, pred: i64, lhs: i64, rhs: i64): i64 {
    return this.pushInst(OP_CMP2, 0, true, pred, 0, [lhs, rhs], []);
  }

  fcmp(this: Mut<this>, pred: i64, lhs: i64, rhs: i64): i64 {
    return this.pushInst(OP_CMP2, 0, true, pred, 0, [lhs, rhs], []);
  }

  cast(this: Mut<this>, castOp: i64, val: i64, destTypeId: i64): i64 {
    return this.pushInst(OP_CAST, destTypeId, true, castOp, 0, [val], []);
  }

  alloca(this: Mut<this>, elemTypeId: i64, align: i64 = 0): i64 {
    if (this.i32OneConstIdx < 0) {
      const h = this.constInt(this.i32TypeId, 1);
      this.i32OneConstIdx = TAG_CONST_BASE - h;
    }
    return this.pushInst(
      OP_ALLOCA,
      elemTypeId,
      true,
      this.i32TypeId,
      align,
      [TAG_CONST_BASE - this.i32OneConstIdx],
      [],
    );
  }

  load(
    this: Mut<this>,
    destTypeId: i64,
    ptrVal: i64,
    align: i64 = 0,
    isVolatile: boolean = false,
  ): i64 {
    return this.pushInst(
      OP_LOAD,
      destTypeId,
      true,
      align,
      isVolatile ? 1 : 0,
      [ptrVal],
      [],
    );
  }

  store(
    this: Mut<this>,
    val: i64,
    ptrVal: i64,
    align: i64 = 0,
    isVolatile: boolean = false,
  ): void {
    this.pushInst(
      OP_STORE,
      0,
      false,
      align,
      isVolatile ? 1 : 0,
      [ptrVal, val],
      [],
    );
  }

  gep(
    this: Mut<this>,
    sourceElemTypeId: i64,
    ptrVal: i64,
    indices: Ref<i64[]>,
    inbounds: boolean = true,
  ): i64 {
    let ops: i64[] = [ptrVal];
    for (let i: usize = 0; i < indices.length; i++) ops.push(indices[i]!);
    return this.pushInst(
      OP_GEP,
      sourceElemTypeId,
      true,
      inbounds ? 1 : 0,
      0,
      ops,
      [],
    );
  }

  extractValue(
    this: Mut<this>,
    aggVal: i64,
    resultTypeId: i64,
    indices: Ref<i64[]>,
  ): i64 {
    return this.pushInst(
      OP_EXTRACTVAL,
      resultTypeId,
      true,
      0,
      0,
      [aggVal],
      indices.slice(),
    );
  }

  insertValue(
    this: Mut<this>,
    aggVal: i64,
    eltVal: i64,
    aggTypeId: i64,
    indices: Ref<i64[]>,
  ): i64 {
    return this.pushInst(
      OP_INSERTVAL,
      aggTypeId,
      true,
      0,
      0,
      [aggVal, eltVal],
      indices.slice(),
    );
  }

  select(
    this: Mut<this>,
    condVal: i64,
    trueVal: i64,
    falseVal: i64,
    typeId: i64,
  ): i64 {
    return this.pushInst(
      OP_SELECT,
      typeId,
      true,
      0,
      0,
      [trueVal, falseVal, condVal],
      [],
    );
  }

  // Creates a PHI node; incoming entries can be added now or patched later via `addPhiIncoming`.
  phi(this: Mut<this>, typeId: i64, values: Ref<i64[]>, blocks: Ref<i64[]>): i64 {
    return this.pushInst(
      OP_PHI,
      typeId,
      true,
      0,
      0,
      values.slice(),
      blocks.slice(),
    );
  }

  // Appends an incoming (value, blockId) edge to a previously created PHI handle.
  addPhiIncoming(
    this: Mut<this>,
    phiHandle: i64,
    val: i64,
    blockId: i64,
  ): void {
    const targetLocal = TAG_INST_BASE - phiHandle;
    for (let bi: usize = 0; bi < this.blocks.length; bi++) {
      const instCount = this.blocks[bi]!.insts.length;
      for (let ii: usize = 0; ii < instCount; ii++) {
        if (
          this.blocks[bi]!.insts[ii]!.op === OP_PHI &&
          this.blocks[bi]!.insts[ii]!.resultLocalId === targetLocal
        ) {
          this.blocks[bi]!.insts[ii]!.operands.push(val);
          this.blocks[bi]!.insts[ii]!.extra.push(blockId);
          return;
        }
      }
    }
  }

  call(
    this: Mut<this>,
    fnTypeId: i64,
    isVoidReturn: boolean,
    calleeVal: i64,
    args: Ref<i64[]>,
  ): i64 {
    let ops: i64[] = [calleeVal];
    for (let i: usize = 0; i < args.length; i++) ops.push(args[i]!);
    return this.pushInst(OP_CALL, fnTypeId, !isVoidReturn, 0, 0, ops, []);
  }

  br(this: Mut<this>, targetBlock: i64): void {
    this.pushInst(OP_BR, 0, false, targetBlock, 0, [], []);
  }

  condBr(
    this: Mut<this>,
    condVal: i64,
    trueBlock: i64,
    falseBlock: i64,
  ): void {
    this.pushInst(OP_CONDBR, 0, false, trueBlock, falseBlock, [condVal], []);
  }

  switchInst(
    this: Mut<this>,
    condTypeId: i64,
    condVal: i64,
    defaultBlock: i64,
    caseConsts: Ref<i64[]>,
    caseBlocks: Ref<i64[]>,
  ): void {
    let ops: i64[] = [condVal];
    for (let i: usize = 0; i < caseConsts.length; i++) ops.push(caseConsts[i]!);
    this.pushInst(
      OP_SWITCH,
      condTypeId,
      false,
      defaultBlock,
      0,
      ops,
      caseBlocks.slice(),
    );
  }

  ret(this: Mut<this>, val: i64): void {
    this.pushInst(OP_RET, 0, false, 0, 0, [val], []);
  }

  retVoid(this: Mut<this>): void {
    this.pushInst(OP_RET_VOID, 0, false, 0, 0, [], []);
  }

  unreachable(this: Mut<this>): void {
    this.pushInst(OP_UNREACHABLE, 0, false, 0, 0, [], []);
  }
}

// ---- Debug Metadata Nodes ----

type BcMdSubprogram = {
  fnIndex: i64;
  name: string;
  line: i64;
  scopeLine: i64;
  mdId: i64;
};

// ---- High-level LLVM 15+ Bitcode Module Builder ----

export class BitcodeModuleBuilder {
  identification: string = "LLVM15.0.0";
  triple: string = "";
  datalayout: string = "";
  sourceFilename: string = "";
  emitSymtab: boolean = false;
  emitValueSymtab: boolean = true;

  types: BcType[] = [];
  typeKeys: Map<string, i64> = new Map<string, i64>();

  globals: BcGlobal[] = [];
  functions: BitcodeFunctionBuilder[] = [];
  moduleConsts: BcConst[] = [];

  // Module-level value handle tracking: globals & functions get assigned final
  // value IDs during `emit()` so globals, functions, and constants can be added
  // in any order. Handles returned by `addGlobal`, `declareFunction`, `defineFunction`,
  // and `const*` are encoded as:
  //   0 .. 999999:          global index
  //   1000000 .. 1999999:   function index
  //   2000000 .. 2999999:   module constant index
  dbgEnabled: boolean = false;
  dbgFilename: string = "";
  dbgDirectory: string = "";
  dbgProducer: string = "fishc";
  dbgSubprograms: BcMdSubprogram[] = [];

  i32Id: i64 = -1;

  constructor() {
    // Ensure opaque ptr (addrspace 0) and i32 exist early.
    this.ptrType(0);
    this.i32Id = this.intType(32);
  }

  setTriple(this: Mut<this>, triple: string): void {
    this.triple = triple;
  }

  setDataLayout(this: Mut<this>, layout: string): void {
    this.datalayout = layout;
  }

  setSourceFilename(this: Mut<this>, name: string): void {
    this.sourceFilename = name;
  }

  // ---- Types ----

  private internType(this: Mut<this>, key: string, ty: BcType): i64 {
    const existing = this.typeKeys.get(key);
    if (existing !== undefined) return existing;
    const id = this.types.length as i64;
    this.types.push(ty);
    this.typeKeys.set(key, id);
    return id;
  }

  voidType(this: Mut<this>): i64 {
    return this.internType("void", {
      kind: TY_VOID,
      bitsOrCount: 0,
      elemType: -1,
      packed: false,
      isVarArg: false,
      name: "",
      fields: [],
    });
  }

  floatType(this: Mut<this>): i64 {
    return this.internType("float", {
      kind: TY_FLOAT,
      bitsOrCount: 0,
      elemType: -1,
      packed: false,
      isVarArg: false,
      name: "",
      fields: [],
    });
  }

  doubleType(this: Mut<this>): i64 {
    return this.internType("double", {
      kind: TY_DOUBLE,
      bitsOrCount: 0,
      elemType: -1,
      packed: false,
      isVarArg: false,
      name: "",
      fields: [],
    });
  }

  labelType(this: Mut<this>): i64 {
    return this.internType("label", {
      kind: TY_LABEL,
      bitsOrCount: 0,
      elemType: -1,
      packed: false,
      isVarArg: false,
      name: "",
      fields: [],
    });
  }

  metadataType(this: Mut<this>): i64 {
    return this.internType("metadata", {
      kind: TY_METADATA,
      bitsOrCount: 0,
      elemType: -1,
      packed: false,
      isVarArg: false,
      name: "",
      fields: [],
    });
  }

  intType(this: Mut<this>, bits: i64): i64 {
    return this.internType(`i${bits}`, {
      kind: TY_INT,
      bitsOrCount: bits,
      elemType: -1,
      packed: false,
      isVarArg: false,
      name: "",
      fields: [],
    });
  }

  i1Type(this: Mut<this>): i64 {
    return this.intType(1);
  }

  i8Type(this: Mut<this>): i64 {
    return this.intType(8);
  }

  i16Type(this: Mut<this>): i64 {
    return this.intType(16);
  }

  i32Type(this: Mut<this>): i64 {
    return this.intType(32);
  }

  i64Type(this: Mut<this>): i64 {
    return this.intType(64);
  }

  i128Type(this: Mut<this>): i64 {
    return this.intType(128);
  }

  ptrType(this: Mut<this>, addrSpace: i64 = 0): i64 {
    return this.internType(`ptr.${addrSpace}`, {
      kind: TY_PTR,
      bitsOrCount: addrSpace,
      elemType: -1,
      packed: false,
      isVarArg: false,
      name: "",
      fields: [],
    });
  }

  arrayType(this: Mut<this>, count: i64, elemType: i64): i64 {
    return this.internType(`arr.${count}.${elemType}`, {
      kind: TY_ARRAY,
      bitsOrCount: count,
      elemType,
      packed: false,
      isVarArg: false,
      name: "",
      fields: [],
    });
  }

  structType(this: Mut<this>, fields: Ref<i64[]>, packed: boolean = false): i64 {
    let key = packed ? "ps:" : "s:";
    for (let i: usize = 0; i < fields.length; i++) key += `${fields[i]!},`;
    return this.internType(key, {
      kind: TY_STRUCT_ANON,
      bitsOrCount: 0,
      elemType: -1,
      packed,
      isVarArg: false,
      name: "",
      fields: fields.slice(),
    });
  }

  namedStructType(
    this: Mut<this>,
    name: string,
    fields: Ref<i64[]>,
    packed: boolean = false,
  ): i64 {
    const key = `ns:${name}`;
    return this.internType(key, {
      kind: TY_STRUCT_NAMED,
      bitsOrCount: 0,
      elemType: -1,
      packed,
      isVarArg: false,
      name,
      fields: fields.slice(),
    });
  }

  funcType(
    this: Mut<this>,
    retType: i64,
    paramTypes: Ref<i64[]>,
    isVarArg: boolean = false,
  ): i64 {
    let key = `fn:${isVarArg ? 1 : 0}:${retType}:`;
    for (let i: usize = 0; i < paramTypes.length; i++)
      key += `${paramTypes[i]!},`;
    return this.internType(key, {
      kind: TY_FUNCTION,
      bitsOrCount: 0,
      elemType: retType,
      packed: false,
      isVarArg,
      name: "",
      fields: paramTypes.slice(),
    });
  }

  // ---- Module-level Constants ----

  private addModConst(this: Mut<this>, c: BcConst): i64 {
    const idx = this.moduleConsts.length as i64;
    this.moduleConsts.push(c);
    return 2000000 + idx;
  }

  constInt(this: Mut<this>, typeId: i64, val: i64): i64 {
    for (let i: usize = 0; i < this.moduleConsts.length; i++) {
      if (
        this.moduleConsts[i]!.kind === CK_INT &&
        this.moduleConsts[i]!.typeId === typeId &&
        this.moduleConsts[i]!.intVal === val
      ) {
        return 2000000 + (i as i64);
      }
    }
    return this.addModConst({
      kind: CK_INT,
      typeId,
      intVal: val,
      bitsVal: 0,
      bytes: [],
      elems: [],
      dataVals: [],
    });
  }

  constDouble(this: Mut<this>, doubleTypeId: i64, val: f64): i64 {
    return this.addModConst({
      kind: CK_FLOAT,
      typeId: doubleTypeId,
      intVal: 0,
      bitsVal: f64ToBits(val),
      bytes: [],
      elems: [],
      dataVals: [],
    });
  }

  constFloat(this: Mut<this>, floatTypeId: i64, val: f32): i64 {
    return this.addModConst({
      kind: CK_FLOAT,
      typeId: floatTypeId,
      intVal: 0,
      bitsVal: f32ToBits(val),
      bytes: [],
      elems: [],
      dataVals: [],
    });
  }

  constNull(this: Mut<this>, typeId: i64): i64 {
    return this.addModConst({
      kind: CK_NULL,
      typeId,
      intVal: 0,
      bitsVal: 0,
      bytes: [],
      elems: [],
      dataVals: [],
    });
  }

  constString(this: Mut<this>, bytes: Ref<u8[]>): i64 {
    const i8Ty = this.i8Type();
    const arrTy = this.arrayType(bytes.length as i64, i8Ty);
    return this.addModConst({
      kind: CK_STRING,
      typeId: arrTy,
      intVal: 0,
      bitsVal: 0,
      bytes: bytes.slice(),
      elems: [],
      dataVals: [],
    });
  }

  constCString(this: Mut<this>, text: string): i64 {
    const enc = new TextEncoder().encode(text);
    const i8Ty = this.i8Type();
    const arrTy = this.arrayType((enc.length as i64) + 1, i8Ty);
    return this.addModConst({
      kind: CK_CSTRING,
      typeId: arrTy,
      intVal: 0,
      bitsVal: 0,
      bytes: enc,
      elems: [],
      dataVals: [],
    });
  }

  constAggregate(this: Mut<this>, aggTypeId: i64, elems: Ref<i64[]>): i64 {
    return this.addModConst({
      kind: CK_AGGREGATE,
      typeId: aggTypeId,
      intVal: 0,
      bitsVal: 0,
      bytes: [],
      elems: elems.slice(),
      dataVals: [],
    });
  }

  constData(this: Mut<this>, arrayTypeId: i64, values: Ref<u64[]>): i64 {
    return this.addModConst({
      kind: CK_DATA,
      typeId: arrayTypeId,
      intVal: 0,
      bitsVal: 0,
      bytes: [],
      elems: [],
      dataVals: values.slice(),
    });
  }

  // ---- Globals & Functions ----

  addGlobal(
    this: Mut<this>,
    name: string,
    valueType: i64,
    isConst: boolean,
    initHandle: i64 = -1,
    linkage: i64 = LINKAGE_EXTERNAL,
    align: i64 = 0,
    unnamedAddr: i64 = 0,
  ): i64 {
    const idx = this.globals.length as i64;
    const initConstIndex = initHandle >= 2000000 ? initHandle - 2000000 : -1;
    this.globals.push({
      name,
      strtabOff: 0,
      strtabLen: 0,
      valueType,
      isConst,
      initConstIndex,
      linkage,
      align,
      unnamedAddr,
    });
    return idx;
  }

  declareFunction(
    this: Mut<this>,
    name: string,
    fnTypeId: i64,
    linkage: i64 = LINKAGE_EXTERNAL,
  ): i64 {
    const idx = this.functions.length as i64;
    const retTy = this.types[fnTypeId as usize]!.elemType;
    const pCount = this.types[fnTypeId as usize]!.fields.length as i64;
    const fn = new BitcodeFunctionBuilder(
      name,
      fnTypeId,
      retTy,
      pCount,
      true,
      linkage,
      1000000 + idx,
      this.i32Id,
    );
    this.functions.push(fn);
    return 1000000 + idx;
  }

  defineFunction(
    this: Mut<this>,
    name: string,
    fnTypeId: i64,
    linkage: i64 = LINKAGE_EXTERNAL,
  ): i64 {
    const idx = this.functions.length as i64;
    const retTy = this.types[fnTypeId as usize]!.elemType;
    const pCount = this.types[fnTypeId as usize]!.fields.length as i64;
    const fn = new BitcodeFunctionBuilder(
      name,
      fnTypeId,
      retTy,
      pCount,
      false,
      linkage,
      1000000 + idx,
      this.i32Id,
    );
    this.functions.push(fn);
    return 1000000 + idx;
  }

  // Returns the function builder index for a handle returned by `defineFunction`.
  funcIndex(handle: i64): usize {
    return (handle - 1000000) as usize;
  }

  // ---- Debug Info ----

  enableDebugInfo(
    this: Mut<this>,
    filename: string,
    directory: string,
    producer: string = "fishc",
  ): void {
    this.dbgEnabled = true;
    this.dbgFilename = filename;
    this.dbgDirectory = directory;
    this.dbgProducer = producer;
    this.metadataType();
  }

  // Registers a DISubprogram for `fnHandle` and returns its 0-based debug subprogram index.
  addSubprogram(
    this: Mut<this>,
    fnHandle: i64,
    name: string,
    line: i64,
    scopeLine: i64,
  ): i64 {
    const spIdx = this.dbgSubprograms.length as i64;
    const fnIdx = fnHandle - 1000000;
    this.dbgSubprograms.push({
      fnIndex: fnIdx,
      name,
      line,
      scopeLine,
      mdId: -1,
    });
    return spIdx;
  }

  // ---- Bitcode Emission ----

  emit(this: Mut<this>): u8[] {
    // 1. Ensure metadata & label types exist if needed.
    if (this.dbgEnabled) {
      this.metadataType();
      // Ensure i32 module flag constants exist in moduleConsts.
      this.constInt(this.i32Id, 2);
      this.constInt(this.i32Id, 3);
      this.constInt(this.i32Id, 7);
      this.constInt(this.i32Id, 4);
    }
    let hasDefinedFn = false;
    for (let i: usize = 0; i < this.functions.length; i++) {
      if (!this.functions[i]!.isProto) hasDefinedFn = true;
    }
    if (hasDefinedFn) {
      this.labelType();
    }

    // 2. Build the string table (STRTAB_BLOCK) for all global & function names.
    let strtab: u8[] = [];
    const enc = new TextEncoder();
    for (let i: usize = 0; i < this.globals.length; i++) {
      const nb = enc.encode(this.globals[i]!.name);
      this.globals[i]!.strtabOff = strtab.length as i64;
      this.globals[i]!.strtabLen = nb.length as i64;
      for (let j: usize = 0; j < nb.length; j++) strtab.push(nb[j]!);
    }
    for (let i: usize = 0; i < this.functions.length; i++) {
      const nb = enc.encode(this.functions[i]!.name);
      this.functions[i]!.strtabOff = strtab.length as i64;
      this.functions[i]!.strtabLen = nb.length as i64;
      for (let j: usize = 0; j < nb.length; j++) strtab.push(nb[j]!);
    }

    const numGlobals = this.globals.length as i64;
    const numFuncs = this.functions.length as i64;
    const constBaseValId = numGlobals + numFuncs;
    const totalModVals = constBaseValId + (this.moduleConsts.length as i64);

    // Helper to resolve any module-level handle to its final module value ID.
    const resolveModHandle = (h: i64): i64 => {
      if (h >= 2000000) return constBaseValId + (h - 2000000);
      if (h >= 1000000) return numGlobals + (h - 1000000);
      return h;
    };

    // 3. Begin bitstream.
    let w = new BitWriter();
    w.writeMagic();

    // ---- IDENTIFICATION_BLOCK_ID (13) ----
    w.enterSubblock(IDENTIFICATION_BLOCK_ID, 3);
    w.emitRecord(IDENTIFICATION_CODE_STRING, strToU64(this.identification));
    w.emitRecord(IDENTIFICATION_CODE_EPOCH, [0]);
    w.endBlock();

    // ---- MODULE_BLOCK_ID (8) ----
    w.enterSubblock(MODULE_BLOCK_ID, 3);
    w.emitRecord(MODULE_CODE_VERSION, [2]);

    // ---- TYPE_BLOCK_ID_NEW (17) ----
    w.enterSubblock(TYPE_BLOCK_ID_NEW, 4);
    w.emitRecord(TYPE_CODE_NUMENTRY, [this.types.length as u64]);
    for (let i: usize = 0; i < this.types.length; i++) {
      const kind = this.types[i]!.kind;
      if (kind === TY_VOID) {
        w.emitRecord(TYPE_CODE_VOID, []);
      } else if (kind === TY_FLOAT) {
        w.emitRecord(TYPE_CODE_FLOAT, []);
      } else if (kind === TY_DOUBLE) {
        w.emitRecord(TYPE_CODE_DOUBLE, []);
      } else if (kind === TY_LABEL) {
        w.emitRecord(TYPE_CODE_LABEL, []);
      } else if (kind === TY_METADATA) {
        w.emitRecord(TYPE_CODE_METADATA, []);
      } else if (kind === TY_INT) {
        w.emitRecord(TYPE_CODE_INTEGER, [this.types[i]!.bitsOrCount as u64]);
      } else if (kind === TY_PTR) {
        w.emitRecord(TYPE_CODE_OPAQUE_POINTER, [this.types[i]!.bitsOrCount as u64]);
      } else if (kind === TY_ARRAY) {
        w.emitRecord(TYPE_CODE_ARRAY, [
          this.types[i]!.bitsOrCount as u64,
          this.types[i]!.elemType as u64,
        ]);
      } else if (kind === TY_STRUCT_ANON) {
        let ops: u64[] = [this.types[i]!.packed ? 1 : 0];
        for (let j: usize = 0; j < this.types[i]!.fields.length; j++)
          ops.push(this.types[i]!.fields[j]! as u64);
        w.emitRecord(TYPE_CODE_STRUCT_ANON, ops);
      } else if (kind === TY_STRUCT_NAMED) {
        w.emitRecord(TYPE_CODE_STRUCT_NAME, strToU64(this.types[i]!.name));
        let ops: u64[] = [this.types[i]!.packed ? 1 : 0];
        for (let j: usize = 0; j < this.types[i]!.fields.length; j++)
          ops.push(this.types[i]!.fields[j]! as u64);
        w.emitRecord(TYPE_CODE_STRUCT_NAMED, ops);
      } else if (kind === TY_FUNCTION) {
        let ops: u64[] = [
          this.types[i]!.isVarArg ? 1 : 0,
          this.types[i]!.elemType as u64,
        ];
        for (let j: usize = 0; j < this.types[i]!.fields.length; j++)
          ops.push(this.types[i]!.fields[j]! as u64);
        w.emitRecord(TYPE_CODE_FUNCTION, ops);
      }
    }
    w.endBlock();

    // Triple, datalayout, source filename.
    if (this.triple.length > 0) {
      w.emitRecord(MODULE_CODE_TRIPLE, strToU64(this.triple));
    }
    if (this.datalayout.length > 0) {
      w.emitRecord(MODULE_CODE_DATALAYOUT, strToU64(this.datalayout));
    }
    if (this.sourceFilename.length > 0) {
      w.emitRecord(MODULE_CODE_SOURCE_FILENAME, strToU64(this.sourceFilename));
    }

    // ---- Globals (MODULE_CODE_GLOBALVAR = 7) ----
    for (let i: usize = 0; i < this.globals.length; i++) {
      const flags: u64 = ((this.globals[i]!.isConst ? 1 : 0) | 2) as u64; // bit 1 = ExplicitType
      const initId: u64 =
        this.globals[i]!.initConstIndex >= 0
          ? ((constBaseValId + this.globals[i]!.initConstIndex + 1) as u64)
          : 0;
      w.emitRecord(MODULE_CODE_GLOBALVAR, [
        this.globals[i]!.strtabOff as u64,
        this.globals[i]!.strtabLen as u64,
        this.globals[i]!.valueType as u64,
        flags,
        initId,
        this.globals[i]!.linkage as u64,
        encodeAlign(this.globals[i]!.align),
        0, // section
        0, // visibility
        0, // threadLocal
        this.globals[i]!.unnamedAddr as u64,
        0, // externallyInitialized
        0, // dllStorageClass
        0, // comdat
        0, // attributes
        0, // dsoLocal
      ]);
    }

    // ---- Functions (MODULE_CODE_FUNCTION = 8) ----
    for (let i: usize = 0; i < this.functions.length; i++) {
      w.emitRecord(MODULE_CODE_FUNCTION, [
        this.functions[i]!.strtabOff as u64,
        this.functions[i]!.strtabLen as u64,
        this.functions[i]!.fnTypeId as u64,
        0, // callingConv (C)
        this.functions[i]!.isProto ? 1 : 0,
        this.functions[i]!.linkage as u64,
        0, // paramAttr
        0, // alignment
        0, // section
        0, // visibility
        0, // gc
        0, // unnamedAddr
        0, // prologuedata
        0, // dllStorageClass
        0, // comdat
        0, // prefixdata
        0, // personalityFn
        0, // dsoLocal
        0, // addrSpace
      ]);
    }

    // ---- Module-level CONSTANTS_BLOCK_ID (11) ----
    if (this.moduleConsts.length > 0) {
      this.emitConstantsBlock(w, this.moduleConsts, numGlobals, constBaseValId);
    }

    // ---- Metadata & Debug Info ----
    let spMdIds: i64[] = [];
    if (this.dbgEnabled) {
      // METADATA_KIND_BLOCK_ID (22): register kind 0 = "dbg".
      w.enterSubblock(METADATA_KIND_BLOCK_ID, 3);
      w.emitRecord(METADATA_KIND, [0, 100, 98, 103]); // "dbg"
      w.endBlock();

      // METADATA_BLOCK_ID (15)
      w.enterSubblock(METADATA_BLOCK_ID, 4);
      let nextMd: i64 = 0;

      const fileStrMd = nextMd;
      nextMd = nextMd + 1;
      w.emitRecord(METADATA_STRING_OLD, strToU64(this.dbgFilename));

      const dirStrMd = nextMd;
      nextMd = nextMd + 1;
      w.emitRecord(METADATA_STRING_OLD, strToU64(this.dbgDirectory));

      const prodStrMd = nextMd;
      nextMd = nextMd + 1;
      w.emitRecord(METADATA_STRING_OLD, strToU64(this.dbgProducer));

      const dbgVerKeyMd = nextMd;
      nextMd = nextMd + 1;
      w.emitRecord(METADATA_STRING_OLD, strToU64("Debug Info Version"));

      const dwarfVerKeyMd = nextMd;
      nextMd = nextMd + 1;
      w.emitRecord(METADATA_STRING_OLD, strToU64("Dwarf Version"));

      // Values for module flags: i32 2, i32 3, i32 7, i32 4.
      const v2 = nextMd;
      nextMd = nextMd + 1;
      w.emitRecord(METADATA_VALUE, [
        this.i32Id as u64,
        resolveModHandle(this.constInt(this.i32Id, 2)) as u64,
      ]);
      const v3 = nextMd;
      nextMd = nextMd + 1;
      w.emitRecord(METADATA_VALUE, [
        this.i32Id as u64,
        resolveModHandle(this.constInt(this.i32Id, 3)) as u64,
      ]);
      const v7 = nextMd;
      nextMd = nextMd + 1;
      w.emitRecord(METADATA_VALUE, [
        this.i32Id as u64,
        resolveModHandle(this.constInt(this.i32Id, 7)) as u64,
      ]);
      const v4 = nextMd;
      nextMd = nextMd + 1;
      w.emitRecord(METADATA_VALUE, [
        this.i32Id as u64,
        resolveModHandle(this.constInt(this.i32Id, 4)) as u64,
      ]);

      // DIFile
      const diFileMd = nextMd;
      nextMd = nextMd + 1;
      w.emitRecord(METADATA_FILE, [
        0,
        (fileStrMd + 1) as u64,
        (dirStrMd + 1) as u64,
        0,
        0,
      ]);

      // DICompileUnit (distinct, DW_LANG_C99=12, FullDebug=1)
      const diCuMd = nextMd;
      nextMd = nextMd + 1;
      w.emitRecord(METADATA_COMPILE_UNIT, [
        1, // isDistinct
        12, // DW_LANG_C99
        (diFileMd + 1) as u64,
        (prodStrMd + 1) as u64,
        0, // isOptimized
        0, // flags
        0, // runtimeVersion
        0, // splitDebugFilename
        1, // emissionKind = FullDebug
        0,
        0,
        0,
        0,
        0,
        0,
        0,
        1, // nameTableKind
        0,
        0,
        0,
        0,
        0,
      ]);

      // Module flag tuples: !{i32 2, !"Debug Info Version", i32 3} and !{i32 7, !"Dwarf Version", i32 4}
      const flag1Md = nextMd;
      nextMd = nextMd + 1;
      w.emitRecord(METADATA_NODE, [
        (v2 + 1) as u64,
        (dbgVerKeyMd + 1) as u64,
        (v3 + 1) as u64,
      ]);
      const flag2Md = nextMd;
      nextMd = nextMd + 1;
      w.emitRecord(METADATA_NODE, [
        (v7 + 1) as u64,
        (dwarfVerKeyMd + 1) as u64,
        (v4 + 1) as u64,
      ]);

      // Empty subroutine type tuple !{null} and DISubroutineType
      const typesTupleMd = nextMd;
      nextMd = nextMd + 1;
      w.emitRecord(METADATA_NODE, [0]);
      const subTypeMd = nextMd;
      nextMd = nextMd + 1;
      w.emitRecord(METADATA_SUBROUTINE_TYPE, [
        0,
        0,
        (typesTupleMd + 1) as u64,
        0,
      ]);

      // DISubprogram for each registered function
      for (let i: usize = 0; i < this.dbgSubprograms.length; i++) {
        const spNameMd = nextMd;
        nextMd = nextMd + 1;
        w.emitRecord(METADATA_STRING_OLD, strToU64(this.dbgSubprograms[i]!.name));
        const spMd = nextMd;
        nextMd = nextMd + 1;
        // op[0] = 7 (isDistinct=1 | version=3<<1), op[9] = 8 (DISPFlagDefinition)
        w.emitRecord(METADATA_SUBPROGRAM, [
          7,
          (diFileMd + 1) as u64,
          (spNameMd + 1) as u64,
          0,
          (diFileMd + 1) as u64,
          this.dbgSubprograms[i]!.line as u64,
          (subTypeMd + 1) as u64,
          this.dbgSubprograms[i]!.scopeLine as u64,
          0,
          8, // DISPFlagDefinition
          0,
          0,
          (diCuMd + 1) as u64,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
        ]);
        this.dbgSubprograms[i]!.mdId = spMd;
        spMdIds.push(spMd);
        this.functions[this.dbgSubprograms[i]!.fnIndex as usize]!.dbgSubprogramId = spMd;
      }

      // Named metadata: !llvm.dbg.cu and !llvm.module.flags
      w.emitRecord(METADATA_NAME, strToU64("llvm.dbg.cu"));
      w.emitRecord(METADATA_NAMED_NODE, [diCuMd as u64]);
      w.emitRecord(METADATA_NAME, strToU64("llvm.module.flags"));
      w.emitRecord(METADATA_NAMED_NODE, [flag1Md as u64, flag2Md as u64]);
      w.endBlock();
    }

    // ---- Function Bodies (FUNCTION_BLOCK_ID = 12) ----
    for (let i: usize = 0; i < this.functions.length; i++) {
      if (this.functions[i]!.isProto) continue;
      this.emitFunctionBlock(
        w,
        this.functions[i]!,
        numGlobals,
        constBaseValId,
        totalModVals,
        spMdIds,
      );
    }

    w.endBlock(); // end MODULE_BLOCK_ID

    // ---- Optional SYMTAB_BLOCK_ID (25) ----
    if (this.emitSymtab) {
      w.enterSubblock(SYMTAB_BLOCK_ID, 3);
      w.defineAbbrev([abbrevLit(SYMTAB_BLOB as u64), abbrevBlob()]);
      w.emitBlobRecord(4, []);
      w.endBlock();
    }

    // ---- STRTAB_BLOCK_ID (23) ----
    w.enterSubblock(STRTAB_BLOCK_ID, 3);
    w.defineAbbrev([abbrevLit(STRTAB_BLOB as u64), abbrevBlob()]);
    w.emitBlobRecord(4, strtab);
    w.endBlock();

    return w.finish();
  }

  private emitConstantsBlock(
    w: Mut<BitWriter>,
    consts: Ref<BcConst[]>,
    numGlobals: i64,
    constBaseValId: i64,
  ): void {
    w.enterSubblock(CONSTANTS_BLOCK_ID, 4);
    let curType: i64 = -1;
    for (let i: usize = 0; i < consts.length; i++) {
      const tyId = consts[i]!.typeId;
      const kind = consts[i]!.kind;
      if (tyId !== curType) {
        w.emitRecord(CST_CODE_SETTYPE, [tyId as u64]);
        curType = tyId;
      }
      if (kind === CK_NULL) {
        w.emitRecord(CST_CODE_NULL, []);
      } else if (kind === CK_UNDEF) {
        w.emitRecord(CST_CODE_UNDEF, []);
      } else if (kind === CK_POISON) {
        w.emitRecord(CST_CODE_POISON, []);
      } else if (kind === CK_INT) {
        w.emitRecord(CST_CODE_INTEGER, [encodeSignedVbr(consts[i]!.intVal)]);
      } else if (kind === CK_FLOAT) {
        w.emitRecord(CST_CODE_FLOAT, [consts[i]!.bitsVal]);
      } else if (kind === CK_STRING) {
        let ops: u64[] = [];
        for (let j: usize = 0; j < consts[i]!.bytes.length; j++)
          ops.push(consts[i]!.bytes[j]! as u64);
        w.emitRecord(CST_CODE_STRING, ops);
      } else if (kind === CK_CSTRING) {
        let ops: u64[] = [];
        for (let j: usize = 0; j < consts[i]!.bytes.length; j++)
          ops.push(consts[i]!.bytes[j]! as u64);
        w.emitRecord(CST_CODE_CSTRING, ops);
      } else if (kind === CK_AGGREGATE) {
        let ops: u64[] = [];
        for (let j: usize = 0; j < consts[i]!.elems.length; j++) {
          const eh = consts[i]!.elems[j]!;
          const resolved =
            eh >= 2000000
              ? constBaseValId + (eh - 2000000)
              : eh >= 1000000
                ? numGlobals + (eh - 1000000)
                : eh;
          ops.push(resolved as u64);
        }
        w.emitRecord(CST_CODE_AGGREGATE, ops);
      } else if (kind === CK_DATA) {
        w.emitRecord(CST_CODE_DATA, consts[i]!.dataVals);
      }
    }
    w.endBlock();
  }

  private emitFunctionBlock(
    w: Mut<BitWriter>,
    f: Ref<BitcodeFunctionBuilder>,
    numGlobals: i64,
    constBaseValId: i64,
    totalModVals: i64,
    spMdIds: Ref<i64[]>,
  ): void {
    w.enterSubblock(FUNCTION_BLOCK_ID, 4);
    w.emitRecord(FUNC_CODE_DECLAREBLOCKS, [f.blocks.length as u64]);

    // Function-local constants block.
    if (f.localConsts.length > 0) {
      this.emitConstantsBlock(w, f.localConsts, numGlobals, constBaseValId);
    }

    const paramBase = totalModVals;
    const localConstBase = paramBase + f.paramCount;
    const instBase = localConstBase + (f.localConsts.length as i64);

    // Precompute final value ID for every local instruction result (so PHI forward refs work!).
    let instValId: i64[] = new Array(f.nextLocalInstId as usize).fill(-1 as i64);
    let scanValId = instBase;
    for (let bi: usize = 0; bi < f.blocks.length; bi++) {
      const iLen = f.blocks[bi]!.insts.length;
      for (let ii: usize = 0; ii < iLen; ii++) {
        if (f.blocks[bi]!.insts[ii]!.hasResult) {
          instValId[f.blocks[bi]!.insts[ii]!.resultLocalId as usize] = scanValId;
          scanValId = scanValId + 1;
        }
      }
    }

    const resolveVal = (h: i64): i64 => {
      if (h >= 0) {
        if (h >= 2000000) return constBaseValId + (h - 2000000);
        if (h >= 1000000) return numGlobals + (h - 1000000);
        return h;
      }
      if (h <= TAG_INST_BASE) {
        const idx = TAG_INST_BASE - h;
        return instValId[idx as usize]!;
      }
      if (h <= TAG_CONST_BASE) {
        const idx = TAG_CONST_BASE - h;
        return localConstBase + idx;
      }
      const pIdx = TAG_PARAM_BASE - h;
      return paramBase + pIdx;
    };

    let curValId = instBase;
    let lastDbgLine: i64 = -1;
    let lastDbgCol: i64 = -1;
    let lastDbgScope: i64 = -1;

    for (let bi: usize = 0; bi < f.blocks.length; bi++) {
      const iLen = f.blocks[bi]!.insts.length;
      for (let ii: usize = 0; ii < iLen; ii++) {
        const op = f.blocks[bi]!.insts[ii]!.op;
        const typeId = f.blocks[bi]!.insts[ii]!.typeId;
        const aux = f.blocks[bi]!.insts[ii]!.aux;
        const aux2 = f.blocks[bi]!.insts[ii]!.aux2;
        const hasRes = f.blocks[bi]!.insts[ii]!.hasResult;
        const dbgLine = f.blocks[bi]!.insts[ii]!.dbgLine;
        const dbgCol = f.blocks[bi]!.insts[ii]!.dbgCol;
        const dbgScope = f.blocks[bi]!.insts[ii]!.dbgScope;
        if (op === OP_BINOP) {
          const lhs = resolveVal(f.blocks[bi]!.insts[ii]!.operands[0]!);
          const rhs = resolveVal(f.blocks[bi]!.insts[ii]!.operands[1]!);
          w.emitRecord(FUNC_CODE_INST_BINOP, [
            (curValId - lhs) as u64,
            (curValId - rhs) as u64,
            aux as u64,
          ]);
        } else if (op === OP_UNOP) {
          const v = resolveVal(f.blocks[bi]!.insts[ii]!.operands[0]!);
          w.emitRecord(FUNC_CODE_INST_UNOP, [
            (curValId - v) as u64,
            aux as u64,
          ]);
        } else if (op === OP_CAST) {
          const v = resolveVal(f.blocks[bi]!.insts[ii]!.operands[0]!);
          w.emitRecord(FUNC_CODE_INST_CAST, [
            (curValId - v) as u64,
            typeId as u64,
            aux as u64,
          ]);
        } else if (op === OP_CMP2) {
          const lhs = resolveVal(f.blocks[bi]!.insts[ii]!.operands[0]!);
          const rhs = resolveVal(f.blocks[bi]!.insts[ii]!.operands[1]!);
          w.emitRecord(FUNC_CODE_INST_CMP2, [
            (curValId - lhs) as u64,
            (curValId - rhs) as u64,
            aux as u64,
          ]);
        } else if (op === OP_ALLOCA) {
          const sizeValAbs = resolveVal(f.blocks[bi]!.insts[ii]!.operands[0]!);
          const encA = encodeAlign(aux2);
          // Bit 6 (64) = ExplicitType; low 5 bits = encA & 0x1f; high bits shifted to bit 8.
          const alignFlags: u64 =
            (encA & 0x1f) | ((encA >> 5) << 8) | 64;
          w.emitRecord(FUNC_CODE_INST_ALLOCA, [
            typeId as u64,
            aux as u64,
            sizeValAbs as u64,
            alignFlags,
          ]);
        } else if (op === OP_LOAD) {
          const ptrV = resolveVal(f.blocks[bi]!.insts[ii]!.operands[0]!);
          w.emitRecord(FUNC_CODE_INST_LOAD, [
            (curValId - ptrV) as u64,
            typeId as u64,
            encodeAlign(aux),
            aux2 as u64,
          ]);
        } else if (op === OP_STORE) {
          const ptrV = resolveVal(f.blocks[bi]!.insts[ii]!.operands[0]!);
          const valV = resolveVal(f.blocks[bi]!.insts[ii]!.operands[1]!);
          w.emitRecord(FUNC_CODE_INST_STORE, [
            (curValId - ptrV) as u64,
            (curValId - valV) as u64,
            encodeAlign(aux),
            aux2 as u64,
          ]);
        } else if (op === OP_GEP) {
          let ops: u64[] = [aux as u64, typeId as u64];
          const opLen = f.blocks[bi]!.insts[ii]!.operands.length;
          for (let k: usize = 0; k < opLen; k++) {
            const v = resolveVal(f.blocks[bi]!.insts[ii]!.operands[k]!);
            ops.push((curValId - v) as u64);
          }
          w.emitRecord(FUNC_CODE_INST_GEP, ops);
        } else if (op === OP_EXTRACTVAL) {
          const agg = resolveVal(f.blocks[bi]!.insts[ii]!.operands[0]!);
          let ops: u64[] = [(curValId - agg) as u64];
          const exLen = f.blocks[bi]!.insts[ii]!.extra.length;
          for (let k: usize = 0; k < exLen; k++) {
            ops.push(f.blocks[bi]!.insts[ii]!.extra[k]! as u64);
          }
          w.emitRecord(FUNC_CODE_INST_EXTRACTVAL, ops);
        } else if (op === OP_INSERTVAL) {
          const agg = resolveVal(f.blocks[bi]!.insts[ii]!.operands[0]!);
          const elt = resolveVal(f.blocks[bi]!.insts[ii]!.operands[1]!);
          let ops: u64[] = [(curValId - agg) as u64, (curValId - elt) as u64];
          const exLen = f.blocks[bi]!.insts[ii]!.extra.length;
          for (let k: usize = 0; k < exLen; k++) {
            ops.push(f.blocks[bi]!.insts[ii]!.extra[k]! as u64);
          }
          w.emitRecord(FUNC_CODE_INST_INSERTVAL, ops);
        } else if (op === OP_SELECT) {
          const tV = resolveVal(f.blocks[bi]!.insts[ii]!.operands[0]!);
          const fV = resolveVal(f.blocks[bi]!.insts[ii]!.operands[1]!);
          const cV = resolveVal(f.blocks[bi]!.insts[ii]!.operands[2]!);
          w.emitRecord(FUNC_CODE_INST_VSELECT, [
            (curValId - tV) as u64,
            (curValId - fV) as u64,
            (curValId - cV) as u64,
          ]);
        } else if (op === OP_PHI) {
          let ops: u64[] = [typeId as u64];
          const opLen = f.blocks[bi]!.insts[ii]!.operands.length;
          for (let k: usize = 0; k < opLen; k++) {
            const v = resolveVal(f.blocks[bi]!.insts[ii]!.operands[k]!);
            ops.push(encodeSignedVbr(curValId - v));
            ops.push(f.blocks[bi]!.insts[ii]!.extra[k]! as u64);
          }
          w.emitRecord(FUNC_CODE_INST_PHI, ops);
        } else if (op === OP_CALL) {
          const callee = resolveVal(f.blocks[bi]!.insts[ii]!.operands[0]!);
          // Bit 15 (32768) = ExplicitType.
          let ops: u64[] = [
            0,
            32768,
            typeId as u64,
            (curValId - callee) as u64,
          ];
          const opLen = f.blocks[bi]!.insts[ii]!.operands.length;
          for (let k: usize = 1; k < opLen; k++) {
            const argV = resolveVal(f.blocks[bi]!.insts[ii]!.operands[k]!);
            ops.push((curValId - argV) as u64);
          }
          w.emitRecord(FUNC_CODE_INST_CALL, ops);
        } else if (op === OP_BR) {
          w.emitRecord(FUNC_CODE_INST_BR, [aux as u64]);
        } else if (op === OP_CONDBR) {
          const cond = resolveVal(f.blocks[bi]!.insts[ii]!.operands[0]!);
          w.emitRecord(FUNC_CODE_INST_BR, [
            aux as u64,
            aux2 as u64,
            (curValId - cond) as u64,
          ]);
        } else if (op === OP_SWITCH) {
          const cond = resolveVal(f.blocks[bi]!.insts[ii]!.operands[0]!);
          let ops: u64[] = [
            typeId as u64,
            (curValId - cond) as u64,
            aux as u64,
          ];
          const exLen = f.blocks[bi]!.insts[ii]!.extra.length;
          for (let k: usize = 0; k < exLen; k++) {
            const cVal = resolveVal(f.blocks[bi]!.insts[ii]!.operands[k + 1]!);
            ops.push(cVal as u64);
            ops.push(f.blocks[bi]!.insts[ii]!.extra[k]! as u64);
          }
          w.emitRecord(FUNC_CODE_INST_SWITCH, ops);
        } else if (op === OP_RET) {
          const v = resolveVal(f.blocks[bi]!.insts[ii]!.operands[0]!);
          w.emitRecord(FUNC_CODE_INST_RET, [(curValId - v) as u64]);
        } else if (op === OP_RET_VOID) {
          w.emitRecord(FUNC_CODE_INST_RET, []);
        } else if (op === OP_UNREACHABLE) {
          w.emitRecord(FUNC_CODE_INST_UNREACHABLE, []);
        }

        if (hasRes) {
          curValId = curValId + 1;
        }

        // Emit debug location record if present.
        if (this.dbgEnabled && dbgScope >= 0) {
          const scopeMd = spMdIds[dbgScope as usize]!;
          if (
            dbgLine === lastDbgLine &&
            dbgCol === lastDbgCol &&
            scopeMd === lastDbgScope
          ) {
            w.emitRecord(FUNC_CODE_DEBUG_LOC_AGAIN, []);
          } else {
            w.emitRecord(FUNC_CODE_DEBUG_LOC, [
              dbgLine as u64,
              dbgCol as u64,
              (scopeMd + 1) as u64,
              0,
            ]);
            lastDbgLine = dbgLine;
            lastDbgCol = dbgCol;
            lastDbgScope = scopeMd;
          }
        }
      }
    }

    // Optional VALUE_SYMTAB_BLOCK_ID (14) for basic block names.
    if (this.emitValueSymtab) {
      let hasNamedBlock = false;
      for (let bi: usize = 0; bi < f.blocks.length; bi++) {
        if (f.blocks[bi]!.name.length > 0) hasNamedBlock = true;
      }
      if (hasNamedBlock) {
        w.enterSubblock(VALUE_SYMTAB_BLOCK_ID, 4);
        for (let bi: usize = 0; bi < f.blocks.length; bi++) {
          const bname = f.blocks[bi]!.name;
          if (bname.length === 0) continue;
          let ops: u64[] = [bi as u64];
          const nb = strToU64(bname);
          for (let k: usize = 0; k < nb.length; k++) ops.push(nb[k]!);
          w.emitRecord(VST_CODE_BBENTRY, ops);
        }
        w.endBlock();
      }
    }

    // Attach !dbg subprogram to the function via METADATA_ATTACHMENT_ID (16).
    if (this.dbgEnabled && f.dbgSubprogramId >= 0) {
      w.enterSubblock(METADATA_ATTACHMENT_ID, 3);
      w.emitRecord(METADATA_ATTACHMENT, [0, f.dbgSubprogramId as u64]);
      w.endBlock();
    }

    w.endBlock();
  }
}

function strToU64(s: string): u64[] {
  const bytes = new TextEncoder().encode(s);
  let out: u64[] = [];
  for (let i: usize = 0; i < bytes.length; i++) out.push(bytes[i]! as u64);
  return out;
}

// High-level entry point: constructs a BitcodeModuleBuilder, invokes `build`,
// and returns the finished LLVM 15+ bitcode bytes.
export function emitBitcodeModule(
  build: (m: Mut<BitcodeModuleBuilder>) => void,
): u8[] {
  let m = new BitcodeModuleBuilder();
  build(m);
  return m.emit();
}

// ---- LLVM IR Text to Bitcode Translator ----

function irBinopToBc(op: i64): i64 {
  if (op === B_ADD || op === B_FADD) return BINOP_ADD;
  if (op === B_SUB || op === B_FSUB) return BINOP_SUB;
  if (op === B_MUL || op === B_FMUL) return BINOP_MUL;
  if (op === B_UDIV) return BINOP_UDIV;
  if (op === B_SDIV || op === B_FDIV) return BINOP_SDIV;
  if (op === B_UREM) return BINOP_UREM;
  if (op === B_SREM || op === B_FREM) return BINOP_SREM;
  if (op === B_SHL) return BINOP_SHL;
  if (op === B_LSHR) return BINOP_LSHR;
  if (op === B_ASHR) return BINOP_ASHR;
  if (op === B_AND) return BINOP_AND;
  if (op === B_OR) return BINOP_OR;
  return BINOP_XOR;
}

function irCastToBc(op: i64, srcKind: i64, dstKind: i64): i64 {
  if (op === C_TRUNC) return CAST_TRUNC;
  if (op === C_ZEXT) return CAST_ZEXT;
  if (op === C_SEXT) return CAST_SEXT;
  if (op === C_FPTOUI) return CAST_FPTOUI;
  if (op === C_FPTOSI) return CAST_FPTOSI;
  if (op === C_UITOFP) return CAST_UITOFP;
  if (op === C_SITOFP) return CAST_SITOFP;
  if (op === C_FPTRUNC) return CAST_FPTRUNC;
  if (op === C_FPEXT) return CAST_FPEXT;
  if (op === C_BITCAST) {
    if (srcKind === K_PTR && dstKind === K_INT) return CAST_PTRTOINT;
    if (srcKind === K_INT && dstKind === K_PTR) return CAST_INTTOPTR;
  }
  return CAST_BITCAST;
}

function irPredToBc(p: i64): i64 {
  if (p === P_EQ) return ICMP_EQ;
  if (p === P_NE) return ICMP_NE;
  if (p === P_UGT) return ICMP_UGT;
  if (p === P_UGE) return ICMP_UGE;
  if (p === P_ULT) return ICMP_ULT;
  if (p === P_ULE) return ICMP_ULE;
  if (p === P_SGT) return ICMP_SGT;
  if (p === P_SGE) return ICMP_SGE;
  if (p === P_SLT) return ICMP_SLT;
  if (p === P_SLE) return ICMP_SLE;
  if (p === F_FALSE) return FCMP_FALSE;
  if (p === F_OEQ) return FCMP_OEQ;
  if (p === F_OGT) return FCMP_OGT;
  if (p === F_OGE) return FCMP_OGE;
  if (p === F_OLT) return FCMP_OLT;
  if (p === F_OLE) return FCMP_OLE;
  if (p === F_ONE) return FCMP_ONE;
  if (p === F_ORD) return FCMP_ORD;
  if (p === F_UNO) return FCMP_UNO;
  if (p === F_UEQ) return FCMP_UEQ;
  if (p === F_UGT) return FCMP_UGT;
  if (p === F_UGE) return FCMP_UGE;
  if (p === F_ULT) return FCMP_ULT;
  if (p === F_ULE) return FCMP_ULE;
  if (p === F_UNE) return FCMP_UNE;
  return FCMP_TRUE;
}

function mapIrType(
  ir: Ref<Ir>,
  m: Mut<BitcodeModuleBuilder>,
  irTy: i64,
  cache: Mut<Map<i64, i64>>,
): i64 {
  const got = cache.get(irTy);
  if (got !== undefined) return got;
  const kind = ir.tk[irTy as usize]!;
  let bcTy: i64;
  if (kind === K_VOID) bcTy = m.voidType();
  else if (kind === K_FLOAT) bcTy = m.floatType();
  else if (kind === K_DOUBLE) bcTy = m.doubleType();
  else if (kind === K_PTR) bcTy = m.ptrType(0);
  else if (kind === K_LABEL) bcTy = m.labelType();
  else if (kind === K_INT) bcTy = m.intType(ir.tbits[irTy as usize]!);
  else if (kind === K_ARRAY) {
    const elem = mapIrType(ir, m, ir.telem[irTy as usize]!, cache);
    bcTy = m.arrayType(ir.tcount[irTy as usize]!, elem);
  } else if (kind === K_STRUCT) {
    let fields: i64[] = [];
    const first = ir.tfirst[irTy as usize]! as usize;
    const count = ir.tcount[irTy as usize]! as usize;
    for (let i: usize = 0; i < count; i++) {
      fields.push(mapIrType(ir, m, ir.tfields[first + i]!, cache));
    }
    bcTy = m.structType(fields, false);
  } else {
    bcTy = m.i64Type();
  }
  cache.set(irTy, bcTy);
  return bcTy;
}

function decodeSymName(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

// Extracts `target triple = "..."` and `target datalayout = "..."` header strings if present.
function extractHeaderString(irText: string, prefix: string): string {
  const idx = irText.indexOf(prefix);
  if (idx < 0) return "";
  const start = idx + (prefix.length as i64);
  const end = irText.indexOf("\"", start);
  if (end < 0) return "";
  return irText.slice(start, end);
}

// Translates LLVM IR text (as emitted by fishc or written in tests) into valid LLVM 15+ bitcode.
export function irToBitcode(irText: string): u8[] throws Error {
  const srcBytes = new TextEncoder().encode(irText);
  let ir = new Ir(srcBytes);
  ir.softRefuse = true;
  const scanned = ir.scan();

  let m = new BitcodeModuleBuilder();
  const triple = extractHeaderString(irText, "target triple = \"");
  if (triple.length > 0) m.setTriple(triple);
  const layout = extractHeaderString(irText, "target datalayout = \"");
  if (layout.length > 0) m.setDataLayout(layout);

  let typeCache = new Map<i64, i64>();
  let symHandles = new Map<i64, i64>();

  // 1. Globals
  for (let i: usize = 0; i < scanned.globals.length; i++) {
    const g = ir.global(scanned.globals[i]!);
    if (g.ctors) {
      throw new Error("irToBitcode: @llvm.global_ctors is not supported");
    }
    if (g.skip) continue;
    const name = decodeSymName(ir.symName[g.sym as usize]!);
    if (ir.symTls[g.sym as usize]!) {
      throw new Error(`irToBitcode: thread-local global @${name} is not supported`);
    }
    if (g.data.relOff.length > 0) {
      throw new Error(
        `irToBitcode: global @${name} with pointer relocations is not supported`,
      );
    }
    const linkage = ir.symPrivate[g.sym as usize]!
      ? LINKAGE_PRIVATE
      : ir.symLocal[g.sym as usize]!
        ? LINKAGE_INTERNAL
        : ir.symWeak[g.sym as usize]!
          ? LINKAGE_WEAK_ANY
          : LINKAGE_EXTERNAL;
    const len = g.data.bytes.length as i64;
    if (len > 0) {
      const i8Ty = m.i8Type();
      const arrTy = m.arrayType(len, i8Ty);
      const initH = m.constString(g.data.bytes);
      const gh = m.addGlobal(name, arrTy, g.constant, initH, linkage, g.align, 0);
      symHandles.set(g.sym, gh);
    } else {
      const i8Ty = m.i8Type();
      const gh = m.addGlobal(name, i8Ty, g.constant, -1, linkage, g.align, 0);
      symHandles.set(g.sym, gh);
    }
  }

  // 2. Parse all defined functions first so we know every defined function's signature.
  let parsedFuncs: Func[] = [];
  for (let i: usize = 0; i < scanned.defines.length; i++) {
    ir.func(scanned.defines[i]!);
    parsedFuncs.push(ir.f);
    ir.f = new Func();
  }

  // Register defined functions in module.
  let fnHandles: i64[] = [];
  for (let i: usize = 0; i < parsedFuncs.length; i++) {
    const sym = parsedFuncs[i]!.symbol;
    const name = decodeSymName(ir.symName[sym as usize]!);
    const retTy = mapIrType(ir, m, parsedFuncs[i]!.returns, typeCache);
    let paramTys: i64[] = [];
    for (let p: usize = 0; p < parsedFuncs[i]!.params.length; p++) {
      const pVal = parsedFuncs[i]!.params[p]!;
      paramTys.push(mapIrType(ir, m, parsedFuncs[i]!.vty[pVal as usize]!, typeCache));
    }
    const fnTy = m.funcType(retTy, paramTys, false);
    const linkage = ir.symPrivate[sym as usize]!
      ? LINKAGE_PRIVATE
      : ir.symLocal[sym as usize]!
        ? LINKAGE_INTERNAL
        : ir.symWeak[sym as usize]!
          ? LINKAGE_WEAK_ANY
          : LINKAGE_EXTERNAL;
    const fh = m.defineFunction(name, fnTy, linkage);
    symHandles.set(sym, fh);
    fnHandles.push(fh);
  }

  // Discover any external called symbols and declare them before emitting bodies.
  for (let i: usize = 0; i < parsedFuncs.length; i++) {
    const iLen = parsedFuncs[i]!.iop.length;
    for (let ii: usize = 0; ii < iLen; ii++) {
      if (parsedFuncs[i]!.iop[ii]! !== I_CALL) continue;
      const first = parsedFuncs[i]!.ifirst[ii]! as usize;
      const count = parsedFuncs[i]!.icount[ii]! as usize;
      if (count === 0) continue;
      if (parsedFuncs[i]!.ok[first]! === O_SYM) {
        const calleeSym = parsedFuncs[i]!.ov[first]!;
        if (!symHandles.has(calleeSym)) {
          const name = decodeSymName(ir.symName[calleeSym as usize]!);
          const retTy = mapIrType(ir, m, parsedFuncs[i]!.ity[ii]!, typeCache);
          let argTys: i64[] = [];
          const fixedArgs = parsedFuncs[i]!.iaux2[ii]!;
          const isVarArg = fixedArgs >= 0;
          const sigCount: usize = isVarArg ? (fixedArgs as usize) : count - 1;
          for (let a: usize = 0; a < sigCount; a++) {
            argTys.push(
              mapIrType(ir, m, parsedFuncs[i]!.ot[first + 1 + a]!, typeCache),
            );
          }
          const fnTy = m.funcType(retTy, argTys, isVarArg);
          const fh = m.declareFunction(name, fnTy, LINKAGE_EXTERNAL);
          symHandles.set(calleeSym, fh);
        }
      }
    }
  }

  // 3. Emit each function body.
  for (let fi: usize = 0; fi < parsedFuncs.length; fi++) {
    const fnIdx = m.funcIndex(fnHandles[fi]!);
    emitParsedIrFunc(
      ir,
      m,
      parsedFuncs[fi]!,
      fnIdx,
      typeCache,
      symHandles,
    );
  }

  return m.emit();
}

function irOperandHandle(
  ir: Ref<Ir>,
  m: Mut<BitcodeModuleBuilder>,
  pf: Ref<Func>,
  fnIdx: usize,
  typeCache: Mut<Map<i64, i64>>,
  symHandles: Ref<Map<i64, i64>>,
  valMap: Ref<Map<i64, i64>>,
  opIdx: usize,
): i64 throws Error {
  const k = pf.ok[opIdx]!;
  const t = pf.ot[opIdx]!;
  const v = pf.ov[opIdx]!;
  const x = pf.ox[opIdx]!;
  if (k === O_LOCAL) {
    const h = valMap.get(v);
    if (h !== undefined) return h;
    throw new Error(`irToBitcode: unresolved local value %${v}`);
  }
  if (k === O_INT) {
    if (x !== 0) {
      throw new Error(
        "irToBitcode: 128-bit integer constants with non-zero high word are not supported",
      );
    }
    const bcTy = mapIrType(ir, m, t, typeCache);
    const tk = ir.tk[t as usize]!;
    if (tk === K_DOUBLE || tk === K_FLOAT) {
      return m.functions[fnIdx]!.constFloatBits(bcTy, v as u64);
    }
    return m.functions[fnIdx]!.constInt(bcTy, v);
  }
  if (k === O_ZERO) {
    const bcTy = mapIrType(ir, m, t, typeCache);
    return m.functions[fnIdx]!.constNull(bcTy);
  }
  if (k === O_SYM) {
    const symName = decodeSymName(ir.symName[v as usize]!);
    if (x !== 0) {
      throw new Error(
        `irToBitcode: symbol operand @${symName} with non-zero constant offset is not supported`,
      );
    }
    const sh = symHandles.get(v);
    if (sh !== undefined) return sh;
    throw new Error(`irToBitcode: unresolved symbol @${symName}`);
  }
  if (k === O_BLOB) {
    throw new Error(
      "irToBitcode: constant aggregate blob operands are not supported",
    );
  }
  throw new Error(`irToBitcode: unsupported operand kind ${k}`);
}

function emitParsedIrFunc(
  ir: Ref<Ir>,
  m: Mut<BitcodeModuleBuilder>,
  pf: Ref<Func>,
  fnIdx: usize,
  typeCache: Mut<Map<i64, i64>>,
  symHandles: Ref<Map<i64, i64>>,
): void throws Error {
  // Create all basic blocks up front.
  for (let bi: usize = 0; bi < pf.bfirst.length; bi++) {
    m.functions[fnIdx]!.newBlock(`bb${bi}`);
  }

  // Map IR local value IDs -> BitcodeFunctionBuilder handles.
  let valMap = new Map<i64, i64>();
  for (let p: usize = 0; p < pf.params.length; p++) {
    valMap.set(pf.params[p]!, m.functions[fnIdx]!.param(p as i64));
  }

  // Track PHI nodes to populate incoming edges after all instructions are emitted.
  let phiInstIndices: usize[] = [];
  let phiHandles: i64[] = [];

  for (let bi: usize = 0; bi < pf.bfirst.length; bi++) {
    m.functions[fnIdx]!.positionAt(bi as i64);
    const start = pf.bfirst[bi]! as usize;
    const count = pf.bcount[bi]! as usize;
    for (let off: usize = 0; off < count; off++) {
      const ii = start + off;
      const op = pf.iop[ii]!;
      const ty = pf.ity[ii]!;
      const res = pf.ires[ii]!;
      const aux = pf.iaux[ii]!;
      const aux2 = pf.iaux2[ii]!;
      const first = pf.ifirst[ii]! as usize;
      const cnt = pf.icount[ii]! as usize;
      let outHandle: i64 = -1;

      if (op === I_BINARY) {
        const bcTy = mapIrType(ir, m, ty, typeCache);
        const lhs = irOperandHandle(ir, m, pf, fnIdx, typeCache, symHandles, valMap, first);
        const rhs = irOperandHandle(ir, m, pf, fnIdx, typeCache, symHandles, valMap, first + 1);
        outHandle = m.functions[fnIdx]!.binop(irBinopToBc(aux), bcTy, lhs, rhs);
      } else if (op === I_FNEG) {
        const bcTy = mapIrType(ir, m, ty, typeCache);
        const vH = irOperandHandle(ir, m, pf, fnIdx, typeCache, symHandles, valMap, first);
        outHandle = m.functions[fnIdx]!.fneg(bcTy, vH);
      } else if (op === I_ICMP || op === I_FCMP) {
        const lhs = irOperandHandle(ir, m, pf, fnIdx, typeCache, symHandles, valMap, first);
        const rhs = irOperandHandle(ir, m, pf, fnIdx, typeCache, symHandles, valMap, first + 1);
        outHandle = m.functions[fnIdx]!.icmp(irPredToBc(aux), lhs, rhs);
      } else if (op === I_CAST) {
        const destTy = mapIrType(ir, m, ty, typeCache);
        const srcKind = ir.tk[pf.ot[first]! as usize]!;
        const dstKind = ir.tk[ty as usize]!;
        const vH = irOperandHandle(ir, m, pf, fnIdx, typeCache, symHandles, valMap, first);
        outHandle = m.functions[fnIdx]!.cast(irCastToBc(aux, srcKind, dstKind), vH, destTy);
      } else if (op === I_ALLOCA) {
        const elemTy = mapIrType(ir, m, aux2, typeCache);
        outHandle = m.functions[fnIdx]!.alloca(elemTy, 0);
      } else if (op === I_LOAD) {
        if (aux === 1) {
          throw new Error("irToBitcode: atomic load is not supported");
        }
        const destTy = mapIrType(ir, m, ty, typeCache);
        const ptrH = irOperandHandle(ir, m, pf, fnIdx, typeCache, symHandles, valMap, first);
        outHandle = m.functions[fnIdx]!.load(destTy, ptrH, 0, false);
      } else if (op === I_STORE) {
        if (aux === 1) {
          throw new Error("irToBitcode: atomic store is not supported");
        }
        const valH = irOperandHandle(ir, m, pf, fnIdx, typeCache, symHandles, valMap, first);
        const ptrH = irOperandHandle(ir, m, pf, fnIdx, typeCache, symHandles, valMap, first + 1);
        m.functions[fnIdx]!.store(valH, ptrH, 0, false);
      } else if (op === I_GEP) {
        const srcElemTy = mapIrType(ir, m, aux2, typeCache);
        const ptrH = irOperandHandle(ir, m, pf, fnIdx, typeCache, symHandles, valMap, first);
        let idxs: i64[] = [];
        for (let k: usize = 1; k < cnt; k++)
          idxs.push(irOperandHandle(ir, m, pf, fnIdx, typeCache, symHandles, valMap, first + k));
        outHandle = m.functions[fnIdx]!.gep(srcElemTy, ptrH, idxs, true);
      } else if (op === I_EXTRACT) {
        const resTy = mapIrType(ir, m, ty, typeCache);
        const aggH = irOperandHandle(ir, m, pf, fnIdx, typeCache, symHandles, valMap, first);
        let idxs: i64[] = [];
        for (let k: usize = 1; k < cnt; k++) idxs.push(pf.ov[first + k]!);
        outHandle = m.functions[fnIdx]!.extractValue(aggH, resTy, idxs);
      } else if (op === I_INSERT) {
        const aggTy = mapIrType(ir, m, ty, typeCache);
        const aggH = irOperandHandle(ir, m, pf, fnIdx, typeCache, symHandles, valMap, first);
        const eltH = irOperandHandle(ir, m, pf, fnIdx, typeCache, symHandles, valMap, first + 1);
        let idxs: i64[] = [];
        for (let k: usize = 2; k < cnt; k++) idxs.push(pf.ov[first + k]!);
        outHandle = m.functions[fnIdx]!.insertValue(aggH, eltH, aggTy, idxs);
      } else if (op === I_SELECT) {
        const bcTy = mapIrType(ir, m, ty, typeCache);
        const condH = irOperandHandle(ir, m, pf, fnIdx, typeCache, symHandles, valMap, first);
        const trueH = irOperandHandle(ir, m, pf, fnIdx, typeCache, symHandles, valMap, first + 1);
        const falseH = irOperandHandle(ir, m, pf, fnIdx, typeCache, symHandles, valMap, first + 2);
        outHandle = m.functions[fnIdx]!.select(condH, trueH, falseH, bcTy);
      } else if (op === I_PHI) {
        const bcTy = mapIrType(ir, m, ty, typeCache);
        outHandle = m.functions[fnIdx]!.phi(bcTy, [], []);
        phiInstIndices.push(ii);
        phiHandles.push(outHandle);
      } else if (op === I_CALL) {
        const retTy = mapIrType(ir, m, ty, typeCache);
        const calleeH = irOperandHandle(ir, m, pf, fnIdx, typeCache, symHandles, valMap, first);
        let args: i64[] = [];
        let argTys: i64[] = [];
        const fixedArgs = aux2;
        const isVarArg = fixedArgs >= 0;
        const sigCount: usize = isVarArg ? (fixedArgs as usize) : cnt - 1;
        for (let k: usize = 1; k < cnt; k++) {
          args.push(irOperandHandle(ir, m, pf, fnIdx, typeCache, symHandles, valMap, first + k));
          if (k - 1 < sigCount) {
            argTys.push(mapIrType(ir, m, pf.ot[first + k]!, typeCache));
          }
        }
        const fnTy = m.funcType(retTy, argTys, isVarArg);
        outHandle = m.functions[fnIdx]!.call(
          fnTy,
          ty === T_VOID,
          calleeH,
          args,
        );
      } else if (op === I_BR) {
        m.functions[fnIdx]!.br(pf.ov[first]!);
      } else if (op === I_CONDBR) {
        const condH = irOperandHandle(ir, m, pf, fnIdx, typeCache, symHandles, valMap, first);
        const trueBb = pf.ov[first + 1]!;
        const falseBb = pf.ov[first + 2]!;
        m.functions[fnIdx]!.condBr(condH, trueBb, falseBb);
      } else if (op === I_SWITCH) {
        const condTy = mapIrType(ir, m, pf.ot[first]!, typeCache);
        const condH = irOperandHandle(ir, m, pf, fnIdx, typeCache, symHandles, valMap, first);
        const defBb = pf.ov[first + 1]!;
        let cVals: i64[] = [];
        let cBbs: i64[] = [];
        let k: usize = 2;
        while (k + 1 < cnt) {
          cVals.push(irOperandHandle(ir, m, pf, fnIdx, typeCache, symHandles, valMap, first + k));
          cBbs.push(pf.ov[first + k + 1]!);
          k = k + 2;
        }
        m.functions[fnIdx]!.switchInst(condTy, condH, defBb, cVals, cBbs);
      } else if (op === I_RET) {
        if (cnt === 0) m.functions[fnIdx]!.retVoid();
        else {
          const retH = irOperandHandle(ir, m, pf, fnIdx, typeCache, symHandles, valMap, first);
          m.functions[fnIdx]!.ret(retH);
        }
      } else if (op === I_UNREACHABLE) {
        m.functions[fnIdx]!.unreachable();
      } else {
        throw new Error(`irToBitcode: unsupported IR opcode ${op}`);
      }

      if (res >= 0 && outHandle !== -1) {
        valMap.set(res, outHandle);
      }
    }
  }

  // Patch all PHI incoming edges now that every instruction handle is in valMap.
  for (let pi: usize = 0; pi < phiInstIndices.length; pi++) {
    const ii = phiInstIndices[pi]!;
    const ph = phiHandles[pi]!;
    const first = pf.ifirst[ii]! as usize;
    const cnt = pf.icount[ii]! as usize;
    let k: usize = 0;
    while (k + 1 < cnt) {
      const vH = irOperandHandle(ir, m, pf, fnIdx, typeCache, symHandles, valMap, first + k);
      const bb = pf.ov[first + k + 1]!;
      m.functions[fnIdx]!.addPhiIncoming(ph, vH, bb);
      k = k + 2;
    }
  }
}
