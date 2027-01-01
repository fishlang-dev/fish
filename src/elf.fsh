// ELF64 relocatable object writer for Linux on AArch64 (`EM_AARCH64`) and x86-64 (`EM_X86_64`).
// Emits `.text`, `.rodata`, `.data`, `.bss`, `.init_array`, `.eh_frame` (DWARF CIE/FDE unwind
// tables), `.gcc_except_table` (LSDAs), `.note.GNU-stack`, `.symtab`, `.strtab`, `.shstrtab`, and
// `.rela.*` relocation sections.
import {
  Code,
  Lowering,
  RELOC_BRANCH26,
  RELOC_GOT_PAGE21,
  RELOC_GOT_PAGEOFF12,
  RELOC_PAGE21,
  RELOC_PAGEOFF12,
  RELOC_TLVP_PAGE21,
  RELOC_TLVP_PAGEOFF12,
} from "./arm64.fsh";
import { Ir, refuse, writeWord } from "./irread.fsh";
import {
  uleb,
  X64_RELOC_CALL32,
  X64_RELOC_PC32,
  X64Code,
  X64Lowering,
} from "./x86_64.fsh";

// ELF64 machine types.
export const EM_X86_64: i64 = 62;
export const EM_AARCH64: i64 = 183;

// AArch64 ELF64 relocation types.
export const R_AARCH64_ABS64: i64 = 257;
export const R_AARCH64_PREL32: i64 = 261;
export const R_AARCH64_ADR_PREL_PG_HI21: i64 = 275;
export const R_AARCH64_ADD_ABS_LO12_NC: i64 = 277;
export const R_AARCH64_JUMP26: i64 = 282;
export const R_AARCH64_CALL26: i64 = 283;
export const R_AARCH64_ADR_GOT_PAGE: i64 = 311;
export const R_AARCH64_LD64_GOT_LO12_NC: i64 = 312;

// x86-64 ELF64 relocation types.
export const R_X86_64_64: i64 = 1;
export const R_X86_64_PC32: i64 = 2;
export const R_X86_64_PLT32: i64 = 4;
export const R_X86_64_GOTPCREL: i64 = 9;
export const R_X86_64_32S: i64 = 11;

// ELF64 section types.
const SHT_NULL: i64 = 0;
const SHT_PROGBITS: i64 = 1;
const SHT_SYMTAB: i64 = 2;
const SHT_STRTAB: i64 = 3;
const SHT_RELA: i64 = 4;
const SHT_NOBITS: i64 = 8;
const SHT_INIT_ARRAY: i64 = 14;

// ELF64 section flags.
const SHF_WRITE: i64 = 1;
const SHF_ALLOC: i64 = 2;
const SHF_EXECINSTR: i64 = 4;
const SHF_INFO_LINK: i64 = 0x40;

// ELF64 symbol bindings & types.
const STB_LOCAL: i64 = 0;
const STB_GLOBAL: i64 = 1;
const STB_WEAK: i64 = 2;
const STT_NOTYPE: i64 = 0;
const STT_OBJECT: i64 = 1;
const STT_FUNC: i64 = 2;

// Logical content section slots.
const SEC_TEXT: usize = 0;
const SEC_RODATA: usize = 1;
const SEC_DATA: usize = 2;
const SEC_BSS: usize = 3;
const SEC_INIT_ARRAY: usize = 4;
const SEC_EH_FRAME: usize = 5;
const SEC_EXCEPT: usize = 6;
const CONTENT_SECTIONS: usize = 7;

// Emits an AArch64 Linux ELF64 relocatable object for one IR unit.
export function elfArm64ObjectOf(src: u8[]): u8[] {
  let ir = new Ir(src);
  const lines = ir.scan();
  let low = new Lowering(ir, false);
  low.unit(lines.defines);
  return writeArm64Elf(low, lines.globals);
}

// Emits an x86-64 Linux ELF64 relocatable object for one IR unit.
export function elfX86_64ObjectOf(src: u8[]): u8[] {
  let ir = new Ir(src);
  const lines = ir.scan();
  let low = new X64Lowering(ir);
  low.unit(lines.defines);
  return writeX64Elf(low, lines.globals);
}

class ElfBuilder {
  machine: i64;
  bytes: u8[][] = [];
  bssSize: i64 = 0;
  relAt: i64[][] = [];
  relSym: i64[][] = [];
  relType: i64[][] = [];
  relAdd: i64[][] = [];
  symSect: i64[] = [];
  symOff: i64[] = [];
  symSize: i64[] = [];
  symKind: i64[] = [];
  extraNames: u8[][] = [];
  referenced: boolean[] = [];

  constructor(machine: i64, symbols: usize) {
    this.machine = machine;
    for (let s: usize = 0; s < CONTENT_SECTIONS; s++) {
      this.bytes.push([]);
      this.relAt.push([]);
      this.relSym.push([]);
      this.relType.push([]);
      this.relAdd.push([]);
    }
    this.symSect = new Array(symbols).fill(-1 as i64);
    this.symOff = new Array(symbols).fill(0 as i64);
    this.symSize = new Array(symbols).fill(0 as i64);
    this.symKind = new Array(symbols).fill(STT_NOTYPE);
    this.referenced = new Array(symbols).fill(false);
  }

  align(this: Mut<this>, s: usize, a: i64): void {
    const al = a < 1 ? 1 : a;
    if (s === SEC_BSS) {
      this.bssSize = ((this.bssSize + al - 1) / al) * al;
      return;
    }
    while ((this.bytes[s]!.length as i64) % al !== 0) this.bytes[s]!.push(0);
  }

  grow(this: Mut<this>, count: usize): void {
    while (this.referenced.length < count) {
      this.referenced.push(false);
      this.symSect.push(-1);
      this.symOff.push(0);
      this.symSize.push(0);
      this.symKind.push(STT_NOTYPE);
    }
  }

  mark(this: Mut<this>, sym: i64): void {
    this.grow((sym as usize) + 1);
    this.referenced[sym as usize] = true;
  }

  relocate(
    this: Mut<this>,
    s: usize,
    at: i64,
    sym: i64,
    type: i64,
    addend: i64,
  ): void {
    this.relAt[s]!.push(at);
    this.relSym[s]!.push(sym);
    this.relType[s]!.push(type);
    this.relAdd[s]!.push(addend);
    this.mark(sym);
  }

  addExtra(this: Mut<this>, base: i64, name: string, sect: usize, off: i64): i64 {
    const sym = base + (this.extraNames.length as i64);
    this.extraNames.push(new TextEncoder().encode(name));
    this.mark(sym);
    this.symSect[sym as usize] = sect as i64;
    this.symOff[sym as usize] = off;
    this.symKind[sym as usize] = STT_OBJECT;
    return sym;
  }

  abs64Type(): i64 {
    return this.machine === EM_AARCH64 ? R_AARCH64_ABS64 : R_X86_64_64;
  }

  prel32Type(): i64 {
    return this.machine === EM_AARCH64 ? R_AARCH64_PREL32 : R_X86_64_PC32;
  }

  pointer(this: Mut<this>, s: usize, sym: i64, addend: i64): void {
    const at = this.bytes[s]!.length as i64;
    for (let k: i64 = 0; k < 8; k++) this.bytes[s]!.push(0);
    this.relocate(s, at, sym, this.abs64Type(), addend);
  }
}

function allZero(bytes: Ref<u8[]>): boolean {
  for (const b of bytes) if (b !== 0) return false;
  return true;
}

function emitGlobals(
  ir: Mut<Ir>,
  w: Mut<ElfBuilder>,
  globals: Ref<usize[]>,
): void {
  const parsed = globals.map((line) => ir.global(line));
  for (const g of parsed) {
    if (g.skip) continue;
    if (g.ctors) {
      for (let k: usize = 0; k < g.data.relOff.length; k++) {
        if (g.data.relOff[k]! % 24 !== 8) continue;
        w.align(SEC_INIT_ARRAY, 8);
        w.pointer(SEC_INIT_ARRAY, g.data.relSym[k]!, 0);
      }
      continue;
    }
    if (ir.symTls[g.sym as usize]!)
      refuse("thread-local globals on ELF");
    const a = g.align > 16 ? 16 : g.align < 1 ? 1 : g.align;
    const isBss =
      !g.constant &&
      g.data.relOff.length === 0 &&
      g.data.bytes.length > 0 &&
      allZero(g.data.bytes);
    if (isBss) {
      w.align(SEC_BSS, a);
      const at = w.bssSize;
      w.bssSize += g.data.bytes.length as i64;
      w.symSect[g.sym as usize] = SEC_BSS as i64;
      w.symOff[g.sym as usize] = at;
      w.symSize[g.sym as usize] = g.data.bytes.length as i64;
      w.symKind[g.sym as usize] = STT_OBJECT;
      continue;
    }
    const s = !g.constant || g.data.relOff.length > 0 ? SEC_DATA : SEC_RODATA;
    w.align(s, a);
    const at = w.bytes[s]!.length as i64;
    w.symSect[g.sym as usize] = s as i64;
    w.symOff[g.sym as usize] = at;
    for (const b of g.data.bytes) w.bytes[s]!.push(b);
    if (g.data.bytes.length === 0) w.bytes[s]!.push(0);
    w.symSize[g.sym as usize] = (w.bytes[s]!.length as i64) - at;
    w.symKind[g.sym as usize] = STT_OBJECT;
    for (let k: usize = 0; k < g.data.relOff.length; k++) {
      const off = at + g.data.relOff[k]!;
      w.relocate(s, off, g.data.relSym[k]!, w.abs64Type(), g.data.relAdd[k]!);
    }
  }
}

// ---- DWARF `.eh_frame` emission for both AArch64 and x86-64

function emitEhFrame(
  w: Mut<ElfBuilder>,
  base: i64,
  personality: i64,
  funcSym: Ref<i64[]>,
  funcLength: Ref<i64[]>,
  funcLsda: Ref<i64[]>,
  funcSaves: Ref<i64[]>,
  isArm64: boolean,
): void {
  if (funcSym.length === 0) return;
  let hasThrowing = false;
  for (const lsda of funcLsda) if (lsda >= 0) hasThrowing = true;

  const ciePlain = emitCie(w, false, -1, isArm64);
  let cieThrow: i64 = -1;
  if (hasThrowing) {
    // Emit an indirect 8-byte pointer in .data so .eh_frame stays PIE-safe via DW_EH_PE_indirect.
    w.align(SEC_DATA, 8);
    const refOff = w.bytes[SEC_DATA]!.length as i64;
    w.pointer(SEC_DATA, personality, 0);
    const persRef = w.addExtra(
      base,
      "DW.ref.__gcc_personality_v0",
      SEC_DATA,
      refOff,
    );
    cieThrow = emitCie(w, true, persRef, isArm64);
  }

  for (let k: usize = 0; k < funcSym.length; k++) {
    const lsda = funcLsda[k]!;
    const cieOff = lsda >= 0 ? cieThrow : ciePlain;
    let lsdaSym: i64 = -1;
    if (lsda >= 0) {
      lsdaSym = w.addExtra(
        base,
        `.L_GCC_except_table${k}`,
        SEC_EXCEPT,
        lsda,
      );
    }
    emitFde(
      w,
      cieOff,
      funcSym[k]!,
      funcLength[k]!,
      lsdaSym,
      funcSaves[k]!,
      isArm64,
    );
  }
  // Zero-length terminator.
  u32(w.bytes[SEC_EH_FRAME]!, 0);
}

function emitCie(
  w: Mut<ElfBuilder>,
  withPersonality: boolean,
  personality: i64,
  isArm64: boolean,
): i64 {
  const start = w.bytes[SEC_EH_FRAME]!.length as i64;
  u32(w.bytes[SEC_EH_FRAME]!, 0); // length placeholder
  u32(w.bytes[SEC_EH_FRAME]!, 0); // CIE_id = 0 for .eh_frame
  w.bytes[SEC_EH_FRAME]!.push(1); // version = 1
  // Augmentation string: "zPLR\0" or "zR\0".
  const aug = withPersonality ? "zPLR" : "zR";
  for (let i: usize = 0; i < aug.length; i++)
    w.bytes[SEC_EH_FRAME]!.push(aug.charCodeAt(i) as u8);
  w.bytes[SEC_EH_FRAME]!.push(0);
  // Code alignment factor: 4 for AArch64, 1 for x86-64.
  uleb(w.bytes[SEC_EH_FRAME]!, isArm64 ? 4 : 1);
  // Data alignment factor: -8 (SLEB128 = 0x78).
  w.bytes[SEC_EH_FRAME]!.push(0x78);
  // Return address register: x30 (30) for AArch64, rip (16) for x86-64.
  uleb(w.bytes[SEC_EH_FRAME]!, isArm64 ? 30 : 16);
  if (withPersonality) {
    // Augmentation data: 1 (P enc) + 4 (P ptr) + 1 (L enc) + 1 (R enc) = 7 bytes.
    uleb(w.bytes[SEC_EH_FRAME]!, 7);
    // Personality encoding: DW_EH_PE_indirect | DW_EH_PE_pcrel | DW_EH_PE_sdata4 (0x9b).
    w.bytes[SEC_EH_FRAME]!.push(0x9b);
    const pAt = w.bytes[SEC_EH_FRAME]!.length as i64;
    u32(w.bytes[SEC_EH_FRAME]!, 0);
    w.relocate(SEC_EH_FRAME, pAt, personality, w.prel32Type(), 0);
    // LSDA encoding: DW_EH_PE_pcrel | DW_EH_PE_sdata4 (0x1b).
    w.bytes[SEC_EH_FRAME]!.push(0x1b);
    // FDE pointer encoding: DW_EH_PE_pcrel | DW_EH_PE_sdata4 (0x1b).
    w.bytes[SEC_EH_FRAME]!.push(0x1b);
  } else {
    uleb(w.bytes[SEC_EH_FRAME]!, 1);
    w.bytes[SEC_EH_FRAME]!.push(0x1b);
  }
  // Initial CFI instructions.
  if (isArm64) {
    // DW_CFA_def_cfa sp(31), 0
    w.bytes[SEC_EH_FRAME]!.push(0x0c);
    uleb(w.bytes[SEC_EH_FRAME]!, 31);
    uleb(w.bytes[SEC_EH_FRAME]!, 0);
  } else {
    // DW_CFA_def_cfa rsp(7), 8
    w.bytes[SEC_EH_FRAME]!.push(0x0c);
    uleb(w.bytes[SEC_EH_FRAME]!, 7);
    uleb(w.bytes[SEC_EH_FRAME]!, 8);
    // DW_CFA_offset rip(16), 1 (CFA - 8)
    w.bytes[SEC_EH_FRAME]!.push((0x80 | 16) as u8);
    uleb(w.bytes[SEC_EH_FRAME]!, 1);
  }
  // Pad to 8-byte multiple with DW_CFA_nop (0x00).
  while (w.bytes[SEC_EH_FRAME]!.length % 8 !== 0) w.bytes[SEC_EH_FRAME]!.push(0);
  const cieLen = (w.bytes[SEC_EH_FRAME]!.length as i64) - start - 4;
  writeWord(w.bytes[SEC_EH_FRAME]!, start as usize, cieLen, 4);
  return start;
}

function emitFde(
  w: Mut<ElfBuilder>,
  cieOff: i64,
  funcSym: i64,
  funcLen: i64,
  lsdaSym: i64,
  saves: i64,
  isArm64: boolean,
): void {
  const start = w.bytes[SEC_EH_FRAME]!.length as i64;
  u32(w.bytes[SEC_EH_FRAME]!, 0); // length placeholder
  // CIE_pointer: offset from this field back to CIE start.
  u32(w.bytes[SEC_EH_FRAME]!, start + 4 - cieOff);
  // PC_begin: PC-relative 32-bit relocation to function symbol.
  const pcAt = w.bytes[SEC_EH_FRAME]!.length as i64;
  u32(w.bytes[SEC_EH_FRAME]!, 0);
  w.relocate(SEC_EH_FRAME, pcAt, funcSym, w.prel32Type(), 0);
  // PC_range.
  u32(w.bytes[SEC_EH_FRAME]!, funcLen);
  // Augmentation data.
  if (lsdaSym >= 0) {
    uleb(w.bytes[SEC_EH_FRAME]!, 4);
    const lAt = w.bytes[SEC_EH_FRAME]!.length as i64;
    u32(w.bytes[SEC_EH_FRAME]!, 0);
    w.relocate(SEC_EH_FRAME, lAt, lsdaSym, w.prel32Type(), 0);
  } else {
    uleb(w.bytes[SEC_EH_FRAME]!, 0);
  }
  // Call frame instructions for the prologue.
  if (isArm64) {
    // After `stp x29, x30, [sp, #-16]!` (1 insn = 4 bytes):
    w.bytes[SEC_EH_FRAME]!.push(0x41); // DW_CFA_advance_loc 1
    w.bytes[SEC_EH_FRAME]!.push(0x0e); // DW_CFA_def_cfa_offset 16
    uleb(w.bytes[SEC_EH_FRAME]!, 16);
    w.bytes[SEC_EH_FRAME]!.push((0x80 | 29) as u8); // DW_CFA_offset x29, 2 (CFA - 16)
    uleb(w.bytes[SEC_EH_FRAME]!, 2);
    w.bytes[SEC_EH_FRAME]!.push((0x80 | 30) as u8); // DW_CFA_offset x30, 1 (CFA - 8)
    uleb(w.bytes[SEC_EH_FRAME]!, 1);
    // After `mov x29, sp` (1 insn):
    w.bytes[SEC_EH_FRAME]!.push(0x41); // DW_CFA_advance_loc 1
    w.bytes[SEC_EH_FRAME]!.push(0x0d); // DW_CFA_def_cfa_register x29(29)
    uleb(w.bytes[SEC_EH_FRAME]!, 29);
    // Saved GPR pairs x19/x20..x27/x28 (bits 0..4) and FPR pairs d8/d9..d14/d15 (bits 8..11).
    let slotIdx: i64 = 2;
    for (let p: i64 = 0; p < 5; p++) {
      if (((saves >> p) & 1) === 0) continue;
      w.bytes[SEC_EH_FRAME]!.push(0x41);
      w.bytes[SEC_EH_FRAME]!.push((0x80 | (19 + 2 * p)) as u8);
      uleb(w.bytes[SEC_EH_FRAME]!, slotIdx + 1);
      w.bytes[SEC_EH_FRAME]!.push((0x80 | (20 + 2 * p)) as u8);
      uleb(w.bytes[SEC_EH_FRAME]!, slotIdx + 2);
      slotIdx += 2;
    }
    for (let q: i64 = 0; q < 4; q++) {
      if (((saves >> (8 + q)) & 1) === 0) continue;
      w.bytes[SEC_EH_FRAME]!.push(0x41);
      w.bytes[SEC_EH_FRAME]!.push(0x05); // DW_CFA_offset_extended
      uleb(w.bytes[SEC_EH_FRAME]!, 72 + 2 * q);
      uleb(w.bytes[SEC_EH_FRAME]!, slotIdx + 1);
      w.bytes[SEC_EH_FRAME]!.push(0x05);
      uleb(w.bytes[SEC_EH_FRAME]!, 73 + 2 * q);
      uleb(w.bytes[SEC_EH_FRAME]!, slotIdx + 2);
      slotIdx += 2;
    }
  } else {
    // x86-64: `push rbp` (1 byte), `mov rbp, rsp` (3 bytes).
    w.bytes[SEC_EH_FRAME]!.push(0x41); // DW_CFA_advance_loc 1
    w.bytes[SEC_EH_FRAME]!.push(0x0e); // DW_CFA_def_cfa_offset 16
    uleb(w.bytes[SEC_EH_FRAME]!, 16);
    w.bytes[SEC_EH_FRAME]!.push((0x80 | 6) as u8); // DW_CFA_offset rbp(6), 2 (CFA - 16)
    uleb(w.bytes[SEC_EH_FRAME]!, 2);
    w.bytes[SEC_EH_FRAME]!.push(0x43); // DW_CFA_advance_loc 3
    w.bytes[SEC_EH_FRAME]!.push(0x0d); // DW_CFA_def_cfa_register rbp(6)
    uleb(w.bytes[SEC_EH_FRAME]!, 6);
    const calleeDwarf: i64[] = [3, 12, 13, 14, 15];
    let slotIdx: i64 = 2;
    for (let k: usize = 0; k < calleeDwarf.length; k++) {
      if (((saves >> (k as i64)) & 1) === 0) continue;
      slotIdx++;
      w.bytes[SEC_EH_FRAME]!.push((0x80 | calleeDwarf[k]!) as u8);
      uleb(w.bytes[SEC_EH_FRAME]!, slotIdx);
    }
  }
  while (w.bytes[SEC_EH_FRAME]!.length % 8 !== 0) w.bytes[SEC_EH_FRAME]!.push(0);
  const fdeLen = (w.bytes[SEC_EH_FRAME]!.length as i64) - start - 4;
  writeWord(w.bytes[SEC_EH_FRAME]!, start as usize, fdeLen, 4);
}

// ---- Arch-specific drivers

function writeArm64Elf(low: Mut<Lowering>, globals: Ref<usize[]>): u8[] {
  const personality = low.ir.symbolNamed("__gcc_personality_v0");
  // Intern global symbols before fixing `base`.
  const parsedCheck = globals.slice();
  let w = new ElfBuilder(EM_AARCH64, low.ir.symName.length);
  emitGlobals(low.ir, w, parsedCheck);
  // Ensure `w` covers any newly interned symbols from globals without marking them referenced.
  w.grow(low.ir.symName.length);
  const base = low.ir.symName.length as i64;
  const code: Ref<Code> = low.code;

  // Text bytes.
  for (const word of code.words) {
    w.bytes[SEC_TEXT]!.push((word & 255) as u8);
    w.bytes[SEC_TEXT]!.push(((word >> 8) & 255) as u8);
    w.bytes[SEC_TEXT]!.push(((word >> 16) & 255) as u8);
    w.bytes[SEC_TEXT]!.push(((word >> 24) & 255) as u8);
  }
  // Translate arm64.fsh relocation types to ELF64 AArch64 relocation types.
  for (let k: usize = 0; k < code.relAt.length; k++) {
    const at = code.relAt[k]!;
    const sym = code.relSym[k]!;
    const r = code.relType[k]!;
    let elfType: i64 = 0;
    if (r === RELOC_BRANCH26) {
      const word = code.words[(at / 4) as usize]!;
      elfType =
        (word & 0xfc000000) === 0x94000000 ? R_AARCH64_CALL26 : R_AARCH64_JUMP26;
    } else if (r === RELOC_PAGE21) {
      elfType = R_AARCH64_ADR_PREL_PG_HI21;
    } else if (r === RELOC_PAGEOFF12) {
      elfType = R_AARCH64_ADD_ABS_LO12_NC;
    } else if (r === RELOC_GOT_PAGE21) {
      elfType = R_AARCH64_ADR_GOT_PAGE;
    } else if (r === RELOC_GOT_PAGEOFF12) {
      elfType = R_AARCH64_LD64_GOT_LO12_NC;
    } else if (r === RELOC_TLVP_PAGE21 || r === RELOC_TLVP_PAGEOFF12) {
      refuse("thread-local globals on ELF");
    } else {
      refuse(`unsupported arm64 ELF relocation ${r}`);
    }
    w.relocate(SEC_TEXT, at, sym, elfType, 0);
  }
  for (let k: usize = 0; k < code.funcSym.length; k++) {
    const fs = code.funcSym[k]! as usize;
    w.symSect[fs] = SEC_TEXT as i64;
    w.symOff[fs] = code.funcStart[k]!;
    w.symSize[fs] = code.funcLength[k]!;
    w.symKind[fs] = STT_FUNC;
  }
  for (const b of code.lsda) w.bytes[SEC_EXCEPT]!.push(b);
  emitEhFrame(
    w,
    base,
    personality,
    code.funcSym,
    code.funcLength,
    code.funcLsda,
    code.funcSaves,
    true,
  );
  return serializeElf(low.ir, w, base as usize);
}

function writeX64Elf(low: Mut<X64Lowering>, globals: Ref<usize[]>): u8[] {
  const personality = low.ir.symbolNamed("__gcc_personality_v0");
  const parsedCheck = globals.slice();
  let w = new ElfBuilder(EM_X86_64, low.ir.symName.length);
  emitGlobals(low.ir, w, parsedCheck);
  w.grow(low.ir.symName.length);
  const base = low.ir.symName.length as i64;
  const code: Ref<X64Code> = low.code;

  for (const b of code.bytes) w.bytes[SEC_TEXT]!.push(b);
  for (let k: usize = 0; k < code.relAt.length; k++) {
    const at = code.relAt[k]!;
    const sym = code.relSym[k]!;
    const r = code.relType[k]!;
    const elfType =
      r === X64_RELOC_CALL32
        ? R_X86_64_PLT32
        : r === X64_RELOC_PC32
          ? R_X86_64_PC32
          : R_X86_64_GOTPCREL;
    // x86-64 RIP-relative / call32 relocations point at the 4-byte displacement, so addend is -4.
    w.relocate(SEC_TEXT, at, sym, elfType, -4);
  }
  for (let k: usize = 0; k < code.funcSym.length; k++) {
    const fs = code.funcSym[k]! as usize;
    w.symSect[fs] = SEC_TEXT as i64;
    w.symOff[fs] = code.funcStart[k]!;
    w.symSize[fs] = code.funcLength[k]!;
    w.symKind[fs] = STT_FUNC;
  }
  for (const b of code.lsda) w.bytes[SEC_EXCEPT]!.push(b);
  emitEhFrame(
    w,
    base,
    personality,
    code.funcSym,
    code.funcLength,
    code.funcLsda,
    code.funcSavedRegs,
    false,
  );
  return serializeElf(low.ir, w, base as usize);
}

// ---- ELF64 binary serialization

class Shdr {
  name: string;
  nameOff: i64 = 0;
  type: i64;
  flags: i64;
  offset: i64 = 0;
  size: i64 = 0;
  link: i64 = 0;
  info: i64 = 0;
  align: i64;
  entsize: i64;
  data: u8[] = [];

  constructor(
    name: string,
    type: i64,
    flags: i64,
    align: i64,
    entsize: i64,
  ) {
    this.name = name;
    this.type = type;
    this.flags = flags;
    this.align = align;
    this.entsize = entsize;
  }
}

function serializeElf(ir: Ref<Ir>, w: Ref<ElfBuilder>, base: usize): u8[] {
  const total = base + w.extraNames.length;

  // Build section list:
  // 0: NULL
  // 1..N: content sections (only emit optional ones if non-empty, always emit .text, .eh_frame, .note.GNU-stack)
  let sections: Shdr[] = [];
  sections.push(new Shdr("", SHT_NULL, 0, 0, 0));

  let shIndex: i64[] = new Array(CONTENT_SECTIONS).fill(-1 as i64);

  const addContent = (
    slot: usize,
    name: string,
    type: i64,
    flags: i64,
    align: i64,
    entsize: i64,
    always: boolean,
  ): void => {
    const sz =
      slot === SEC_BSS ? w.bssSize : (w.bytes[slot]!.length as i64);
    if (!always && sz === 0) return;
    const idx = sections.length as i64;
    let sh = new Shdr(name, type, flags, align, entsize);
    sh.size = sz;
    if (slot !== SEC_BSS) sh.data = w.bytes[slot]!.slice();
    sections.push(sh);
    shIndex[slot] = idx;
  };

  addContent(SEC_TEXT, ".text", SHT_PROGBITS, SHF_ALLOC | SHF_EXECINSTR, 16, 0, true);
  addContent(SEC_RODATA, ".rodata", SHT_PROGBITS, SHF_ALLOC, 16, 0, false);
  addContent(SEC_DATA, ".data", SHT_PROGBITS, SHF_ALLOC | SHF_WRITE, 16, 0, false);
  addContent(SEC_BSS, ".bss", SHT_NOBITS, SHF_ALLOC | SHF_WRITE, 16, 0, false);
  addContent(
    SEC_INIT_ARRAY,
    ".init_array",
    SHT_INIT_ARRAY,
    SHF_ALLOC | SHF_WRITE,
    8,
    8,
    false,
  );
  addContent(SEC_EH_FRAME, ".eh_frame", SHT_PROGBITS, SHF_ALLOC, 8, 0, true);
  addContent(
    SEC_EXCEPT,
    ".gcc_except_table",
    SHT_PROGBITS,
    SHF_ALLOC,
    4,
    0,
    false,
  );

  // Non-executable stack note.
  sections.push(new Shdr(".note.GNU-stack", SHT_PROGBITS, 0, 1, 0));

  // Symbol ordering: NULL (index 0), then all STB_LOCAL, then STB_GLOBAL / STB_WEAK.
  let locals: usize[] = [];
  let globals: usize[] = [];
  for (let s: usize = 0; s < total; s++) {
    const isExtra = s >= base;
    const sect = s < w.symSect.length ? w.symSect[s]! : -1;
    if (sect >= 0) {
      if (isExtra || ir.symLocal[s]!) locals.push(s);
      else globals.push(s);
    } else if (s < w.referenced.length && w.referenced[s]!) {
      globals.push(s);
    }
  }

  let symIndex: i64[] = new Array(total).fill(0 as i64);
  let strtab: u8[] = [0];
  let symBytes: u8[] = [];
  // Entry 0: STN_UNDEF (24 zero bytes).
  for (let k = 0; k < 24; k++) symBytes.push(0);

  const pushSym = (s: usize, bind: i64): void => {
    const idx = (symBytes.length / 24) as i64;
    symIndex[s] = idx;
    const nameBytes =
      s >= base ? w.extraNames[s - base]!.slice() : elfName(ir, s);
    const nameOff = strtab.length as i64;
    for (const b of nameBytes) strtab.push(b);
    strtab.push(0);
    const sect = s < w.symSect.length ? w.symSect[s]! : -1;
    const shndx: i64 = sect >= 0 ? shIndex[sect as usize]! : 0;
    const kind = s < w.symKind.length ? w.symKind[s]! : STT_NOTYPE;
    const val = sect >= 0 ? w.symOff[s]! : 0;
    const sz = sect >= 0 ? w.symSize[s]! : 0;
    u32(symBytes, nameOff);
    symBytes.push((((bind & 0xf) << 4) | (kind & 0xf)) as u8);
    symBytes.push(0); // STV_DEFAULT
    u16(symBytes, shndx);
    u64(symBytes, val);
    u64(symBytes, sz);
  };

  const firstGlobal = (1 + locals.length) as i64;
  for (const s of locals) pushSym(s, STB_LOCAL);
  for (const s of globals) {
    const weak = s < base && ir.symWeak[s]!;
    pushSym(s, weak ? STB_WEAK : STB_GLOBAL);
  }

  const symtabIdx = sections.length as i64;
  let symSh = new Shdr(".symtab", SHT_SYMTAB, 0, 8, 24);
  symSh.size = symBytes.length as i64;
  symSh.data = symBytes;
  symSh.info = firstGlobal;
  sections.push(symSh);

  const strtabIdx = sections.length as i64;
  let strSh = new Shdr(".strtab", SHT_STRTAB, 0, 1, 0);
  strSh.size = strtab.length as i64;
  strSh.data = strtab;
  sections.push(strSh);
  sections[symtabIdx as usize]!.link = strtabIdx;

  // Relocation sections (`.rela.*`) for any content section with relocations.
  const relaNames: string[] = [
    ".rela.text",
    ".rela.rodata",
    ".rela.data",
    ".rela.bss",
    ".rela.init_array",
    ".rela.eh_frame",
    ".rela.gcc_except_table",
  ];
  for (let slot: usize = 0; slot < CONTENT_SECTIONS; slot++) {
    if (w.relAt[slot]!.length === 0 || shIndex[slot]! < 0) continue;
    let rdata: u8[] = [];
    for (let k: usize = 0; k < w.relAt[slot]!.length; k++) {
      const sym = symIndex[w.relSym[slot]![k]! as usize]!;
      const rtype = w.relType[slot]![k]!;
      u64(rdata, w.relAt[slot]![k]!);
      u64(rdata, (sym << 32) | (rtype & 0xffffffff));
      u64(rdata, w.relAdd[slot]![k]!);
    }
    let rsh = new Shdr(relaNames[slot]!, SHT_RELA, SHF_INFO_LINK, 8, 24);
    rsh.size = rdata.length as i64;
    rsh.data = rdata;
    rsh.link = symtabIdx;
    rsh.info = shIndex[slot]!;
    sections.push(rsh);
  }

  // Build `.shstrtab`.
  const shstrIdx = sections.length as i64;
  let shstrSh = new Shdr(".shstrtab", SHT_STRTAB, 0, 1, 0);
  sections.push(shstrSh);

  let shstrtab: u8[] = [0];
  for (let i: usize = 1; i < sections.length; i++) {
    sections[i]!.nameOff = shstrtab.length as i64;
    const nb = new TextEncoder().encode(sections[i]!.name);
    for (const b of nb) shstrtab.push(b);
    shstrtab.push(0);
  }
  sections[shstrIdx as usize]!.size = shstrtab.length as i64;
  sections[shstrIdx as usize]!.data = shstrtab;

  // Layout file: 64-byte ELF header, section payloads, then section header table.
  let out: u8[] = new Array(64).fill(0 as u8);
  for (let i: usize = 1; i < sections.length; i++) {
    if (sections[i]!.type === SHT_NOBITS) {
      sections[i]!.offset = out.length as i64;
      continue;
    }
    const al = sections[i]!.align > 1 ? sections[i]!.align : 1;
    while ((out.length as i64) % al !== 0) out.push(0);
    sections[i]!.offset = out.length as i64;
    for (const b of sections[i]!.data) out.push(b);
  }
  while (out.length % 8 !== 0) out.push(0);
  const shoff = out.length as i64;

  // Write section headers (64 bytes each).
  for (const sh of sections) {
    u32(out, sh.nameOff);
    u32(out, sh.type);
    u64(out, sh.flags);
    u64(out, 0); // sh_addr
    u64(out, sh.offset);
    u64(out, sh.size);
    u32(out, sh.link);
    u32(out, sh.info);
    u64(out, sh.align);
    u64(out, sh.entsize);
  }

  // Fill ELF64 header at bytes 0..64.
  out[0] = 0x7f;
  out[1] = 0x45; // 'E'
  out[2] = 0x4c; // 'L'
  out[3] = 0x46; // 'F'
  out[4] = 2; // ELFCLASS64
  out[5] = 1; // ELFDATA2LSB
  out[6] = 1; // EV_CURRENT
  out[7] = 0; // ELFOSABI_NONE
  writeWord(out, 16, 1, 2); // e_type = ET_REL
  writeWord(out, 18, w.machine, 2); // e_machine
  writeWord(out, 20, 1, 4); // e_version = EV_CURRENT
  writeWord(out, 24, 0, 8); // e_entry
  writeWord(out, 32, 0, 8); // e_phoff
  writeWord(out, 40, shoff, 8); // e_shoff
  writeWord(out, 48, 0, 4); // e_flags
  writeWord(out, 52, 64, 2); // e_ehsize
  writeWord(out, 54, 0, 2); // e_phentsize
  writeWord(out, 56, 0, 2); // e_phnum
  writeWord(out, 58, 64, 2); // e_shentsize
  writeWord(out, 60, sections.length as i64, 2); // e_shnum
  writeWord(out, 62, shstrIdx, 2); // e_shstrndx
  return out;
}

function elfName(ir: Ref<Ir>, s: usize): u8[] {
  let out: u8[] = [];
  if (ir.symPrivate[s]!) {
    out.push(46); // '.'
    out.push(76); // 'L'
  }
  for (const b of ir.symName[s]!) out.push(b);
  return out;
}

function u16(out: Mut<u8[]>, v: i64): void {
  out.push((v & 255) as u8);
  out.push(((v >> 8) & 255) as u8);
}

function u32(out: Mut<u8[]>, v: i64): void {
  out.push((v & 255) as u8);
  out.push(((v >> 8) & 255) as u8);
  out.push(((v >> 16) & 255) as u8);
  out.push(((v >> 24) & 255) as u8);
}

function u64(out: Mut<u8[]>, v: i64): void {
  u32(out, v & 0xffffffff);
  u32(out, (v >> 32) & 0xffffffff);
}
