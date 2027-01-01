// The native backend's x86-64 code: each function the IR reader reads lowered to System V AMD64
// machine code with a fixed frame pointer (`push rbp; mov rbp, rsp`) and 16-byte aligned stack at
// every call site. Every local value lives in a frame slot addressed off `rbp`, and operations
// run through scratch registers (`rax`, `rcx`, `rdx`, `r10`, `r11`, `xmm8`, `xmm9`). Calls follow
// System V AMD64 ABI (integer args in `rdi, rsi, rdx, rcx, r8, r9`, float args in `xmm0..xmm7`,
// returns in `rax`/`rdx`/`xmm0`/`xmm1` or via hidden `sret` pointer in `rdi`). Invokes record
// call sites and build GCC LSDA tables for DWARF `.eh_frame` unwinding.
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
  B_XOR,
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
  F_TRUE,
  F_UEQ,
  F_UGE,
  F_UGT,
  F_ULE,
  F_ULT,
  F_UNE,
  F_UNO,
  I_ALLOCA,
  I_BINARY,
  I_BR,
  I_CALL,
  I_CAST,
  I_CONDBR,
  I_EXTRACT,
  I_FCMP,
  I_FENCE,
  I_FNEG,
  I_GEP,
  I_ICMP,
  I_INSERT,
  I_INVOKE,
  I_LANDINGPAD,
  I_LOAD,
  I_PHI,
  I_RESUME,
  I_RET,
  I_SELECT,
  I_STORE,
  I_SWITCH,
  I_UNREACHABLE,
  Ir,
  K_ARRAY,
  K_DOUBLE,
  K_FLOAT,
  K_STRUCT,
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
  refuse,
  T_I128,
  T_VOID,
  V_ALLOCA,
} from "./irread.fsh";

// General-purpose registers.
const RAX: i64 = 0;
const RCX: i64 = 1;
const RDX: i64 = 2;
const RBX: i64 = 3;
const RSP: i64 = 4;
const RBP: i64 = 5;
const RSI: i64 = 6;
const RDI: i64 = 7;
const R8: i64 = 8;
const R9: i64 = 9;
const R10: i64 = 10;
const R11: i64 = 11;

// System V AMD64 integer argument registers.
const ARG_GPRS: i64[] = [RDI, RSI, RDX, RCX, R8, R9];

// XMM scratch registers (caller-saved).
const XMM0: i64 = 0;
const XMM1: i64 = 1;
const XMM8: i64 = 8;
const XMM9: i64 = 9;

// x86-64 condition codes.
const CC_B: i64 = 2;
const CC_AE: i64 = 3;
const CC_E: i64 = 4;
const CC_NE: i64 = 5;
const CC_BE: i64 = 6;
const CC_A: i64 = 7;
const CC_P: i64 = 10;
const CC_NP: i64 = 11;
const CC_L: i64 = 12;
const CC_GE: i64 = 13;
const CC_LE: i64 = 14;
const CC_G: i64 = 15;

// Abstract relocation kinds emitted in `.text`, translated by the ELF and Mach-O writers.
export const X64_RELOC_CALL32: i64 = 1;
export const X64_RELOC_PC32: i64 = 2;
export const X64_RELOC_GOTPCREL: i64 = 3;

// Lowered x86-64 code for one translation unit.
export class X64Code {
  bytes: u8[] = [];
  relAt: i64[] = [];
  relSym: i64[] = [];
  relType: i64[] = [];
  funcSym: i64[] = [];
  funcStart: i64[] = [];
  funcLength: i64[] = [];
  funcLsda: i64[] = [];
  // Bitmask of callee-saved GPRs pushed after `mov rbp, rsp`:
  // bit 0 = rbx (DWARF 3), 1 = r12 (12), 2 = r13 (13), 3 = r14 (14), 4 = r15 (15).
  funcSavedRegs: i64[] = [];
  lsda: u8[] = [];
}

// Eightbyte classification for System V AMD64 aggregate passing/returning.
const CLS_NONE: i64 = 0;
const CLS_INT: i64 = 1;
const CLS_SSE: i64 = 2;

export class X64Lowering {
  ir: Ir;
  code: X64Code = new X64Code();
  // Frame slot offsets (positive bytes below `rbp`: addressed as `[rbp - slot]`).
  slot: i64[] = [];
  shadow: i64[] = [];
  frameSize: i64 = 0;
  outgoing: i64 = 0;
  sretSlot: i64 = -1;
  discardSretSlot: i64 = -1;
  aggScratchSlot: i64 = -1;
  start: i64 = 0;
  labelAt: i64[] = [];
  fixAt: i64[] = [];
  fixLabel: i64[] = [];
  siteStart: i64[] = [];
  siteLen: i64[] = [];
  siteLabel: i64[] = [];
  phiFirst: i64[] = [];
  phiCount: i64[] = [];
  current: i64 = -1;

  constructor(ir: Ir) {
    this.ir = ir;
  }

  // ---- byte emission

  b(this: Mut<this>, v: i64): void {
    this.code.bytes.push((v & 255) as u8);
  }

  u32(this: Mut<this>, v: i64): void {
    this.b(v);
    this.b(v >> 8);
    this.b(v >> 16);
    this.b(v >> 24);
  }

  u64(this: Mut<this>, v: i64): void {
    this.u32(v);
    this.u32(v >> 32);
  }

  here(): i64 {
    return this.code.bytes.length as i64;
  }

  patch32(this: Mut<this>, at: i64, v: i64): void {
    this.code.bytes[at as usize] = (v & 255) as u8;
    this.code.bytes[(at + 1) as usize] = ((v >> 8) & 255) as u8;
    this.code.bytes[(at + 2) as usize] = ((v >> 16) & 255) as u8;
    this.code.bytes[(at + 3) as usize] = ((v >> 24) & 255) as u8;
  }

  reloc(this: Mut<this>, sym: i64, type: i64): void {
    this.code.relAt.push(this.here());
    this.code.relSym.push(sym);
    this.code.relType.push(type);
  }

  rex(
    this: Mut<this>,
    w: boolean,
    r: i64,
    x: i64,
    base: i64,
    force: boolean = false,
  ): void {
    const bits: i64 =
      (w ? 8 : 0) |
      (((r >> 3) & 1) << 2) |
      (((x >> 3) & 1) << 1) |
      ((base >> 3) & 1);
    if (bits !== 0 || force) this.b(0x40 | bits);
  }

  modrm(this: Mut<this>, mod: i64, reg: i64, rm: i64): void {
    this.b(((mod & 3) << 6) | ((reg & 7) << 3) | (rm & 7));
  }

  // Emits ModRM + optional SIB + displacement for `[base + disp]`.
  memOp(this: Mut<this>, reg: i64, base: i64, disp: i64): void {
    const lo = base & 7;
    if (disp === 0 && lo !== 5) {
      this.modrm(0, reg, lo);
      if (lo === 4) this.b(0x24);
    } else if (disp >= -128 && disp <= 127) {
      this.modrm(1, reg, lo);
      if (lo === 4) this.b(0x24);
      this.b(disp);
    } else {
      this.modrm(2, reg, lo);
      if (lo === 4) this.b(0x24);
      this.u32(disp);
    }
  }

  // ---- x86-64 instructions

  pushReg(this: Mut<this>, r: i64): void {
    if (r >= 8) this.b(0x41);
    this.b(0x50 | (r & 7));
  }

  popReg(this: Mut<this>, r: i64): void {
    if (r >= 8) this.b(0x41);
    this.b(0x58 | (r & 7));
  }

  ret(this: Mut<this>): void {
    this.b(0xc3);
  }

  movRR(this: Mut<this>, dst: i64, src: i64): void {
    if (dst === src) return;
    this.rex(true, src, 0, dst);
    this.b(0x89);
    this.modrm(3, src, dst);
  }

  movRR32(this: Mut<this>, dst: i64, src: i64): void {
    this.rex(false, src, 0, dst);
    this.b(0x89);
    this.modrm(3, src, dst);
  }

  movImm64(this: Mut<this>, dst: i64, imm: i64): void {
    if (imm === 0) {
      // xor dst32, dst32 zero-extends to 64 bits.
      this.rex(false, dst, 0, dst);
      this.b(0x31);
      this.modrm(3, dst, dst);
      return;
    }
    if (imm >= 0 && imm <= 0x7fffffff) {
      // mov r32, imm32 zero-extends to 64 bits.
      this.rex(false, 0, 0, dst);
      this.b(0xb8 | (dst & 7));
      this.u32(imm);
      return;
    }
    this.rex(true, 0, 0, dst);
    this.b(0xb8 | (dst & 7));
    this.u64(imm);
  }

  movLoad64(this: Mut<this>, dst: i64, base: i64, disp: i64): void {
    this.rex(true, dst, 0, base);
    this.b(0x8b);
    this.memOp(dst, base, disp);
  }

  movStore64(this: Mut<this>, base: i64, disp: i64, src: i64): void {
    this.rex(true, src, 0, base);
    this.b(0x89);
    this.memOp(src, base, disp);
  }

  movLoad32(this: Mut<this>, dst: i64, base: i64, disp: i64): void {
    this.rex(false, dst, 0, base);
    this.b(0x8b);
    this.memOp(dst, base, disp);
  }

  movStore32(this: Mut<this>, base: i64, disp: i64, src: i64): void {
    this.rex(false, src, 0, base);
    this.b(0x89);
    this.memOp(src, base, disp);
  }

  movLoad16Z(this: Mut<this>, dst: i64, base: i64, disp: i64): void {
    this.rex(false, dst, 0, base);
    this.b(0x0f);
    this.b(0xb7);
    this.memOp(dst, base, disp);
  }

  movStore16(this: Mut<this>, base: i64, disp: i64, src: i64): void {
    this.b(0x66);
    this.rex(false, src, 0, base);
    this.b(0x89);
    this.memOp(src, base, disp);
  }

  movLoad8Z(this: Mut<this>, dst: i64, base: i64, disp: i64): void {
    this.rex(false, dst, 0, base);
    this.b(0x0f);
    this.b(0xb6);
    this.memOp(dst, base, disp);
  }

  movStore8(this: Mut<this>, base: i64, disp: i64, src: i64): void {
    this.rex(false, src, 0, base, src >= 4);
    this.b(0x88);
    this.memOp(src, base, disp);
  }

  leaMem(this: Mut<this>, dst: i64, base: i64, disp: i64): void {
    this.rex(true, dst, 0, base);
    this.b(0x8d);
    this.memOp(dst, base, disp);
  }

  // `lea dst, [rip + sym]` (local/defined symbol) or `mov dst, [rip + sym@GOTPCREL]` (external).
  symbolAddr(this: Mut<this>, dst: i64, sym: i64): void {
    if (this.ir.symTls[sym as usize]!)
      refuse("thread-local globals on x86-64");
    if (this.ir.symDefined[sym as usize]! && !this.ir.symWeak[sym as usize]!) {
      this.rex(true, dst, 0, 0);
      this.b(0x8d);
      this.modrm(0, dst, 5);
      this.reloc(sym, X64_RELOC_PC32);
      this.u32(0);
      return;
    }
    this.rex(true, dst, 0, 0);
    this.b(0x8b);
    this.modrm(0, dst, 5);
    this.reloc(sym, X64_RELOC_GOTPCREL);
    this.u32(0);
  }

  aluRR(this: Mut<this>, op: i64, dst: i64, src: i64): void {
    this.rex(true, src, 0, dst);
    this.b(op);
    this.modrm(3, src, dst);
  }

  aluImm(this: Mut<this>, ext: i64, dst: i64, imm: i64): void {
    if (imm >= -128 && imm <= 127) {
      this.rex(true, 0, 0, dst);
      this.b(0x83);
      this.modrm(3, ext, dst);
      this.b(imm);
      return;
    }
    this.rex(true, 0, 0, dst);
    this.b(0x81);
    this.modrm(3, ext, dst);
    this.u32(imm);
  }

  addRR(this: Mut<this>, dst: i64, src: i64): void {
    this.aluRR(0x01, dst, src);
  }

  subRR(this: Mut<this>, dst: i64, src: i64): void {
    this.aluRR(0x29, dst, src);
  }

  andRR(this: Mut<this>, dst: i64, src: i64): void {
    this.aluRR(0x21, dst, src);
  }

  orRR(this: Mut<this>, dst: i64, src: i64): void {
    this.aluRR(0x09, dst, src);
  }

  xorRR(this: Mut<this>, dst: i64, src: i64): void {
    this.aluRR(0x31, dst, src);
  }

  cmpRR(this: Mut<this>, a: i64, b: i64): void {
    this.aluRR(0x39, a, b);
  }

  testRR(this: Mut<this>, a: i64, b: i64): void {
    this.rex(true, b, 0, a);
    this.b(0x85);
    this.modrm(3, b, a);
  }

  imulRR(this: Mut<this>, dst: i64, src: i64): void {
    this.rex(true, dst, 0, src);
    this.b(0x0f);
    this.b(0xaf);
    this.modrm(3, dst, src);
  }

  cqo(this: Mut<this>): void {
    this.b(0x48);
    this.b(0x99);
  }

  idivR(this: Mut<this>, src: i64): void {
    this.rex(true, 0, 0, src);
    this.b(0xf7);
    this.modrm(3, 7, src);
  }

  divR(this: Mut<this>, src: i64): void {
    this.rex(true, 0, 0, src);
    this.b(0xf7);
    this.modrm(3, 6, src);
  }

  shiftCL(this: Mut<this>, ext: i64, dst: i64, w64: boolean): void {
    this.rex(w64, 0, 0, dst);
    this.b(0xd3);
    this.modrm(3, ext, dst);
  }

  shiftImm(this: Mut<this>, ext: i64, dst: i64, imm: i64): void {
    this.rex(true, 0, 0, dst);
    this.b(0xc1);
    this.modrm(3, ext, dst);
    this.b(imm & 63);
  }

  setcc(this: Mut<this>, cc: i64, dst: i64): void {
    this.rex(false, 0, 0, dst, dst >= 4);
    this.b(0x0f);
    this.b(0x90 | (cc & 15));
    this.modrm(3, 0, dst);
    // Zero-extend byte to 64 bits.
    this.rex(false, dst, 0, dst, dst >= 4);
    this.b(0x0f);
    this.b(0xb6);
    this.modrm(3, dst, dst);
  }

  movzx8(this: Mut<this>, dst: i64, src: i64): void {
    this.rex(false, dst, 0, src, src >= 4);
    this.b(0x0f);
    this.b(0xb6);
    this.modrm(3, dst, src);
  }

  movzx16(this: Mut<this>, dst: i64, src: i64): void {
    this.rex(false, dst, 0, src);
    this.b(0x0f);
    this.b(0xb7);
    this.modrm(3, dst, src);
  }

  movsx8(this: Mut<this>, dst: i64, src: i64): void {
    this.rex(true, dst, 0, src);
    this.b(0x0f);
    this.b(0xbe);
    this.modrm(3, dst, src);
  }

  movsx16(this: Mut<this>, dst: i64, src: i64): void {
    this.rex(true, dst, 0, src);
    this.b(0x0f);
    this.b(0xbf);
    this.modrm(3, dst, src);
  }

  movsxd(this: Mut<this>, dst: i64, src: i64): void {
    this.rex(true, dst, 0, src);
    this.b(0x63);
    this.modrm(3, dst, src);
  }

  // ---- SSE2 scalar float/double instructions

  movqFromGpr(this: Mut<this>, xmm: i64, gpr: i64): void {
    this.b(0x66);
    this.rex(true, xmm, 0, gpr);
    this.b(0x0f);
    this.b(0x6e);
    this.modrm(3, xmm, gpr);
  }

  movqToGpr(this: Mut<this>, gpr: i64, xmm: i64): void {
    this.b(0x66);
    this.rex(true, xmm, 0, gpr);
    this.b(0x0f);
    this.b(0x7e);
    this.modrm(3, xmm, gpr);
  }

  movdFromGpr(this: Mut<this>, xmm: i64, gpr: i64): void {
    this.b(0x66);
    this.rex(false, xmm, 0, gpr);
    this.b(0x0f);
    this.b(0x6e);
    this.modrm(3, xmm, gpr);
  }

  movdToGpr(this: Mut<this>, gpr: i64, xmm: i64): void {
    this.b(0x66);
    this.rex(false, xmm, 0, gpr);
    this.b(0x0f);
    this.b(0x7e);
    this.modrm(3, xmm, gpr);
  }

  sseBin(this: Mut<this>, single: boolean, op: i64, dst: i64, src: i64): void {
    this.b(single ? 0xf3 : 0xf2);
    this.rex(false, dst, 0, src);
    this.b(0x0f);
    this.b(op);
    this.modrm(3, dst, src);
  }

  ucomi(this: Mut<this>, single: boolean, a: i64, b: i64): void {
    if (!single) this.b(0x66);
    this.rex(false, a, 0, b);
    this.b(0x0f);
    this.b(0x2e);
    this.modrm(3, a, b);
  }

  cvtsi2fp(this: Mut<this>, single: boolean, xmm: i64, gpr: i64): void {
    this.b(single ? 0xf3 : 0xf2);
    this.rex(true, xmm, 0, gpr);
    this.b(0x0f);
    this.b(0x2a);
    this.modrm(3, xmm, gpr);
  }

  cvttfp2si(this: Mut<this>, single: boolean, gpr: i64, xmm: i64): void {
    this.b(single ? 0xf3 : 0xf2);
    this.rex(true, gpr, 0, xmm);
    this.b(0x0f);
    this.b(0x2c);
    this.modrm(3, gpr, xmm);
  }

  cvtss2sd(this: Mut<this>, dst: i64, src: i64): void {
    this.b(0xf3);
    this.rex(false, dst, 0, src);
    this.b(0x0f);
    this.b(0x5a);
    this.modrm(3, dst, src);
  }

  cvtsd2ss(this: Mut<this>, dst: i64, src: i64): void {
    this.b(0xf2);
    this.rex(false, dst, 0, src);
    this.b(0x0f);
    this.b(0x5a);
    this.modrm(3, dst, src);
  }

  // ---- branches & calls

  newLabel(this: Mut<this>): i64 {
    this.labelAt.push(-1);
    return (this.labelAt.length - 1) as i64;
  }

  bind(this: Mut<this>, l: i64): void {
    this.labelAt[l as usize] = this.here();
  }

  jmpLabel(this: Mut<this>, l: i64): void {
    this.b(0xe9);
    this.fixAt.push(this.here());
    this.fixLabel.push(l);
    this.u32(0);
  }

  jccLabel(this: Mut<this>, cc: i64, l: i64): void {
    this.b(0x0f);
    this.b(0x80 | (cc & 15));
    this.fixAt.push(this.here());
    this.fixLabel.push(l);
    this.u32(0);
  }

  callSym(this: Mut<this>, sym: i64): void {
    this.b(0xe8);
    this.reloc(sym, X64_RELOC_CALL32);
    this.u32(0);
  }

  callNamed(this: Mut<this>, name: string): void {
    const sym = this.ir.symbolNamed(name);
    this.callSym(sym);
  }

  callReg(this: Mut<this>, r: i64): void {
    if (r >= 8) this.b(0x41);
    this.b(0xff);
    this.modrm(3, 2, r);
  }

  // ---- types & operands

  kind(t: i64): i64 {
    return this.ir.tk[t as usize]!;
  }

  size(t: i64): i64 {
    return this.ir.tsize[t as usize]!;
  }

  bits(t: i64): i64 {
    return this.ir.tbits[t as usize]!;
  }

  isFloat(t: i64): boolean {
    const k = this.kind(t);
    return k === K_FLOAT || k === K_DOUBLE;
  }

  isAgg(t: i64): boolean {
    const k = this.kind(t);
    return k === K_STRUCT || k === K_ARRAY;
  }

  opKind(o: i64): i64 {
    return this.ir.f.ok[o as usize]!;
  }

  opType(o: i64): i64 {
    return this.ir.f.ot[o as usize]!;
  }

  opValue(o: i64): i64 {
    return this.ir.f.ov[o as usize]!;
  }

  opExtra(o: i64): i64 {
    return this.ir.f.ox[o as usize]!;
  }

  slotOf(v: i64): i64 {
    const s = this.slot[v as usize]!;
    if (s <= 0) refuse("a value with no frame slot");
    return s;
  }

  allocSlot(this: Mut<this>, bytes: i64, align: i64): i64 {
    const a = align < 8 ? 8 : align;
    const sz = bytes < 8 ? 8 : bytes;
    this.frameSize = ((this.frameSize + sz + a - 1) / a) * a;
    return this.frameSize;
  }

  // ---- masking / extension

  zeroExtend(this: Mut<this>, r: i64, bits: i64): void {
    if (bits >= 64) return;
    if (bits === 32) {
      this.movRR32(r, r);
      return;
    }
    if (bits === 16) {
      this.movzx16(r, r);
      return;
    }
    if (bits === 8) {
      this.movzx8(r, r);
      return;
    }
    if (bits === 1) {
      this.aluImm(4, r, 1);
      return;
    }
    const shift = 64 - bits;
    this.shiftImm(4, r, shift);
    this.shiftImm(5, r, shift);
  }

  signExtend(this: Mut<this>, r: i64, bits: i64): void {
    if (bits >= 64) return;
    if (bits === 32) {
      this.movsxd(r, r);
      return;
    }
    if (bits === 16) {
      this.movsx16(r, r);
      return;
    }
    if (bits === 8) {
      this.movsx8(r, r);
      return;
    }
    const shift = 64 - bits;
    this.shiftImm(4, r, shift);
    this.shiftImm(7, r, shift);
  }

  // ---- loading/storing operands

  loadScalar(this: Mut<this>, o: i64, dst: i64): void {
    const t = this.opType(o);
    if (t === T_I128 || this.isAgg(t))
      refuse("an i128 or aggregate where a 64-bit scalar was expected");
    const k = this.opKind(o);
    if (k === O_LOCAL) {
      const v = this.opValue(o);
      if (this.ir.f.vkind[v as usize]! === V_ALLOCA) {
        this.leaMem(dst, RBP, -this.slotOf(v));
      } else {
        this.movLoad64(dst, RBP, -this.slotOf(v));
      }
      return;
    }
    if (k === O_INT) {
      this.movImm64(dst, this.opValue(o));
      return;
    }
    if (k === O_ZERO) {
      this.movImm64(dst, 0);
      return;
    }
    if (k === O_SYM) {
      this.symbolAddr(dst, this.opValue(o));
      const add = this.opExtra(o);
      if (add !== 0) {
        if (add >= -2147483648 && add <= 2147483647) {
          this.aluImm(0, dst, add);
        } else {
          const tmp = dst === R11 ? R10 : R11;
          this.movImm64(tmp, add);
          this.addRR(dst, tmp);
        }
      }
      return;
    }
    refuse("a constant aggregate where a scalar was expected");
  }

  loadFloat(this: Mut<this>, o: i64, xmm: i64): void {
    const single = this.kind(this.opType(o)) === K_FLOAT;
    this.loadScalar(o, RAX);
    if (single) this.movdFromGpr(xmm, RAX);
    else this.movqFromGpr(xmm, RAX);
  }

  storeFloat(this: Mut<this>, v: i64, xmm: i64, single: boolean): void {
    if (single) this.movdToGpr(RAX, xmm);
    else this.movqToGpr(RAX, xmm);
    this.movStore64(RBP, -this.slotOf(v), RAX);
  }

  loadPair(this: Mut<this>, o: i64, lo: i64, hi: i64): void {
    const k = this.opKind(o);
    if (k === O_LOCAL) {
      const s = this.slotOf(this.opValue(o));
      this.movLoad64(lo, RBP, -s);
      this.movLoad64(hi, RBP, -s + 8);
      return;
    }
    if (k === O_INT) {
      this.movImm64(lo, this.opValue(o));
      this.movImm64(hi, this.opExtra(o));
      return;
    }
    if (k === O_ZERO) {
      this.movImm64(lo, 0);
      this.movImm64(hi, 0);
      return;
    }
    refuse("unsupported i128 operand");
  }

  storePair(this: Mut<this>, v: i64, lo: i64, hi: i64): void {
    const s = this.slotOf(v);
    this.movStore64(RBP, -s, lo);
    this.movStore64(RBP, -s + 8, hi);
  }

  // Copies `bytes` from `[srcBase + srcDisp]` to `[dstBase + dstDisp]`, clobbering RAX, RCX, RDX, R10, R11.
  copyMem(
    this: Mut<this>,
    dstBase: i64,
    dstDisp: i64,
    srcBase: i64,
    srcDisp: i64,
    bytes: i64,
  ): void {
    if (bytes <= 0) return;
    let off: i64 = 0;
    while (off + 8 <= bytes) {
      this.movLoad64(R10, srcBase, srcDisp + off);
      this.movStore64(dstBase, dstDisp + off, R10);
      off += 8;
    }
    while (off + 4 <= bytes) {
      this.movLoad32(R10, srcBase, srcDisp + off);
      this.movStore32(dstBase, dstDisp + off, R10);
      off += 4;
    }
    while (off < bytes) {
      this.movLoad8Z(R10, srcBase, srcDisp + off);
      this.movStore8(dstBase, dstDisp + off, R10);
      off += 1;
    }
  }

  zeroMem(this: Mut<this>, base: i64, disp: i64, bytes: i64): void {
    if (bytes <= 0) return;
    this.movImm64(R10, 0);
    let off: i64 = 0;
    while (off + 8 <= bytes) {
      this.movStore64(base, disp + off, R10);
      off += 8;
    }
    while (off + 4 <= bytes) {
      this.movStore32(base, disp + off, R10);
      off += 4;
    }
    while (off < bytes) {
      this.movStore8(base, disp + off, R10);
      off += 1;
    }
  }

  // Copies an aggregate or blob operand into `[dstBase + dstDisp]`.
  storeAggOperand(
    this: Mut<this>,
    o: i64,
    dstBase: i64,
    dstDisp: i64,
  ): void {
    const t = this.opType(o);
    const bytes = this.size(t);
    const k = this.opKind(o);
    if (k === O_LOCAL) {
      const s = this.slotOf(this.opValue(o));
      this.copyMem(dstBase, dstDisp, RBP, -s, bytes);
      return;
    }
    if (k === O_ZERO) {
      this.zeroMem(dstBase, dstDisp, bytes);
      return;
    }
    if (k === O_BLOB) {
      const b = this.opValue(o);
      const first = this.ir.f.blobFirst[b as usize]!;
      const len = this.ir.f.blobLen[b as usize]!;
      for (let i: i64 = 0; i < len; i++) {
        this.movImm64(R10, this.ir.f.blobData[(first + i) as usize]! as i64);
        this.movStore8(dstBase, dstDisp + i, R10);
      }
      const rFirst = this.ir.f.blobRelFirst[b as usize]!;
      const rCount = this.ir.f.blobRelCount[b as usize]!;
      for (let k2: i64 = 0; k2 < rCount; k2++) {
        const idx = (rFirst + k2) as usize;
        const off = this.ir.f.relOff[idx]!;
        const sym = this.ir.f.relSym[idx]!;
        const add = this.ir.f.relAdd[idx]!;
        this.symbolAddr(R10, sym);
        if (add !== 0) {
          this.movImm64(R11, add);
          this.addRR(R10, R11);
        }
        this.movStore64(dstBase, dstDisp + off, R10);
      }
      return;
    }
    refuse("unsupported aggregate operand");
  }

  // ---- System V AMD64 aggregate classification (for <= 16 byte structs/arrays)

  classifyAgg(t: i64): i64[] {
    const sz = this.size(t);
    if (sz === 0 || sz > 16) return [];
    let classes: i64[] = sz <= 8 ? [CLS_NONE] : [CLS_NONE, CLS_NONE];
    if (!this.classifyRec(t, 0, classes)) return [];
    return classes;
  }

  classifyRec(t: i64, off: i64, classes: Mut<i64[]>): boolean {
    const k = this.kind(t);
    if (k === K_STRUCT) {
      const first = this.ir.tfirst[t as usize]!;
      const count = this.ir.tcount[t as usize]!;
      for (let i: i64 = 0; i < count; i++) {
        const idx = (first + i) as usize;
        if (
          !this.classifyRec(
            this.ir.tfields[idx]!,
            off + this.ir.toffs[idx]!,
            classes,
          )
        )
          return false;
      }
      return true;
    }
    if (k === K_ARRAY) {
      const elem = this.ir.telem[t as usize]!;
      const count = this.ir.tcount[t as usize]!;
      const esz = this.size(elem);
      for (let i: i64 = 0; i < count; i++)
        if (!this.classifyRec(elem, off + i * esz, classes)) return false;
      return true;
    }
    const sz = this.size(t);
    // Unaligned fields (e.g. packed structs) or fields straddling an eightbyte go to MEMORY.
    if (sz > 1 && off % sz !== 0) return false;
    if (sz > 0 && t !== T_I128 && off / 8 !== (off + sz - 1) / 8) return false;
    const cls = k === K_FLOAT || k === K_DOUBLE ? CLS_SSE : CLS_INT;
    const eb = (off / 8) as usize;
    if (eb < classes.length) {
      if (classes[eb]! === CLS_NONE || classes[eb]! === cls) classes[eb] = cls;
      else classes[eb] = CLS_INT;
    }
    if (t === T_I128 && eb + 1 < classes.length) classes[eb + 1] = CLS_INT;
    return true;
  }

  returnsInMemory(t: i64): boolean {
    return this.isAgg(t) && this.size(t) > 0 && this.classifyAgg(t).length === 0;
  }

  // ---- unit & function lowering

  unit(this: Mut<this>, defines: Ref<usize[]>): void {
    for (const line of defines) {
      this.ir.func(line);
      this.func();
    }
  }

  func(this: Mut<this>): void {
    const n = this.ir.f.iop.length;
    const values = this.ir.f.vty.length;
    const blockCount = this.ir.f.bfirst.length;
    this.slot = new Array(values).fill(0 as i64);
    this.shadow = new Array(values).fill(0 as i64);
    this.labelAt = new Array(blockCount).fill(-1 as i64);
    this.fixAt = [];
    this.fixLabel = [];
    this.siteStart = [];
    this.siteLen = [];
    this.siteLabel = [];
    this.phiFirst = new Array(blockCount).fill(0 as i64);
    this.phiCount = new Array(blockCount).fill(0 as i64);
    this.frameSize = 0;
    this.outgoing = 0;
    this.sretSlot = -1;
    this.discardSretSlot = -1;
    this.aggScratchSlot = -1;

    // 1. Allocate frame slots for allocas and values.
    for (let v: usize = 0; v < values; v++) {
      if (this.ir.f.vkind[v]! === V_ALLOCA) continue;
      const t = this.ir.f.vty[v]!;
      if (t === T_VOID) continue;
      const sz = this.size(t);
      const al = this.ir.talign[t as usize]!;
      this.slot[v] = this.allocSlot(sz, al);
    }
    for (let i: usize = 0; i < n; i++) {
      if (this.ir.f.iop[i]! === I_ALLOCA) {
        const v = this.ir.f.ires[i]!;
        const ty = this.ir.f.iaux2[i]!;
        const countOp = this.ir.f.ifirst[i]!;
        if (this.ir.f.icount[i]! > 0 && this.opKind(countOp) !== O_INT)
          refuse("dynamic alloca on x86-64");
        const cnt = this.ir.f.icount[i]! > 0 ? this.opValue(countOp) : 1;
        const sz = this.size(ty) * cnt;
        const al = this.ir.talign[ty as usize]!;
        this.slot[v as usize] = this.allocSlot(sz < 1 ? 1 : sz, al);
      }
    }
    // Phi shadow slots.
    for (let b: usize = 0; b < blockCount; b++) {
      const first = this.ir.f.bfirst[b]!;
      if (first < 0) continue;
      const count = this.ir.f.bcount[b]!;
      let phis: i64 = 0;
      while (phis < count && this.ir.f.iop[(first + phis) as usize]! === I_PHI) {
        const r = this.ir.f.ires[(first + phis) as usize]!;
        if (r >= 0) {
          const t = this.ir.f.ity[(first + phis) as usize]!;
          this.shadow[r as usize] = this.allocSlot(
            this.size(t),
            this.ir.talign[t as usize]!,
          );
        }
        phis++;
      }
      this.phiFirst[b] = first;
      this.phiCount[b] = phis;
    }
    // Hidden sret slot if returning an aggregate > 16 bytes.
    if (this.returnsInMemory(this.ir.f.returns))
      this.sretSlot = this.allocSlot(8, 8);

    // Compute maximum outgoing stack bytes and pre-allocate any discarded sret / constant aggregate
    // scratch slots before freezing totalFrame for the prologue.
    let maxDiscardSretSize: i64 = 0;
    let maxDiscardSretAlign: i64 = 8;
    for (let i: usize = 0; i < n; i++) {
      const op = this.ir.f.iop[i]!;
      if (op !== I_CALL && op !== I_INVOKE) continue;
      const invoke = op === I_INVOKE;
      const o0 = this.ir.f.ifirst[i]!;
      const count = this.ir.f.icount[i]! - 1 - (invoke ? 2 : 0);
      const retTy = this.ir.f.ity[i]!;
      const hasSret = this.returnsInMemory(retTy);
      if (hasSret && this.ir.f.ires[i]! < 0) {
        const sz = this.size(retTy);
        const al = this.ir.talign[retTy as usize]!;
        if (sz > maxDiscardSretSize) maxDiscardSretSize = sz;
        if (al > maxDiscardSretAlign) maxDiscardSretAlign = al;
      }
      const need = this.callStackBytes(o0 + 1, count, hasSret);
      if (need > this.outgoing) this.outgoing = need;
    }
    if (maxDiscardSretSize > 0)
      this.discardSretSlot = this.allocSlot(
        maxDiscardSretSize,
        maxDiscardSretAlign,
      );
    this.aggScratchSlot = this.allocSlot(16, 16);
    // Align outgoing to 16 bytes and total frameSize to 16 bytes.
    this.outgoing = ((this.outgoing + 15) / 16) * 16;
    const totalFrame = ((this.frameSize + this.outgoing + 15) / 16) * 16;

    // 2. Align function start to 16 bytes with NOPs (0x90).
    while (this.code.bytes.length % 16 !== 0) this.b(0x90);
    this.start = this.here();

    // 3. Prologue: `push rbp; mov rbp, rsp; sub rsp, totalFrame`.
    this.pushReg(RBP);
    this.movRR(RBP, RSP);
    if (totalFrame > 0) this.aluImm(5, RSP, totalFrame);

    // 4. Save incoming parameters into their frame slots.
    this.storeParameters();

    // 5. Lower basic blocks in source order.
    let order: i64[] = [];
    for (let b: usize = 0; b < blockCount; b++)
      if (this.ir.f.bfirst[b]! >= 0) order.push(b as i64);
    order.sort(
      (a, c) => this.ir.f.bfirst[a as usize]! - this.ir.f.bfirst[c as usize]!,
    );
    for (const blk of order) {
      this.current = blk;
      this.bind(blk);
      const first = this.ir.f.bfirst[blk as usize]!;
      const count = this.ir.f.bcount[blk as usize]!;
      // Copy phi shadows into their destination slots.
      for (let k: i64 = 0; k < this.phiCount[blk as usize]!; k++) {
        const r = this.ir.f.ires[(first + k) as usize]!;
        if (r < 0) continue;
        const t = this.ir.f.ity[(first + k) as usize]!;
        const sh = this.shadow[r as usize]!;
        const sl = this.slotOf(r);
        this.copyMem(RBP, -sl, RBP, -sh, this.size(t));
      }
      for (
        let i = first + this.phiCount[blk as usize]!;
        i < first + count;
        i++
      ) {
        this.instruction(i);
      }
    }

    // 6. Patch branch displacements.
    for (let k: usize = 0; k < this.fixAt.length; k++) {
      const at = this.fixAt[k]!;
      const target = this.labelAt[this.fixLabel[k]! as usize]!;
      if (target < 0) refuse("a branch to a block that isn't there");
      this.patch32(at, target - (at + 4));
    }

    // 7. Record function metadata & LSDA.
    this.code.funcSym.push(this.ir.f.symbol);
    this.code.funcStart.push(this.start);
    this.code.funcLength.push(this.here() - this.start);
    this.code.funcSavedRegs.push(0);
    const lsda = this.siteStart.length > 0 ? this.lsdaOf() : -1;
    this.code.funcLsda.push(lsda);
  }

  epilogue(this: Mut<this>): void {
    this.movRR(RSP, RBP);
    this.popReg(RBP);
    this.ret();
  }

  callStackBytes(oFirst: i64, count: i64, hasSret: boolean): i64 {
    let gpr: i64 = hasSret ? 1 : 0;
    let xmm: i64 = 0;
    let stack: i64 = 0;
    for (let k: i64 = 0; k < count; k++) {
      const t = this.opType(oFirst + k);
      if (this.isAgg(t)) {
        const cls = this.classifyAgg(t);
        if (cls.length === 0) {
          stack += ((this.size(t) + 7) / 8) * 8;
        } else {
          let needG: i64 = 0;
          let needX: i64 = 0;
          for (const c of cls) {
            if (c === CLS_INT) needG++;
            else if (c === CLS_SSE) needX++;
          }
          if (gpr + needG <= 6 && xmm + needX <= 8) {
            gpr += needG;
            xmm += needX;
          } else {
            stack += ((this.size(t) + 7) / 8) * 8;
          }
        }
      } else if (t === T_I128) {
        if (gpr + 2 <= 6) gpr += 2;
        else {
          stack = ((stack + 15) / 16) * 16;
          stack += 16;
        }
      } else if (this.isFloat(t)) {
        if (xmm < 8) xmm++;
        else stack += 8;
      } else {
        if (gpr < 6) gpr++;
        else stack += 8;
      }
    }
    return stack;
  }

  storeParameters(this: Mut<this>): void {
    let gpr: i64 = 0;
    let xmm: i64 = 0;
    let stackOff: i64 = 16;
    if (this.sretSlot >= 0) {
      this.movStore64(RBP, -this.sretSlot, ARG_GPRS[0]!);
      gpr = 1;
    }
    for (let pi: usize = 0; pi < this.ir.f.params.length; pi++) {
      const v = this.ir.f.params[pi]!;
      const t = this.ir.f.vty[v as usize]!;
      const sl = this.slotOf(v);
      if (this.isAgg(t)) {
        const cls = this.classifyAgg(t);
        const sz = this.size(t);
        let needG: i64 = 0;
        let needX: i64 = 0;
        for (const c of cls) {
          if (c === CLS_INT) needG++;
          else if (c === CLS_SSE) needX++;
        }
        if (cls.length > 0 && gpr + needG <= 6 && xmm + needX <= 8) {
          for (let eb: usize = 0; eb < cls.length; eb++) {
            const off = (eb as i64) * 8;
            if (cls[eb]! === CLS_SSE) {
              this.movqToGpr(RAX, xmm);
              this.movStore64(RBP, -sl + off, RAX);
              xmm++;
            } else if (cls[eb]! === CLS_INT) {
              this.movStore64(RBP, -sl + off, ARG_GPRS[gpr as usize]!);
              gpr++;
            }
          }
        } else {
          this.copyMem(RBP, -sl, RBP, stackOff, sz);
          stackOff += ((sz + 7) / 8) * 8;
        }
      } else if (t === T_I128) {
        if (gpr + 2 <= 6) {
          this.movStore64(RBP, -sl, ARG_GPRS[gpr as usize]!);
          this.movStore64(RBP, -sl + 8, ARG_GPRS[(gpr + 1) as usize]!);
          gpr += 2;
        } else {
          stackOff = ((stackOff + 15) / 16) * 16;
          this.copyMem(RBP, -sl, RBP, stackOff, 16);
          stackOff += 16;
        }
      } else if (this.isFloat(t)) {
        if (xmm < 8) {
          this.storeFloat(v, xmm, this.kind(t) === K_FLOAT);
          xmm++;
        } else {
          this.movLoad64(RAX, RBP, stackOff);
          this.movStore64(RBP, -sl, RAX);
          stackOff += 8;
        }
      } else {
        if (gpr < 6) {
          this.movRR(RAX, ARG_GPRS[gpr as usize]!);
          this.zeroExtend(RAX, this.bits(t));
          this.movStore64(RBP, -sl, RAX);
          gpr++;
        } else {
          this.movLoad64(RAX, RBP, stackOff);
          this.zeroExtend(RAX, this.bits(t));
          this.movStore64(RBP, -sl, RAX);
          stackOff += 8;
        }
      }
    }
  }

  // ---- instructions

  instruction(this: Mut<this>, i: i64): void {
    const op = this.ir.f.iop[i as usize]!;
    const ty = this.ir.f.ity[i as usize]!;
    const res = this.ir.f.ires[i as usize]!;
    const aux = this.ir.f.iaux[i as usize]!;
    const o0 = this.ir.f.ifirst[i as usize]!;
    const cnt = this.ir.f.icount[i as usize]!;

    if (op === I_ALLOCA) return;
    if (op === I_PHI) refuse("a phi after a block's first instructions");
    if (op === I_LOAD) {
      this.lowerLoad(o0, res, ty);
      return;
    }
    if (op === I_STORE) {
      this.lowerStore(o0);
      return;
    }
    if (op === I_GEP) {
      this.lowerGep(i, o0, cnt, res);
      return;
    }
    if (op === I_EXTRACT) {
      this.lowerExtract(o0, cnt, res, ty);
      return;
    }
    if (op === I_INSERT) {
      this.lowerInsert(o0, cnt, res, ty);
      return;
    }
    if (op === I_BINARY) {
      this.lowerBinary(aux, o0, res, ty);
      return;
    }
    if (op === I_FNEG) {
      this.lowerFneg(o0, res, ty);
      return;
    }
    if (op === I_ICMP) {
      this.lowerIcmp(aux, o0, res);
      return;
    }
    if (op === I_FCMP) {
      this.lowerFcmp(aux, o0, res);
      return;
    }
    if (op === I_CAST) {
      this.lowerCast(aux, o0, res, ty);
      return;
    }
    if (op === I_SELECT) {
      this.lowerSelect(o0, res, ty);
      return;
    }
    if (op === I_BR) {
      this.jumpEdge(this.opValue(o0));
      return;
    }
    if (op === I_CONDBR) {
      this.lowerCondBr(o0);
      return;
    }
    if (op === I_SWITCH) {
      this.lowerSwitch(o0, cnt);
      return;
    }
    if (op === I_CALL || op === I_INVOKE) {
      this.lowerCall(i, op === I_INVOKE);
      return;
    }
    if (op === I_RET) {
      this.lowerRet(o0, cnt);
      return;
    }
    if (op === I_UNREACHABLE) {
      this.b(0x0f);
      this.b(0x0b);
      return;
    }
    if (op === I_LANDINGPAD) {
      // System V AMD64 EH ABI: exception pointer in RAX, selector in RDX.
      if (res >= 0) {
        const sl = this.slotOf(res);
        this.movStore64(RBP, -sl, RAX);
        this.movStore32(RBP, -sl + 8, RDX);
      }
      return;
    }
    if (op === I_RESUME) {
      const s = this.slotOf(this.opValue(o0));
      this.movLoad64(RDI, RBP, -s);
      this.callNamed("_Unwind_Resume");
      this.b(0x0f);
      this.b(0x0b);
      return;
    }
    if (op === I_FENCE) {
      this.b(0x0f);
      this.b(0xae);
      this.b(0xf0);
      return;
    }
    refuse(`x86-64 opcode ${op} has no lowering`);
  }

  lowerLoad(this: Mut<this>, o0: i64, res: i64, ty: i64): void {
    this.loadScalar(o0, R11);
    if (res < 0) return;
    const sl = this.slotOf(res);
    if (this.isAgg(ty) || ty === T_I128) {
      this.copyMem(RBP, -sl, R11, 0, this.size(ty));
      return;
    }
    const sz = this.size(ty);
    if (sz === 1) {
      this.movLoad8Z(RAX, R11, 0);
      if (this.bits(ty) === 1) this.aluImm(4, RAX, 1);
    } else if (sz === 2) {
      this.movLoad16Z(RAX, R11, 0);
    } else if (sz === 4) {
      this.movLoad32(RAX, R11, 0);
    } else {
      this.movLoad64(RAX, R11, 0);
    }
    this.movStore64(RBP, -sl, RAX);
  }

  lowerStore(this: Mut<this>, o0: i64): void {
    const ty = this.opType(o0);
    this.loadScalar(o0 + 1, R11);
    if (this.isAgg(ty)) {
      this.storeAggOperand(o0, R11, 0);
      return;
    }
    if (ty === T_I128) {
      this.loadPair(o0, RAX, RDX);
      this.movStore64(R11, 0, RAX);
      this.movStore64(R11, 8, RDX);
      return;
    }
    this.loadScalar(o0, RAX);
    const sz = this.size(ty);
    if (sz === 1) this.movStore8(R11, 0, RAX);
    else if (sz === 2) this.movStore16(R11, 0, RAX);
    else if (sz === 4) this.movStore32(R11, 0, RAX);
    else this.movStore64(R11, 0, RAX);
  }

  lowerGep(this: Mut<this>, i: i64, o0: i64, cnt: i64, res: i64): void {
    this.loadScalar(o0, R11);
    let ty = this.ir.f.iaux2[i as usize]!;
    let constOff: i64 = 0;
    for (let k: i64 = 1; k < cnt; k++) {
      const idxOp = o0 + k;
      if (k === 1) {
        const stride = this.size(ty);
        if (this.opKind(idxOp) === O_INT) {
          constOff += this.opValue(idxOp) * stride;
        } else if (this.opKind(idxOp) !== O_ZERO) {
          this.loadScalar(idxOp, RAX);
          this.signExtend(RAX, this.bits(this.opType(idxOp)));
          if (stride !== 1) {
            this.movImm64(RCX, stride);
            this.imulRR(RAX, RCX);
          }
          this.addRR(R11, RAX);
        }
        continue;
      }
      if (this.kind(ty) === K_STRUCT) {
        const f = this.opKind(idxOp) === O_ZERO ? 0 : this.opValue(idxOp);
        const first = this.ir.tfirst[ty as usize]!;
        constOff += this.ir.toffs[(first + f) as usize]!;
        ty = this.ir.tfields[(first + f) as usize]!;
      } else if (this.kind(ty) === K_ARRAY) {
        ty = this.ir.telem[ty as usize]!;
        const stride = this.size(ty);
        if (this.opKind(idxOp) === O_INT) {
          constOff += this.opValue(idxOp) * stride;
        } else if (this.opKind(idxOp) !== O_ZERO) {
          this.loadScalar(idxOp, RAX);
          this.signExtend(RAX, this.bits(this.opType(idxOp)));
          if (stride !== 1) {
            this.movImm64(RCX, stride);
            this.imulRR(RAX, RCX);
          }
          this.addRR(R11, RAX);
        }
      } else {
        refuse("unsupported GEP step");
      }
    }
    if (constOff !== 0) {
      if (constOff >= -2147483648 && constOff <= 2147483647) {
        this.aluImm(0, R11, constOff);
      } else {
        this.movImm64(RAX, constOff);
        this.addRR(R11, RAX);
      }
    }
    if (res >= 0) this.movStore64(RBP, -this.slotOf(res), R11);
  }

  fieldOffset(aggTy: i64, oFirst: i64, count: i64): i64 {
    let ty = aggTy;
    let off: i64 = 0;
    for (let k: i64 = 0; k < count; k++) {
      const idx = this.opValue(oFirst + k);
      if (this.kind(ty) === K_STRUCT) {
        const first = this.ir.tfirst[ty as usize]!;
        off += this.ir.toffs[(first + idx) as usize]!;
        ty = this.ir.tfields[(first + idx) as usize]!;
      } else if (this.kind(ty) === K_ARRAY) {
        ty = this.ir.telem[ty as usize]!;
        off += idx * this.size(ty);
      } else {
        refuse("extract/insert on non-aggregate");
      }
    }
    return off;
  }

  lowerExtract(this: Mut<this>, o0: i64, cnt: i64, res: i64, ty: i64): void {
    if (res < 0) return;
    const aggTy = this.opType(o0);
    const off = this.fieldOffset(aggTy, o0 + 1, cnt - 1);
    const dst = this.slotOf(res);
    if (this.opKind(o0) === O_ZERO) {
      this.zeroMem(RBP, -dst, this.size(ty));
      return;
    }
    if (this.opKind(o0) !== O_LOCAL) refuse("extractvalue from non-local");
    const src = this.slotOf(this.opValue(o0));
    if (this.isAgg(ty) || ty === T_I128) {
      this.copyMem(RBP, -dst, RBP, -src + off, this.size(ty));
      return;
    }
    const sz = this.size(ty);
    if (sz === 1) {
      this.movLoad8Z(RAX, RBP, -src + off);
      if (this.bits(ty) === 1) this.aluImm(4, RAX, 1);
    } else if (sz === 2) {
      this.movLoad16Z(RAX, RBP, -src + off);
    } else if (sz === 4) {
      this.movLoad32(RAX, RBP, -src + off);
    } else {
      this.movLoad64(RAX, RBP, -src + off);
    }
    this.movStore64(RBP, -dst, RAX);
  }

  lowerInsert(this: Mut<this>, o0: i64, cnt: i64, res: i64, ty: i64): void {
    if (res < 0) return;
    const dst = this.slotOf(res);
    this.storeAggOperand(o0, RBP, -dst);
    const valTy = this.opType(o0 + 1);
    const off = this.fieldOffset(ty, o0 + 2, cnt - 2);
    if (this.isAgg(valTy)) {
      this.storeAggOperand(o0 + 1, RBP, -dst + off);
      return;
    }
    if (valTy === T_I128) {
      this.loadPair(o0 + 1, RAX, RDX);
      this.movStore64(RBP, -dst + off, RAX);
      this.movStore64(RBP, -dst + off + 8, RDX);
      return;
    }
    this.loadScalar(o0 + 1, RAX);
    const sz = this.size(valTy);
    if (sz === 1) this.movStore8(RBP, -dst + off, RAX);
    else if (sz === 2) this.movStore16(RBP, -dst + off, RAX);
    else if (sz === 4) this.movStore32(RBP, -dst + off, RAX);
    else this.movStore64(RBP, -dst + off, RAX);
  }

  lowerBinary(this: Mut<this>, op: i64, o0: i64, res: i64, ty: i64): void {
    if (this.isFloat(ty)) {
      const single = this.kind(ty) === K_FLOAT;
      if (op === B_FREM) {
        this.loadFloat(o0, XMM0);
        this.loadFloat(o0 + 1, XMM1);
        this.callNamed(single ? "fmodf" : "fmod");
        if (res >= 0) this.storeFloat(res, XMM0, single);
        return;
      }
      this.loadFloat(o0, XMM8);
      this.loadFloat(o0 + 1, XMM9);
      const sseOp: i64 =
        op === B_FADD
          ? 0x58
          : op === B_FSUB
            ? 0x5c
            : op === B_FMUL
              ? 0x59
              : op === B_FDIV
                ? 0x5e
                : -1;
      if (sseOp < 0) refuse(`float operator ${op} has no lowering`);
      this.sseBin(single, sseOp, XMM8, XMM9);
      if (res >= 0) this.storeFloat(res, XMM8, single);
      return;
    }
    if (ty === T_I128) refuse(`i128 binary operator ${op} has no lowering`);
    const bits = this.bits(ty);
    this.loadScalar(o0, RAX);
    this.loadScalar(o0 + 1, RCX);
    if (op === B_ADD) {
      this.addRR(RAX, RCX);
    } else if (op === B_SUB) {
      this.subRR(RAX, RCX);
    } else if (op === B_MUL) {
      this.imulRR(RAX, RCX);
    } else if (op === B_AND) {
      this.andRR(RAX, RCX);
    } else if (op === B_OR) {
      this.orRR(RAX, RCX);
    } else if (op === B_XOR) {
      this.xorRR(RAX, RCX);
    } else if (op === B_SHL) {
      this.shiftCL(4, RAX, true);
    } else if (op === B_LSHR) {
      this.zeroExtend(RAX, bits);
      this.shiftCL(5, RAX, true);
    } else if (op === B_ASHR) {
      this.signExtend(RAX, bits);
      this.shiftCL(7, RAX, true);
    } else if (op === B_SDIV || op === B_SREM) {
      this.signExtend(RAX, bits);
      this.signExtend(RCX, bits);
      this.cqo();
      this.idivR(RCX);
      if (op === B_SREM) this.movRR(RAX, RDX);
    } else if (op === B_UDIV || op === B_UREM) {
      this.zeroExtend(RAX, bits);
      this.zeroExtend(RCX, bits);
      this.movImm64(RDX, 0);
      this.divR(RCX);
      if (op === B_UREM) this.movRR(RAX, RDX);
    } else {
      refuse(`binary operator ${op} has no lowering`);
    }
    this.zeroExtend(RAX, bits);
    if (res >= 0) this.movStore64(RBP, -this.slotOf(res), RAX);
  }

  lowerFneg(this: Mut<this>, o0: i64, res: i64, ty: i64): void {
    this.loadScalar(o0, RAX);
    const mask: i64 =
      this.kind(ty) === K_FLOAT ? 0x80000000 : (1 << 63);
    this.movImm64(RCX, mask);
    this.xorRR(RAX, RCX);
    if (res >= 0) this.movStore64(RBP, -this.slotOf(res), RAX);
  }

  lowerIcmp(this: Mut<this>, pred: i64, o0: i64, res: i64): void {
    const t = this.opType(o0);
    if (t === T_I128) refuse("i128 icmp on x86-64");
    const bits = this.bits(t);
    this.loadScalar(o0, RAX);
    this.loadScalar(o0 + 1, RCX);
    const signed =
      pred === P_SGT || pred === P_SGE || pred === P_SLT || pred === P_SLE;
    if (signed) {
      this.signExtend(RAX, bits);
      this.signExtend(RCX, bits);
    } else {
      this.zeroExtend(RAX, bits);
      this.zeroExtend(RCX, bits);
    }
    this.cmpRR(RAX, RCX);
    const cc: i64 =
      pred === P_EQ
        ? CC_E
        : pred === P_NE
          ? CC_NE
          : pred === P_UGT
            ? CC_A
            : pred === P_UGE
              ? CC_AE
              : pred === P_ULT
                ? CC_B
                : pred === P_ULE
                  ? CC_BE
                  : pred === P_SGT
                    ? CC_G
                    : pred === P_SGE
                      ? CC_GE
                      : pred === P_SLT
                        ? CC_L
                        : CC_LE;
    this.setcc(cc, RAX);
    if (res >= 0) this.movStore64(RBP, -this.slotOf(res), RAX);
  }

  lowerFcmp(this: Mut<this>, pred: i64, o0: i64, res: i64): void {
    if (pred === F_FALSE || pred === F_TRUE) {
      this.movImm64(RAX, pred === F_TRUE ? 1 : 0);
      if (res >= 0) this.movStore64(RBP, -this.slotOf(res), RAX);
      return;
    }
    const single = this.kind(this.opType(o0)) === K_FLOAT;
    this.loadFloat(o0, XMM8);
    this.loadFloat(o0 + 1, XMM9);
    // ucomisd/ucomiss sets:
    //   unordered: ZF=1, PF=1, CF=1
    //   greater:   ZF=0, PF=0, CF=0
    //   less:      ZF=0, PF=0, CF=1
    //   equal:     ZF=1, PF=0, CF=0
    if (pred === F_OLT || pred === F_OLE || pred === F_UGT || pred === F_UGE) {
      // Swap operands so ordered less becomes CC_A (CF=0, ZF=0) and ordered le becomes CC_AE (CF=0).
      this.ucomi(single, XMM9, XMM8);
      if (pred === F_OLT) this.setcc(CC_A, RAX);
      else if (pred === F_OLE) this.setcc(CC_AE, RAX);
      else if (pred === F_UGT) this.setcc(CC_B, RAX);
      else this.setcc(CC_BE, RAX);
    } else {
      this.ucomi(single, XMM8, XMM9);
      if (pred === F_OGT) this.setcc(CC_A, RAX);
      else if (pred === F_OGE) this.setcc(CC_AE, RAX);
      else if (pred === F_ULT) this.setcc(CC_B, RAX);
      else if (pred === F_ULE) this.setcc(CC_BE, RAX);
      else if (pred === F_ORD) this.setcc(CC_NP, RAX);
      else if (pred === F_UNO) this.setcc(CC_P, RAX);
      else if (pred === F_OEQ) {
        this.setcc(CC_E, RAX);
        this.setcc(CC_NP, RCX);
        this.andRR(RAX, RCX);
      } else if (pred === F_ONE) {
        this.setcc(CC_NE, RAX);
        this.setcc(CC_NP, RCX);
        this.andRR(RAX, RCX);
      } else if (pred === F_UEQ) {
        this.setcc(CC_E, RAX);
        this.setcc(CC_P, RCX);
        this.orRR(RAX, RCX);
      } else if (pred === F_UNE) {
        this.setcc(CC_NE, RAX);
        this.setcc(CC_P, RCX);
        this.orRR(RAX, RCX);
      } else {
        refuse(`fcmp predicate ${pred} has no lowering`);
      }
    }
    if (res >= 0) this.movStore64(RBP, -this.slotOf(res), RAX);
  }

  lowerCast(this: Mut<this>, kind: i64, o0: i64, res: i64, to: i64): void {
    const from = this.opType(o0);
    if (from === T_I128 || to === T_I128) refuse("i128 cast on x86-64");
    if (res < 0) return;
    if (kind === C_TRUNC || kind === C_ZEXT || kind === C_BITCAST) {
      this.loadScalar(o0, RAX);
      if (kind !== C_BITCAST) this.zeroExtend(RAX, this.bits(to));
      this.movStore64(RBP, -this.slotOf(res), RAX);
      return;
    }
    if (kind === C_SEXT) {
      this.loadScalar(o0, RAX);
      this.signExtend(RAX, this.bits(from));
      this.zeroExtend(RAX, this.bits(to));
      this.movStore64(RBP, -this.slotOf(res), RAX);
      return;
    }
    if (kind === C_FPEXT) {
      this.loadFloat(o0, XMM8);
      this.cvtss2sd(XMM8, XMM8);
      this.storeFloat(res, XMM8, false);
      return;
    }
    if (kind === C_FPTRUNC) {
      this.loadFloat(o0, XMM8);
      this.cvtsd2ss(XMM8, XMM8);
      this.storeFloat(res, XMM8, true);
      return;
    }
    if (kind === C_SITOFP) {
      this.loadScalar(o0, RAX);
      this.signExtend(RAX, this.bits(from));
      this.cvtsi2fp(this.kind(to) === K_FLOAT, XMM8, RAX);
      this.storeFloat(res, XMM8, this.kind(to) === K_FLOAT);
      return;
    }
    if (kind === C_UITOFP) {
      this.loadScalar(o0, RAX);
      this.zeroExtend(RAX, this.bits(from));
      if (this.bits(from) < 64) {
        this.cvtsi2fp(this.kind(to) === K_FLOAT, XMM8, RAX);
      } else {
        // Unsigned 64-bit -> float: if high bit set, shift right by 1, convert, and double.
        const hi = this.newLabel();
        const done = this.newLabel();
        this.testRR(RAX, RAX);
        this.jccLabel(CC_L, hi);
        this.cvtsi2fp(this.kind(to) === K_FLOAT, XMM8, RAX);
        this.jmpLabel(done);
        this.bind(hi);
        this.movRR(RCX, RAX);
        this.shiftImm(5, RAX, 1);
        this.aluImm(4, RCX, 1);
        this.orRR(RAX, RCX);
        this.cvtsi2fp(this.kind(to) === K_FLOAT, XMM8, RAX);
        this.sseBin(this.kind(to) === K_FLOAT, 0x58, XMM8, XMM8);
        this.bind(done);
      }
      this.storeFloat(res, XMM8, this.kind(to) === K_FLOAT);
      return;
    }
    if (kind === C_FPTOSI) {
      this.loadFloat(o0, XMM8);
      this.cvttfp2si(this.kind(from) === K_FLOAT, RAX, XMM8);
      this.zeroExtend(RAX, this.bits(to));
      this.movStore64(RBP, -this.slotOf(res), RAX);
      return;
    }
    if (kind === C_FPTOUI) {
      const single = this.kind(from) === K_FLOAT;
      this.loadFloat(o0, XMM8);
      if (this.bits(to) < 64) {
        this.cvttfp2si(single, RAX, XMM8);
        this.zeroExtend(RAX, this.bits(to));
      } else {
        // Handle values in [2^63, 2^64): subtract 2^63, convert signed, and set bit 63.
        const big = this.newLabel();
        const done = this.newLabel();
        const threshBits: i64 = single ? 0x5f000000 : 0x43e0000000000000;
        this.movImm64(RAX, threshBits);
        if (single) this.movdFromGpr(XMM9, RAX);
        else this.movqFromGpr(XMM9, RAX);
        this.ucomi(single, XMM8, XMM9);
        this.jccLabel(CC_AE, big);
        this.cvttfp2si(single, RAX, XMM8);
        this.jmpLabel(done);
        this.bind(big);
        this.sseBin(single, 0x5c, XMM8, XMM9);
        this.cvttfp2si(single, RAX, XMM8);
        this.movImm64(RCX, 1 << 63);
        this.orRR(RAX, RCX);
        this.bind(done);
      }
      this.movStore64(RBP, -this.slotOf(res), RAX);
      return;
    }
    refuse(`cast ${kind} has no lowering`);
  }

  lowerSelect(this: Mut<this>, o0: i64, res: i64, ty: i64): void {
    if (res < 0) return;
    const isFalse = this.newLabel();
    const done = this.newLabel();
    this.loadScalar(o0, RAX);
    this.aluImm(4, RAX, 1);
    this.testRR(RAX, RAX);
    this.jccLabel(CC_E, isFalse);
    if (this.isAgg(ty)) {
      this.storeAggOperand(o0 + 1, RBP, -this.slotOf(res));
    } else if (ty === T_I128) {
      this.loadPair(o0 + 1, RAX, RDX);
      this.storePair(res, RAX, RDX);
    } else {
      this.loadScalar(o0 + 1, RAX);
      this.movStore64(RBP, -this.slotOf(res), RAX);
    }
    this.jmpLabel(done);
    this.bind(isFalse);
    if (this.isAgg(ty)) {
      this.storeAggOperand(o0 + 2, RBP, -this.slotOf(res));
    } else if (ty === T_I128) {
      this.loadPair(o0 + 2, RAX, RDX);
      this.storePair(res, RAX, RDX);
    } else {
      this.loadScalar(o0 + 2, RAX);
      this.movStore64(RBP, -this.slotOf(res), RAX);
    }
    this.bind(done);
  }

  // ---- control flow & phis

  hasPhis(target: i64): boolean {
    return this.phiCount[target as usize]! > 0;
  }

  copyPhis(this: Mut<this>, target: i64): void {
    const first = this.phiFirst[target as usize]!;
    const count = this.phiCount[target as usize]!;
    for (let k: i64 = 0; k < count; k++) {
      const idx = (first + k) as usize;
      const r = this.ir.f.ires[idx]!;
      if (r < 0) continue;
      const t = this.ir.f.ity[idx]!;
      const o0 = this.ir.f.ifirst[idx]!;
      const cnt = this.ir.f.icount[idx]!;
      let found: i64 = -1;
      for (let j: i64 = 0; j < cnt; j += 2) {
        if (this.opValue(o0 + j + 1) === this.current) {
          found = o0 + j;
          break;
        }
      }
      if (found < 0) refuse("a phi with no value for an edge");
      const sh = this.shadow[r as usize]!;
      if (this.isAgg(t)) {
        this.storeAggOperand(found, RBP, -sh);
      } else if (t === T_I128) {
        this.loadPair(found, RAX, RDX);
        this.movStore64(RBP, -sh, RAX);
        this.movStore64(RBP, -sh + 8, RDX);
      } else {
        this.loadScalar(found, RAX);
        this.movStore64(RBP, -sh, RAX);
      }
    }
  }

  jumpEdge(this: Mut<this>, target: i64): void {
    this.copyPhis(target);
    this.jmpLabel(target);
  }

  lowerCondBr(this: Mut<this>, o0: i64): void {
    const tBlk = this.opValue(o0 + 1);
    const fBlk = this.opValue(o0 + 2);
    this.loadScalar(o0, RAX);
    this.aluImm(4, RAX, 1);
    this.testRR(RAX, RAX);
    if (!this.hasPhis(tBlk) && !this.hasPhis(fBlk)) {
      this.jccLabel(CC_NE, tBlk);
      this.jmpLabel(fBlk);
      return;
    }
    const falseEdge = this.newLabel();
    this.jccLabel(CC_E, falseEdge);
    this.jumpEdge(tBlk);
    this.bind(falseEdge);
    this.jumpEdge(fBlk);
  }

  lowerSwitch(this: Mut<this>, o0: i64, cnt: i64): void {
    const t = this.opType(o0);
    const defBlk = this.opValue(o0 + 1);
    const cases = (cnt - 2) / 2;
    this.loadScalar(o0, RAX);
    this.zeroExtend(RAX, this.bits(t));
    for (let k: i64 = 0; k < cases; k++) {
      const val = this.opValue(o0 + 2 + k * 2);
      const tgt = this.opValue(o0 + 3 + k * 2);
      this.movImm64(RCX, val);
      this.cmpRR(RAX, RCX);
      if (!this.hasPhis(tgt)) {
        this.jccLabel(CC_E, tgt);
      } else {
        const next = this.newLabel();
        this.jccLabel(CC_NE, next);
        this.jumpEdge(tgt);
        this.bind(next);
      }
    }
    this.jumpEdge(defBlk);
  }

  // ---- calls, invokes, intrinsics & returns

  lowerCall(this: Mut<this>, i: i64, invoke: boolean): void {
    const ty = this.ir.f.ity[i as usize]!;
    const res = this.ir.f.ires[i as usize]!;
    const o0 = this.ir.f.ifirst[i as usize]!;
    const fixed = this.ir.f.iaux2[i as usize]!;
    const count = this.ir.f.icount[i as usize]! - 1 - (invoke ? 2 : 0);

    // Check for LLVM intrinsics.
    if (this.opKind(o0) === O_SYM && this.opExtra(o0) === 0) {
      const name = new TextDecoder().decode(
        this.ir.symName[this.opValue(o0) as usize]!,
      );
      if (name.startsWith("llvm.")) {
        if (invoke) refuse("an invoked intrinsic");
        this.lowerIntrinsic(name, o0 + 1, res, ty);
        return;
      }
    }

    const hasSret = this.returnsInMemory(ty);
    let sretOff: i64 = -1;
    if (hasSret) {
      sretOff = res >= 0 ? this.slotOf(res) : this.discardSretSlot;
    }

    // Place arguments into outgoing stack slots first, then load registers.
    let gprIdx: i64 = hasSret ? 1 : 0;
    let xmmIdx: i64 = 0;
    let stackOff: i64 = 0;
    let argGprVal: i64[] = [];
    let argGprReg: i64[] = [];
    let argGprOff: i64[] = [];
    let argXmmVal: i64[] = [];
    let argXmmReg: i64[] = [];
    let argXmmOff: i64[] = [];

    for (let k: i64 = 0; k < count; k++) {
      const ao = o0 + 1 + k;
      const at = this.opType(ao);
      if (this.isAgg(at)) {
        const cls = this.classifyAgg(at);
        const sz = this.size(at);
        let needG: i64 = 0;
        let needX: i64 = 0;
        for (const c of cls) {
          if (c === CLS_INT) needG++;
          else if (c === CLS_SSE) needX++;
        }
        if (cls.length > 0 && gprIdx + needG <= 6 && xmmIdx + needX <= 8) {
          for (let eb: usize = 0; eb < cls.length; eb++) {
            if (cls[eb]! === CLS_SSE) {
              argXmmVal.push(ao);
              argXmmReg.push(xmmIdx);
              argXmmOff.push((eb as i64) * 8);
              xmmIdx++;
            } else if (cls[eb]! === CLS_INT) {
              argGprVal.push(ao);
              argGprReg.push(ARG_GPRS[gprIdx as usize]!);
              argGprOff.push((eb as i64) * 8);
              gprIdx++;
            }
          }
        } else {
          this.storeAggOperand(ao, RSP, stackOff);
          stackOff += ((sz + 7) / 8) * 8;
        }
      } else if (at === T_I128) {
        if (gprIdx + 2 <= 6) {
          argGprVal.push(ao);
          argGprReg.push(ARG_GPRS[gprIdx as usize]!);
          argGprOff.push(0);
          argGprVal.push(ao);
          argGprReg.push(ARG_GPRS[(gprIdx + 1) as usize]!);
          argGprOff.push(8);
          gprIdx += 2;
        } else {
          stackOff = ((stackOff + 15) / 16) * 16;
          this.loadPair(ao, RAX, RDX);
          this.movStore64(RSP, stackOff, RAX);
          this.movStore64(RSP, stackOff + 8, RDX);
          stackOff += 16;
        }
      } else if (this.isFloat(at)) {
        if (xmmIdx < 8) {
          argXmmVal.push(ao);
          argXmmReg.push(xmmIdx);
          argXmmOff.push(-1);
          xmmIdx++;
        } else {
          this.loadScalar(ao, RAX);
          this.movStore64(RSP, stackOff, RAX);
          stackOff += 8;
        }
      } else {
        if (gprIdx < 6) {
          argGprVal.push(ao);
          argGprReg.push(ARG_GPRS[gprIdx as usize]!);
          argGprOff.push(-1);
          gprIdx++;
        } else {
          this.loadScalar(ao, RAX);
          this.movStore64(RSP, stackOff, RAX);
          stackOff += 8;
        }
      }
    }

    // Load XMM argument registers.
    for (let k: usize = 0; k < argXmmVal.length; k++) {
      const ao = argXmmVal[k]!;
      const reg = argXmmReg[k]!;
      const off = argXmmOff[k]!;
      if (off < 0) {
        this.loadFloat(ao, reg);
      } else {
        const ak = this.opKind(ao);
        if (ak === O_ZERO) {
          this.movImm64(RAX, 0);
          this.movqFromGpr(reg, RAX);
        } else if (ak === O_LOCAL) {
          const s = this.slotOf(this.opValue(ao));
          this.movLoad64(RAX, RBP, -s + off);
          this.movqFromGpr(reg, RAX);
        } else {
          this.storeAggOperand(ao, RBP, -this.aggScratchSlot);
          this.movLoad64(RAX, RBP, -this.aggScratchSlot + off);
          this.movqFromGpr(reg, RAX);
        }
      }
    }

    // Load GPR argument registers (save indirect callee into R11 after, or load R11 last).
    for (let k: usize = 0; k < argGprVal.length; k++) {
      const ao = argGprVal[k]!;
      const reg = argGprReg[k]!;
      const off = argGprOff[k]!;
      if (off < 0) {
        this.loadScalar(ao, reg);
      } else if (this.opType(ao) === T_I128) {
        this.loadPair(ao, RAX, R10);
        this.movRR(reg, off === 0 ? RAX : R10);
      } else {
        const ak = this.opKind(ao);
        if (ak === O_ZERO) {
          this.movImm64(reg, 0);
        } else if (ak === O_LOCAL) {
          const s = this.slotOf(this.opValue(ao));
          this.movLoad64(reg, RBP, -s + off);
        } else {
          this.storeAggOperand(ao, RBP, -this.aggScratchSlot);
          this.movLoad64(reg, RBP, -this.aggScratchSlot + off);
        }
      }
    }

    if (hasSret) this.leaMem(RDI, RBP, -sretOff);
    // Variadic ABI: AL holds the number of XMM registers used.
    if (fixed >= 0) this.movImm64(RAX, xmmIdx);

    const callStart = this.here();
    if (
      this.opKind(o0) === O_SYM &&
      this.opExtra(o0) === 0 &&
      !this.ir.symTls[this.opValue(o0) as usize]!
    ) {
      this.callSym(this.opValue(o0));
    } else {
      this.loadScalar(o0, R11);
      this.callReg(R11);
    }
    const callEnd = this.here();

    const after = o0 + 1 + count;
    if (invoke) {
      const unwindBlk = this.opValue(after + 1);
      if (this.hasPhis(unwindBlk)) refuse("a phi in a landing pad's block");
      this.siteStart.push(callStart);
      this.siteLen.push(callEnd - callStart);
      this.siteLabel.push(unwindBlk);
    }

    // Store return value.
    if (res >= 0 && ty !== T_VOID) {
      const sl = this.slotOf(res);
      if (hasSret) {
        // Already written into sretOff === sl.
      } else if (this.isAgg(ty)) {
        const cls = this.classifyAgg(ty);
        let g: i64 = 0;
        let x: i64 = 0;
        for (let eb: usize = 0; eb < cls.length; eb++) {
          const off = (eb as i64) * 8;
          if (cls[eb]! === CLS_SSE) {
            this.movqToGpr(R10, x);
            this.movStore64(RBP, -sl + off, R10);
            x++;
          } else if (cls[eb]! === CLS_INT) {
            this.movStore64(RBP, -sl + off, g === 0 ? RAX : RDX);
            g++;
          }
        }
      } else if (ty === T_I128) {
        this.storePair(res, RAX, RDX);
      } else if (this.isFloat(ty)) {
        this.storeFloat(res, XMM0, this.kind(ty) === K_FLOAT);
      } else {
        this.zeroExtend(RAX, this.bits(ty));
        this.movStore64(RBP, -sl, RAX);
      }
    }

    if (invoke) this.jumpEdge(this.opValue(after));
  }

  lowerIntrinsic(
    this: Mut<this>,
    name: string,
    o0: i64,
    res: i64,
    ty: i64,
  ): void {
    if (
      name.startsWith("llvm.lifetime.") ||
      name === "llvm.assume" ||
      name.startsWith("llvm.dbg.")
    )
      return;
    if (name === "llvm.trap" || name === "llvm.debugtrap") {
      this.b(0x0f);
      this.b(0x0b);
      return;
    }
    if (name.startsWith("llvm.expect.")) {
      if (res >= 0) {
        this.loadScalar(o0, RAX);
        this.movStore64(RBP, -this.slotOf(res), RAX);
      }
      return;
    }
    if (
      name.startsWith("llvm.memcpy.") ||
      name.startsWith("llvm.memmove.") ||
      name.startsWith("llvm.memset.")
    ) {
      this.loadScalar(o0, RDI);
      this.loadScalar(o0 + 1, RSI);
      this.loadScalar(o0 + 2, RDX);
      const fn = name.startsWith("llvm.memcpy.")
        ? "memcpy"
        : name.startsWith("llvm.memmove.")
          ? "memmove"
          : "memset";
      this.callNamed(fn);
      return;
    }
    if (name.startsWith("llvm.fabs.")) {
      this.loadScalar(o0, RAX);
      const mask: i64 =
        this.kind(ty) === K_FLOAT ? 0x7fffffff : 0x7fffffffffffffff;
      this.movImm64(RCX, mask);
      this.andRR(RAX, RCX);
      if (res >= 0) this.movStore64(RBP, -this.slotOf(res), RAX);
      return;
    }
    refuse(`x86-64 intrinsic ${name} has no lowering`);
  }

  lowerRet(this: Mut<this>, o0: i64, cnt: i64): void {
    if (cnt === 0 || this.opType(o0) === T_VOID) {
      this.epilogue();
      return;
    }
    const ty = this.opType(o0);
    if (this.sretSlot >= 0) {
      this.movLoad64(R11, RBP, -this.sretSlot);
      this.storeAggOperand(o0, R11, 0);
      this.movLoad64(RAX, RBP, -this.sretSlot);
      this.epilogue();
      return;
    }
    if (this.isAgg(ty)) {
      const cls = this.classifyAgg(ty);
      if (this.opKind(o0) === O_ZERO) {
        this.movImm64(RAX, 0);
        this.movImm64(RDX, 0);
        this.movqFromGpr(XMM0, RAX);
        this.movqFromGpr(XMM1, RAX);
      } else {
        let s: i64 = 0;
        if (this.opKind(o0) === O_LOCAL) {
          s = this.slotOf(this.opValue(o0));
        } else {
          this.storeAggOperand(o0, RBP, -this.aggScratchSlot);
          s = this.aggScratchSlot;
        }
        let g: i64 = 0;
        let x: i64 = 0;
        for (let eb: usize = 0; eb < cls.length; eb++) {
          const off = (eb as i64) * 8;
          if (cls[eb]! === CLS_SSE) {
            this.movLoad64(R10, RBP, -s + off);
            this.movqFromGpr(x, R10);
            x++;
          } else if (cls[eb]! === CLS_INT) {
            this.movLoad64(g === 0 ? RAX : RDX, RBP, -s + off);
            g++;
          }
        }
      }
      this.epilogue();
      return;
    }
    if (ty === T_I128) {
      this.loadPair(o0, RAX, RDX);
      this.epilogue();
      return;
    }
    if (this.isFloat(ty)) {
      this.loadFloat(o0, XMM0);
      this.epilogue();
      return;
    }
    this.loadScalar(o0, RAX);
    if (this.ir.f.returnsSigned) this.signExtend(RAX, this.bits(ty));
    else this.zeroExtend(RAX, this.bits(ty));
    this.epilogue();
  }

  // ---- LSDA for GCC `__gcc_personality_v0`

  lsdaOf(this: Mut<this>): i64 {
    while (this.code.lsda.length % 4 !== 0) this.code.lsda.push(0);
    const at = this.code.lsda.length as i64;
    let table: u8[] = [];
    for (let k: usize = 0; k < this.siteStart.length; k++) {
      uleb(table, this.siteStart[k]! - this.start);
      uleb(table, this.siteLen[k]!);
      uleb(table, this.labelAt[this.siteLabel[k]! as usize]! - this.start);
      uleb(table, 0);
    }
    // Header: LPStart omitted (0xff), TType omitted (0xff), call-site encoding uleb128 (0x01).
    this.code.lsda.push(0xff);
    this.code.lsda.push(0xff);
    this.code.lsda.push(0x01);
    uleb(this.code.lsda, table.length as i64);
    for (const b of table) this.code.lsda.push(b);
    return at;
  }
}

export function uleb(out: Mut<u8[]>, v: i64): void {
  let x = v as u64;
  while (true) {
    let byte = (x & 127) as u8;
    x = x >> 7;
    if (x !== 0) byte = (byte | 128) as u8;
    out.push(byte);
    if (x === 0) return;
  }
}
