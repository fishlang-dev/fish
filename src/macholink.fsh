// Pure-Fish arm64 Mach-O 64-bit executable linker for macOS.
//
// Parses arm64 Mach-O relocatable objects (.o) and BSD/GNU static archives (.a), resolves
// local, global, weak, common, and dynamic library symbols (via SDK .tbd files with a built-in
// libSystem fallback), merges sections into __TEXT / __DATA_CONST / __DATA / __LINKEDIT,
// synthesizes __stubs and __got, applies arm64 relocations with range and alignment checks,
// emits LC_DYLD_CHAINED_FIXUPS (binds and rebases), and signs the output with an ad-hoc
// SHA-256 LC_CODE_SIGNATURE so Apple Silicon macOS executes it directly without ld or codesign.
import { createHash } from "std:crypto";
import { chmodSync, existsSync, readFileSync, writeFileSync } from "std:fs";
import { basename } from "std:path";

// Mach-O constants.
const MH_MAGIC_64: i64 = 0xfeedfacf;
const CPU_TYPE_ARM64: i64 = 0x0100000c;
const MH_OBJECT: i64 = 1;
const MH_EXECUTE: i64 = 2;
const MH_FLAGS_PIE_EXEC: i64 = 0x00200085; // MH_NOUNDEFS | MH_DYLDLINK | MH_TWOLEVEL | MH_PIE

const LC_SYMTAB: i64 = 0x2;
const LC_DYSYMTAB: i64 = 0xb;
const LC_LOAD_DYLIB: i64 = 0xc;
const LC_LOAD_DYLINKER: i64 = 0xe;
const LC_SEGMENT_64: i64 = 0x19;
const LC_CODE_SIGNATURE: i64 = 0x1d;
const LC_BUILD_VERSION: i64 = 0x32;
const LC_MAIN: i64 = 0x80000028;
const LC_DYLD_CHAINED_FIXUPS: i64 = 0x80000034;

const PAGE_SIZE: i64 = 0x4000;
const CS_PAGE_SIZE: i64 = 0x1000;
const TEXT_VMADDR: i64 = 0x100000000;

// Section types and flags.
const SECTION_TYPE_MASK: i64 = 0xff;
const S_REGULAR: i64 = 0x0;
const S_ZEROFILL: i64 = 0x1;
const S_CSTRING_LITERALS: i64 = 0x2;
const S_NON_LAZY_SYMBOL_POINTERS: i64 = 0x6;
const S_SYMBOL_STUBS: i64 = 0x8;
const S_MOD_INIT_FUNC_POINTERS: i64 = 0x9;
const S_THREAD_LOCAL_REGULAR: i64 = 0x11;
const S_THREAD_LOCAL_ZEROFILL: i64 = 0x12;
const S_THREAD_LOCAL_VARIABLES: i64 = 0x13;
const S_ATTR_PURE_INSTRUCTIONS: i64 = 0x80000000;
const S_ATTR_SOME_INSTRUCTIONS: i64 = 0x00000400;
const SG_READ_ONLY: i64 = 0x10;

// Symbol table flags.
const N_STAB: i64 = 0xe0;
const N_TYPE: i64 = 0x0e;
const N_EXT: i64 = 0x01;
const N_UNDF: i64 = 0x0;
const N_ABS: i64 = 0x2;
const N_SECT: i64 = 0xe;
const N_WEAK_REF: i64 = 0x0040;
const N_WEAK_DEF: i64 = 0x0080;

// ARM64 relocation types.
const ARM64_RELOC_UNSIGNED: i64 = 0;
const ARM64_RELOC_SUBTRACTOR: i64 = 1;
const ARM64_RELOC_BRANCH26: i64 = 2;
const ARM64_RELOC_PAGE21: i64 = 3;
const ARM64_RELOC_PAGEOFF12: i64 = 4;
const ARM64_RELOC_GOT_LOAD_PAGE21: i64 = 5;
const ARM64_RELOC_GOT_LOAD_PAGEOFF12: i64 = 6;
const ARM64_RELOC_POINTER_TO_GOT: i64 = 7;
const ARM64_RELOC_TLVP_LOAD_PAGE21: i64 = 8;
const ARM64_RELOC_TLVP_LOAD_PAGEOFF12: i64 = 9;
const ARM64_RELOC_ADDEND: i64 = 10;

// Chained fixups constants.
const DYLD_CHAINED_PTR_64_OFFSET: i64 = 6;
const DYLD_CHAINED_PTR_START_NONE: i64 = 0xffff;
const DYLD_CHAINED_IMPORT: i64 = 1;

// Code signing constants (big-endian).
const CSMAGIC_CODEDIRECTORY: i64 = 0xfade0c02;
const CSMAGIC_EMBEDDED_SIGNATURE: i64 = 0xfade0cc0;
const CS_ADHOC_LINKER_SIGNED: i64 = 0x00020002;
const CS_CD_VERSION: i64 = 0x00020400;
const CS_HASHTYPE_SHA256: i64 = 2;
const CS_EXECSEG_MAIN_BINARY: i64 = 1;

// Output section kinds.
const OUT_TEXT: i64 = 0;
const OUT_STUBS: i64 = 1;
const OUT_TEXT_CONST: i64 = 2;
const OUT_CSTRING: i64 = 3;
const OUT_EXCEPT_TAB: i64 = 4;
const OUT_GOT: i64 = 5;
const OUT_DATA_CONST: i64 = 6;
const OUT_MOD_INIT: i64 = 7;
const OUT_DATA: i64 = 8;
const OUT_THREAD_VARS: i64 = 9;
const OUT_THREAD_DATA: i64 = 10;
const OUT_THREAD_BSS: i64 = 11;
const OUT_BSS: i64 = 12;
const OUT_COMMON: i64 = 13;
const OUT_COUNT: usize = 14;

export type MachOLinkOptions = {
  entry?: string;
  identifier?: string;
  sysroot?: string;
  extraDylibSymbols?: string[];
  noDefaultDylib?: boolean;
};

export type MachOInputObject = {
  name: string;
  bytes: u8[];
};

type ParsedReloc = {
  address: i64;
  symbolNum: i64;
  pcrel: boolean;
  length: i64;
  isExtern: boolean;
  relType: i64;
};

type ParsedSection = {
  sectName: string;
  segName: string;
  addr: i64;
  size: i64;
  offset: i64;
  align: i64;
  flags: i64;
  bytes: u8[];
  relocs: ParsedReloc[];
  outKind: i64;
  outOffset: i64;
  skipped: boolean;
};

type ParsedSymbol = {
  name: string;
  nType: i64;
  nSect: i64;
  nDesc: i64;
  nValue: i64;
};

type ParsedObject = {
  name: string;
  sections: ParsedSection[];
  symbols: ParsedSymbol[];
};

type GlobalDef = {
  kind: i64; // 0 = section, 1 = common, 2 = abs, 3 = dylib import
  objIdx: i64;
  sectIdx: i64;
  offset: i64;
  size: i64;
  align: i64;
  weak: boolean;
  absValue: i64;
  importOrdinal: i64;
  commonOffset: i64;
  sourceName: string;
};

type OutSection = {
  kind: i64;
  segName: string;
  sectName: string;
  flags: i64;
  reserved2: i64;
  align: i64;
  bytes: u8[];
  zerofillSize: i64;
  vmaddr: i64;
  fileoff: i64;
  size: i64;
};

type FixupEntry = {
  segIdx: i64; // 0 = __DATA_CONST, 1 = __DATA
  segOffset: i64;
  isBind: boolean;
  ordinal: i64;
  addend: i64;
  targetOffset: i64;
};

// Little-endian binary readers.
function rdU8(buf: Ref<u8[]>, off: i64): i64 {
  if (off < 0 || (off as usize) >= buf.length) return 0;
  return buf[off as usize]! as i64;
}

function rdU16LE(buf: Ref<u8[]>, off: i64): i64 {
  return rdU8(buf, off) | (rdU8(buf, off + 1) << 8);
}

function rdU32LE(buf: Ref<u8[]>, off: i64): i64 {
  return (
    rdU8(buf, off) |
    (rdU8(buf, off + 1) << 8) |
    (rdU8(buf, off + 2) << 16) |
    (rdU8(buf, off + 3) << 24)
  );
}

function rdI32LE(buf: Ref<u8[]>, off: i64): i64 {
  const v = rdU32LE(buf, off);
  return (v & 0x80000000) !== 0 ? v - 0x100000000 : v;
}

function rdU64LE(buf: Ref<u8[]>, off: i64): i64 {
  let v: i64 = 0;
  for (let i: i64 = 0; i < 8; i++) v |= rdU8(buf, off + i) << (i * 8);
  return v;
}

function rdFixedString(buf: Ref<u8[]>, off: i64, maxLen: i64): string {
  let bytes: u8[] = [];
  for (let i: i64 = 0; i < maxLen; i++) {
    const b = rdU8(buf, off + i);
    if (b === 0) break;
    bytes.push(b as u8);
  }
  return new TextDecoder().decode(bytes);
}

function rdCString(buf: Ref<u8[]>, off: i64, limit: i64): string {
  let bytes: u8[] = [];
  let p = off;
  while (p < limit && (p as usize) < buf.length) {
    const b = buf[p as usize]!;
    if (b === 0) break;
    bytes.push(b);
    p++;
  }
  return new TextDecoder().decode(bytes);
}

// Little-endian binary writers.
function wrU16LE(out: Mut<u8[]>, v: i64): void {
  out.push((v & 0xff) as u8);
  out.push(((v >> 8) & 0xff) as u8);
}

function wrU32LE(out: Mut<u8[]>, v: i64): void {
  out.push((v & 0xff) as u8);
  out.push(((v >> 8) & 0xff) as u8);
  out.push(((v >> 16) & 0xff) as u8);
  out.push(((v >> 24) & 0xff) as u8);
}

function wrU64LE(out: Mut<u8[]>, v: i64): void {
  for (let i: i64 = 0; i < 8; i++) out.push(((v >> (i * 8)) & 0xff) as u8);
}

function patchU32LE(buf: Mut<u8[]>, off: i64, v: i64): void {
  buf[off as usize] = (v & 0xff) as u8;
  buf[(off + 1) as usize] = ((v >> 8) & 0xff) as u8;
  buf[(off + 2) as usize] = ((v >> 16) & 0xff) as u8;
  buf[(off + 3) as usize] = ((v >> 24) & 0xff) as u8;
}

function patchU64LE(buf: Mut<u8[]>, off: i64, v: i64): void {
  for (let i: i64 = 0; i < 8; i++)
    buf[(off + i) as usize] = ((v >> (i * 8)) & 0xff) as u8;
}

// Big-endian binary writers (for LC_CODE_SIGNATURE).
function wrU32BE(out: Mut<u8[]>, v: i64): void {
  out.push(((v >> 24) & 0xff) as u8);
  out.push(((v >> 16) & 0xff) as u8);
  out.push(((v >> 8) & 0xff) as u8);
  out.push((v & 0xff) as u8);
}

function wrU64BE(out: Mut<u8[]>, v: i64): void {
  for (let i: i64 = 7; i >= 0; i--) out.push(((v >> (i * 8)) & 0xff) as u8);
}

function wrFixed(out: Mut<u8[]>, text: string, width: i64): void {
  const raw = new TextEncoder().encode(text);
  for (let i: i64 = 0; i < width; i++)
    out.push((i as usize) < raw.length ? raw[i as usize]! : (0 as u8));
}

function alignUp(v: i64, a: i64): i64 {
  if (a <= 1) return v;
  const rem = v % a;
  return rem === 0 ? v : v + (a - rem);
}

function pow2(exp: i64): i64 {
  if (exp <= 0) return 1;
  if (exp >= 14) return PAGE_SIZE;
  return (1 as i64) << exp;
}

// Maps an input Mach-O section to one of our output section buckets, or -1 if skipped.
function classifySection(seg: string, sect: string, flags: i64): i64 {
  if (seg === "__LD" || seg === "__DWARF" || seg === "__LLVM") return -1;
  if (sect === "__compact_unwind" || sect === "__eh_frame") return -1;
  if (sect.startsWith("__debug_")) return -1;

  const stype = flags & SECTION_TYPE_MASK;
  if (stype === S_MOD_INIT_FUNC_POINTERS || sect === "__mod_init_func")
    return OUT_MOD_INIT;
  if (stype === S_THREAD_LOCAL_VARIABLES || sect === "__thread_vars")
    return OUT_THREAD_VARS;
  if (stype === S_THREAD_LOCAL_REGULAR || sect === "__thread_data")
    return OUT_THREAD_DATA;
  if (stype === S_THREAD_LOCAL_ZEROFILL || sect === "__thread_bss")
    return OUT_THREAD_BSS;
  if (stype === S_ZEROFILL || sect === "__bss") return OUT_BSS;
  if (sect === "__common") return OUT_COMMON;

  if (seg === "__TEXT") {
    if (sect === "__text" || (flags & S_ATTR_PURE_INSTRUCTIONS) !== 0)
      return OUT_TEXT;
    if (stype === S_CSTRING_LITERALS || sect === "__cstring")
      return OUT_CSTRING;
    if (sect === "__gcc_except_tab") return OUT_EXCEPT_TAB;
    return OUT_TEXT_CONST;
  }
  if (seg === "__DATA_CONST") {
    return OUT_DATA_CONST;
  }
  if (seg === "__DATA") {
    if (sect === "__const") return OUT_DATA_CONST;
    return OUT_DATA;
  }
  return OUT_DATA;
}

// Parses a single arm64 Mach-O 64-bit relocatable object (.o).
/** @throws {Error} */
function parseMachOObject(name: string, buf: Ref<u8[]>): ParsedObject {
  if (buf.length < 32)
    throw new Error(`macholink: '${name}' is too small to be a Mach-O object`);
  const magic = rdU32LE(buf, 0);
  if (magic !== MH_MAGIC_64)
    throw new Error(
      `macholink: '${name}' is not a 64-bit little-endian Mach-O object`,
    );
  const cputype = rdU32LE(buf, 4);
  if (cputype !== CPU_TYPE_ARM64)
    throw new Error(
      `macholink: '${name}' is not an arm64 Mach-O object (cputype 0x${cputype.toString(16)})`,
    );
  const filetype = rdU32LE(buf, 12);
  if (filetype !== MH_OBJECT)
    throw new Error(
      `macholink: '${name}' is not a relocatable Mach-O object (filetype ${filetype})`,
    );
  const ncmds = rdU32LE(buf, 16);
  const sizeofcmds = rdU32LE(buf, 20);
  const cmdsEnd = 32 + sizeofcmds;
  if (ncmds < 0 || sizeofcmds < 0 || (cmdsEnd as usize) > buf.length)
    throw new Error(`macholink: '${name}' has truncated load commands`);

  let sections: ParsedSection[] = [];
  let symbols: ParsedSymbol[] = [];
  let cmdOff: i64 = 32;
  for (let i: i64 = 0; i < ncmds; i++) {
    if (cmdOff + 8 > cmdsEnd)
      throw new Error(`macholink: '${name}' has truncated load command ${i}`);
    const cmd = rdU32LE(buf, cmdOff);
    const cmdsize = rdU32LE(buf, cmdOff + 4);
    if (cmdsize < 8 || cmdOff + cmdsize > cmdsEnd)
      throw new Error(`macholink: '${name}' has invalid load command size`);

    if (cmd === LC_SEGMENT_64) {
      if (cmdsize < 72)
        throw new Error(
          `macholink: '${name}' has truncated LC_SEGMENT_64 command`,
        );
      const nsects = rdU32LE(buf, cmdOff + 64);
      if (nsects < 0 || 72 + nsects * 80 > cmdsize)
        throw new Error(
          `macholink: '${name}' has invalid LC_SEGMENT_64 section count (${nsects})`,
        );
      let sectOff = cmdOff + 72;
      for (let s: i64 = 0; s < nsects; s++) {
        if ((sectOff + 80) as usize > buf.length)
          throw new Error(
            `macholink: '${name}' has truncated section header ${s}`,
          );
        const sectName = rdFixedString(buf, sectOff, 16);
        const segName = rdFixedString(buf, sectOff + 16, 16);
        const addr = rdU64LE(buf, sectOff + 32);
        const size = rdU64LE(buf, sectOff + 40);
        if (size < 0)
          throw new Error(
            `macholink: '${name}' section ${segName},${sectName} has negative size`,
          );
        const offset = rdU32LE(buf, sectOff + 48);
        const align = rdU32LE(buf, sectOff + 52);
        const reloff = rdU32LE(buf, sectOff + 56);
        const nreloc = rdU32LE(buf, sectOff + 60);
        const flags = rdU32LE(buf, sectOff + 64);
        const outKind = classifySection(segName, sectName, flags);
        const skipped = outKind < 0;
        const stype = flags & SECTION_TYPE_MASK;
        const isZeroFill =
          stype === S_ZEROFILL || stype === S_THREAD_LOCAL_ZEROFILL;
        let bytes: u8[] = [];
        if (!skipped && !isZeroFill && size > 0) {
          if (offset < 0 || (offset + size) as usize > buf.length)
            throw new Error(
              `macholink: '${name}' section ${segName},${sectName} exceeds file size`,
            );
          bytes = buf.slice(offset, offset + size);
        }
        let relocs: ParsedReloc[] = [];
        if (!skipped && nreloc > 0) {
          if (reloff < 0 || nreloc < 0 || (reloff + nreloc * 8) as usize > buf.length)
            throw new Error(
              `macholink: '${name}' relocations for ${segName},${sectName} exceed file size`,
            );
          for (let r: i64 = 0; r < nreloc; r++) {
            const ro = reloff + r * 8;
            const rAddr = rdI32LE(buf, ro);
            const rInfo = rdU32LE(buf, ro + 4);
            relocs.push({
              address: rAddr,
              symbolNum: rInfo & 0xffffff,
              pcrel: ((rInfo >> 24) & 1) !== 0,
              length: (rInfo >> 25) & 3,
              isExtern: ((rInfo >> 27) & 1) !== 0,
              relType: (rInfo >> 28) & 0xf,
            });
          }
        }
        sections.push({
          sectName,
          segName,
          addr,
          size,
          offset,
          align,
          flags,
          bytes,
          relocs,
          outKind,
          outOffset: 0,
          skipped,
        });
        sectOff += 80;
      }
    } else if (cmd === LC_SYMTAB) {
      if (cmdsize < 24)
        throw new Error(`macholink: '${name}' has truncated LC_SYMTAB command`);
      const symoff = rdU32LE(buf, cmdOff + 8);
      const nsyms = rdU32LE(buf, cmdOff + 12);
      const stroff = rdU32LE(buf, cmdOff + 16);
      const strsize = rdU32LE(buf, cmdOff + 20);
      if (
        symoff < 0 ||
        nsyms < 0 ||
        (symoff + nsyms * 16) as usize > buf.length
      )
        throw new Error(`macholink: '${name}' has truncated symbol table`);
      if (
        stroff < 0 ||
        strsize < 0 ||
        (stroff + strsize) as usize > buf.length
      )
        throw new Error(`macholink: '${name}' has truncated string table`);
      const strLimit = stroff + strsize;
      for (let k: i64 = 0; k < nsyms; k++) {
        const so = symoff + k * 16;
        const strx = rdU32LE(buf, so);
        const nType = rdU8(buf, so + 4);
        const nSect = rdU8(buf, so + 5);
        const nDesc = rdU16LE(buf, so + 6);
        const nValue = rdU64LE(buf, so + 8);
        const symName =
          strx === 0 ? "" : rdCString(buf, stroff + strx, strLimit);
        symbols.push({ name: symName, nType, nSect, nDesc, nValue });
      }
    }
    cmdOff += cmdsize;
  }
  return { name, sections, symbols };
}

// Checks whether a byte buffer starts with the BSD/GNU archive magic `!<arch>\n`.
function isArchiveBytes(buf: Ref<u8[]>): boolean {
  if (buf.length < 8) return false;
  return (
    buf[0]! === 0x21 &&
    buf[1]! === 0x3c &&
    buf[2]! === 0x61 &&
    buf[3]! === 0x72 &&
    buf[4]! === 0x63 &&
    buf[5]! === 0x68 &&
    buf[6]! === 0x3e &&
    buf[7]! === 0x0a
  );
}

// Parses decimal ASCII integer from an ar header field.
function parseArDecimal(buf: Ref<u8[]>, off: i64, len: i64): i64 {
  let v: i64 = 0;
  let seen = false;
  for (let i: i64 = 0; i < len; i++) {
    const c = rdU8(buf, off + i);
    if (c === 32) {
      if (seen) break;
      continue;
    }
    if (c < 48 || c > 57) break;
    v = v * 10 + (c - 48);
    seen = true;
  }
  return v;
}

// Parses a BSD/GNU static archive (.a) into its member Mach-O objects.
/** @throws {Error} */
function parseArchive(archiveName: string, buf: Ref<u8[]>): ParsedObject[] {
  let members: ParsedObject[] = [];
  let pos: i64 = 8;
  while ((pos + 60) as usize <= buf.length) {
    if (pos % 2 !== 0) pos++;
    if ((pos + 60) as usize > buf.length) break;
    if (rdU8(buf, pos + 58) !== 0x60 || rdU8(buf, pos + 59) !== 0x0a)
      throw new Error(
        `macholink: '${archiveName}' has invalid archive member header at offset ${pos}`,
      );
    let memberName = rdFixedString(buf, pos, 16).trim();
    const rawSize = parseArDecimal(buf, pos + 48, 10);
    if (rawSize < 0)
      throw new Error(
        `macholink: '${archiveName}' has negative archive member size at offset ${pos}`,
      );
    const nextPos = pos + 60 + rawSize;
    if (nextPos as usize > buf.length)
      throw new Error(
        `macholink: '${archiveName}' member '${memberName}' is truncated`,
      );
    let dataOff = pos + 60;
    let dataLen = rawSize;
    if (memberName.startsWith("#1/")) {
      const nameLen = parseArDecimal(
        new TextEncoder().encode(memberName.slice(3)),
        0,
        (memberName.length as i64) - 3,
      );
      if (
        nameLen < 0 ||
        nameLen > rawSize ||
        (dataOff + nameLen) as usize > buf.length
      )
        throw new Error(
          `macholink: '${archiveName}' has invalid BSD extended member name length ${nameLen} at offset ${pos}`,
        );
      memberName = rdFixedString(buf, dataOff, nameLen);
      dataOff += nameLen;
      dataLen -= nameLen;
    } else if (memberName.endsWith("/")) {
      memberName = memberName.slice(0, (memberName.length as i64) - 1);
    }
    if (
      memberName !== "__.SYMDEF" &&
      memberName !== "__.SYMDEF SORTED" &&
      memberName !== "" &&
      memberName !== "/" &&
      memberName !== "//"
    ) {
      const slice = buf.slice(dataOff, dataOff + dataLen);
      if (slice.length >= 4 && rdU32LE(slice, 0) === MH_MAGIC_64) {
        members.push(parseMachOObject(`${archiveName}(${memberName})`, slice));
      }
    }
    pos = nextPos;
  }
  return members;
}

// Built-in fallback list of core libSystem.B.dylib symbols used when no SDK .tbd is available.
const BUILTIN_LIBSYSTEM_SYMBOLS: string[] = [
  "_write",
  "_read",
  "_open",
  "_close",
  "_puts",
  "_putchar",
  "_printf",
  "_fprintf",
  "_sprintf",
  "_snprintf",
  "_vsnprintf",
  "_fflush",
  "_fwrite",
  "_fread",
  "_fopen",
  "_fclose",
  "_exit",
  "__exit",
  "_abort",
  "_malloc",
  "_calloc",
  "_realloc",
  "_free",
  "_memcpy",
  "_memmove",
  "_memset",
  "_memcmp",
  "_bzero",
  "___bzero",
  "_strlen",
  "_strcmp",
  "_strncmp",
  "_strcpy",
  "_strncpy",
  "_strchr",
  "_strrchr",
  "_strstr",
  "_strdup",
  "_getenv",
  "_atoi",
  "_strtol",
  "_strtoll",
  "_strtoul",
  "_strtoull",
  "_strtod",
  "_isatty",
  "_fstat",
  "_stat",
  "_lstat",
  "_mkdir",
  "_unlink",
  "_rmdir",
  "_rename",
  "_getcwd",
  "_chdir",
  "_chmod",
  "_getpid",
  "_time",
  "_gettimeofday",
  "_clock_gettime",
  "_usleep",
  "_nanosleep",
  "_mmap",
  "_munmap",
  "_mprotect",
  "_pthread_create",
  "_pthread_join",
  "_pthread_mutex_init",
  "_pthread_mutex_lock",
  "_pthread_mutex_unlock",
  "_pthread_mutex_destroy",
  "_pthread_self",
  "__tlv_bootstrap",
  "___gcc_personality_v0",
  "___stack_chk_fail",
  "___stack_chk_guard",
  "___error",
  "___stdinp",
  "___stdoutp",
  "___stderrp",
];

// Parses exported arm64 symbols from a macOS .tbd (TBD v4) stub file.
function parseTbdSymbols(text: string): Set<string> {
  let out = new Set<string>();
  const lines = text.split("\n");
  let inExports = false;
  let targetMatches = false;
  let inSymbols = false;

  for (let i: usize = 0; i < lines.length; i++) {
    const raw = lines[i]!;
    const trimmed = raw.trim();
    if (trimmed === "" || trimmed.startsWith("#")) continue;
    if (trimmed.startsWith("---")) {
      inExports = false;
      targetMatches = false;
      inSymbols = false;
      continue;
    }
    if (!raw.startsWith(" ") && !raw.startsWith("\t")) {
      inExports = trimmed === "exports:";
      targetMatches = false;
      inSymbols = false;
      continue;
    }
    if (!inExports) continue;
    if (trimmed.startsWith("- targets:") || trimmed.startsWith("targets:")) {
      inSymbols = false;
      let block = trimmed;
      while (!block.includes("]") && i + 1 < lines.length) {
        i++;
        block = `${block} ${lines[i]!.trim()}`;
      }
      targetMatches =
        block.includes("arm64-macos") || block.includes("arm64e-macos");
      continue;
    }
    if (trimmed.startsWith("symbols:")) {
      if (!targetMatches) {
        inSymbols = false;
        continue;
      }
      inSymbols = true;
      const open = trimmed.indexOf("[");
      if (open >= 0) {
        const rest = trimmed.slice(open + 1);
        inSymbols = collectTbdSymbolSlice(rest, out);
      }
      continue;
    }
    if (inSymbols) {
      inSymbols = collectTbdSymbolSlice(trimmed, out);
    }
  }
  return out;
}

// Extracts comma-separated symbol names from one line of a .tbd `symbols: [ ... ]` list.
// Returns true if the bracketed list continues on subsequent lines.
function collectTbdSymbolSlice(slice: string, out: Mut<Set<string>>): boolean {
  const close = slice.indexOf("]");
  const body = close >= 0 ? slice.slice(0, close) : slice;
  const parts = body.split(",");
  for (const part of parts) {
    let sym = part.trim();
    if (sym.length >= 2 && sym.startsWith("'") && sym.endsWith("'")) {
      sym = sym.slice(1, (sym.length as i64) - 1);
    } else if (sym.length >= 2 && sym.startsWith('"') && sym.endsWith('"')) {
      sym = sym.slice(1, (sym.length as i64) - 1);
    }
    if (sym !== "") out.add(sym);
  }
  return close < 0;
}

// Loads the set of symbols exported by /usr/lib/libSystem.B.dylib from the macOS SDK .tbd
// if present, falling back to BUILTIN_LIBSYSTEM_SYMBOLS.
function loadLibSystemSymbols(options: Ref<MachOLinkOptions>): Set<string> {
  let syms = new Set<string>();
  if (options.extraDylibSymbols !== undefined) {
    for (const s of options.extraDylibSymbols!) syms.add(s);
  }
  if (options.noDefaultDylib === true) return syms;

  let candidates: string[] = [];
  if (options.sysroot !== undefined && options.sysroot! !== "") {
    candidates.push(`${options.sysroot!}/usr/lib/libSystem.B.tbd`);
  }
  const sdkRoot = process.env["SDKROOT"];
  if (sdkRoot !== undefined && sdkRoot !== "") {
    candidates.push(`${sdkRoot}/usr/lib/libSystem.B.tbd`);
  }
  candidates.push(
    "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk/usr/lib/libSystem.B.tbd",
  );
  candidates.push(
    "/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk/usr/lib/libSystem.B.tbd",
  );

  for (const path of candidates) {
    if (existsSync(path)) {
      try {
        const text = readFileSync(path, "utf8");
        const parsed = parseTbdSymbols(text);
        for (const s of parsed) syms.add(s);
        return syms;
      } catch (_e) {
        // Fall through to next candidate or built-in list.
      }
    }
  }
  for (const s of BUILTIN_LIBSYSTEM_SYMBOLS) syms.add(s);
  return syms;
}

// Adds a parsed object's global definitions to `globals`, checking for duplicate strong symbols.
/** @throws {Error} */
function registerObjectSymbols(
  obj: Ref<ParsedObject>,
  objIdx: i64,
  globals: Mut<Map<string, GlobalDef>>,
): void {
  for (const sym of obj.symbols) {
    if ((sym.nType & N_STAB) !== 0) continue;
    if ((sym.nType & N_EXT) === 0) continue;
    const baseType = sym.nType & N_TYPE;
    const isWeakDef = (sym.nDesc & N_WEAK_DEF) !== 0;

    if (baseType === N_SECT && sym.nSect > 0) {
      const sectIdx = sym.nSect - 1;
      if (sectIdx < 0 || (sectIdx as usize) >= obj.sections.length) continue;
      const sect: Ref<ParsedSection> = obj.sections[sectIdx as usize]!;
      if (sect.skipped) continue;
      const offInSect = sym.nValue - sect.addr;
      const existing = globals.get(sym.name);
      if (existing !== undefined) {
        if (existing.kind === 1) {
          // Defined symbol overrides tentative/common symbol.
          globals.set(sym.name, {
            kind: 0,
            objIdx,
            sectIdx,
            offset: offInSect,
            size: 0,
            align: 1,
            weak: isWeakDef,
            absValue: 0,
            importOrdinal: -1,
            commonOffset: 0,
            sourceName: obj.name,
          });
        } else if (!existing.weak && !isWeakDef) {
          throw new Error(
            `macholink: duplicate symbol '${sym.name}' in '${obj.name}' (previously defined in '${existing.sourceName}')`,
          );
        } else if (existing.weak && !isWeakDef) {
          globals.set(sym.name, {
            kind: 0,
            objIdx,
            sectIdx,
            offset: offInSect,
            size: 0,
            align: 1,
            weak: false,
            absValue: 0,
            importOrdinal: -1,
            commonOffset: 0,
            sourceName: obj.name,
          });
        }
      } else {
        globals.set(sym.name, {
          kind: 0,
          objIdx,
          sectIdx,
          offset: offInSect,
          size: 0,
          align: 1,
          weak: isWeakDef,
          absValue: 0,
          importOrdinal: -1,
          commonOffset: 0,
          sourceName: obj.name,
        });
      }
    } else if (baseType === N_UNDF && sym.nValue > 0) {
      // Tentative / common symbol.
      const commAlignExp = (sym.nDesc >> 8) & 0x0f;
      const commAlign = commAlignExp > 0 ? pow2(commAlignExp) : 8;
      const existing = globals.get(sym.name);
      if (existing === undefined) {
        globals.set(sym.name, {
          kind: 1,
          objIdx,
          sectIdx: -1,
          offset: 0,
          size: sym.nValue,
          align: commAlign,
          weak: false,
          absValue: 0,
          importOrdinal: -1,
          commonOffset: 0,
          sourceName: obj.name,
        });
      } else if (existing.kind === 1) {
        const mergedSize =
          sym.nValue > existing.size ? sym.nValue : existing.size;
        const mergedAlign =
          commAlign > existing.align ? commAlign : existing.align;
        globals.set(sym.name, {
          ...existing,
          size: mergedSize,
          align: mergedAlign,
        });
      }
    } else if (baseType === N_ABS) {
      const existing = globals.get(sym.name);
      if (existing === undefined || (existing.weak && !isWeakDef)) {
        globals.set(sym.name, {
          kind: 2,
          objIdx,
          sectIdx: -1,
          offset: 0,
          size: 0,
          align: 1,
          weak: isWeakDef,
          absValue: sym.nValue,
          importOrdinal: -1,
          commonOffset: 0,
          sourceName: obj.name,
        });
      } else if (!existing.weak && !isWeakDef) {
        throw new Error(
          `macholink: duplicate symbol '${sym.name}' in '${obj.name}' (previously defined in '${existing.sourceName}')`,
        );
      }
    }
  }
}

// Collects names of external symbols defined by an archive member.
function archiveMemberDefines(member: Ref<ParsedObject>): string[] {
  let defs: string[] = [];
  for (const sym of member.symbols) {
    if ((sym.nType & N_STAB) !== 0) continue;
    if ((sym.nType & N_EXT) === 0) continue;
    const baseType = sym.nType & N_TYPE;
    if (
      (baseType === N_SECT && sym.nSect > 0) ||
      (baseType === N_UNDF && sym.nValue > 0) ||
      baseType === N_ABS
    ) {
      defs.push(sym.name);
    }
  }
  return defs;
}

// Collects currently undefined external symbols across all loaded objects.
function collectUndefinedSymbols(
  objects: Ref<ParsedObject[]>,
  globals: Ref<Map<string, GlobalDef>>,
): Set<string> {
  let undefs = new Set<string>();
  for (const obj of objects) {
    for (const sym of obj.symbols) {
      if ((sym.nType & N_STAB) !== 0) continue;
      if ((sym.nType & N_EXT) === 0) continue;
      const baseType = sym.nType & N_TYPE;
      if (baseType === N_UNDF && sym.nValue === 0) {
        if (!globals.has(sym.name)) undefs.add(sym.name);
      }
    }
  }
  return undefs;
}

// Creates the initial table of output section buckets.
function makeOutSections(): OutSection[] {
  let out: OutSection[] = [];
  const defs: {
    kind: i64;
    seg: string;
    sect: string;
    flags: i64;
    r2: i64;
    align: i64;
  }[] = [
    {
      kind: OUT_TEXT,
      seg: "__TEXT",
      sect: "__text",
      flags: S_REGULAR | S_ATTR_PURE_INSTRUCTIONS | S_ATTR_SOME_INSTRUCTIONS,
      r2: 0,
      align: 2,
    },
    {
      kind: OUT_STUBS,
      seg: "__TEXT",
      sect: "__stubs",
      flags: S_SYMBOL_STUBS | S_ATTR_PURE_INSTRUCTIONS | S_ATTR_SOME_INSTRUCTIONS,
      r2: 12,
      align: 2,
    },
    {
      kind: OUT_TEXT_CONST,
      seg: "__TEXT",
      sect: "__const",
      flags: S_REGULAR,
      r2: 0,
      align: 4,
    },
    {
      kind: OUT_CSTRING,
      seg: "__TEXT",
      sect: "__cstring",
      flags: S_CSTRING_LITERALS,
      r2: 0,
      align: 0,
    },
    {
      kind: OUT_EXCEPT_TAB,
      seg: "__TEXT",
      sect: "__gcc_except_tab",
      flags: S_REGULAR,
      r2: 0,
      align: 2,
    },
    {
      kind: OUT_GOT,
      seg: "__DATA_CONST",
      sect: "__got",
      flags: S_NON_LAZY_SYMBOL_POINTERS,
      r2: 0,
      align: 3,
    },
    {
      kind: OUT_DATA_CONST,
      seg: "__DATA_CONST",
      sect: "__const",
      flags: S_REGULAR,
      r2: 0,
      align: 4,
    },
    {
      kind: OUT_MOD_INIT,
      seg: "__DATA_CONST",
      sect: "__mod_init_func",
      flags: S_MOD_INIT_FUNC_POINTERS,
      r2: 0,
      align: 3,
    },
    {
      kind: OUT_DATA,
      seg: "__DATA",
      sect: "__data",
      flags: S_REGULAR,
      r2: 0,
      align: 4,
    },
    {
      kind: OUT_THREAD_VARS,
      seg: "__DATA",
      sect: "__thread_vars",
      flags: S_THREAD_LOCAL_VARIABLES,
      r2: 0,
      align: 3,
    },
    {
      kind: OUT_THREAD_DATA,
      seg: "__DATA",
      sect: "__thread_data",
      flags: S_THREAD_LOCAL_REGULAR,
      r2: 0,
      align: 4,
    },
    {
      kind: OUT_THREAD_BSS,
      seg: "__DATA",
      sect: "__thread_bss",
      flags: S_THREAD_LOCAL_ZEROFILL,
      r2: 0,
      align: 4,
    },
    {
      kind: OUT_BSS,
      seg: "__DATA",
      sect: "__bss",
      flags: S_ZEROFILL,
      r2: 0,
      align: 4,
    },
    {
      kind: OUT_COMMON,
      seg: "__DATA",
      sect: "__common",
      flags: S_ZEROFILL,
      r2: 0,
      align: 3,
    },
  ];
  for (const d of defs) {
    out.push({
      kind: d.kind,
      segName: d.seg,
      sectName: d.sect,
      flags: d.flags,
      reserved2: d.r2,
      align: d.align,
      bytes: [],
      zerofillSize: 0,
      vmaddr: 0,
      fileoff: 0,
      size: 0,
    });
  }
  return out;
}

function isZeroFillOut(kind: i64): boolean {
  return kind === OUT_THREAD_BSS || kind === OUT_BSS || kind === OUT_COMMON;
}

// Patches an arm64 ADRP instruction with the signed 21-bit page delta.
/** @throws {Error} */
function patchAdrp(
  bytes: Mut<u8[]>,
  off: i64,
  placeAddr: i64,
  targetAddr: i64,
  context: string,
): void {
  const targetPage = targetAddr & ~0xfff;
  const placePage = placeAddr & ~0xfff;
  const pages = (targetPage - placePage) >> 12;
  if (pages < -1048576 || pages > 1048575)
    throw new Error(
      `macholink: ${context} page delta out of +-4 GiB range (${pages} pages)`,
    );
  const insn = rdU32LE(bytes, off);
  const immlo = pages & 3;
  const immhi = (pages >> 2) & 0x7ffff;
  const patched = (insn & 0x9f00001f) | (immlo << 29) | (immhi << 5);
  patchU32LE(bytes, off, patched);
}

// Patches an arm64 ADD or LDR/STR unsigned-offset instruction with the 12-bit page offset.
/** @throws {Error} */
function patchPageOff12(
  bytes: Mut<u8[]>,
  off: i64,
  targetAddr: i64,
  context: string,
): void {
  const insn = rdU32LE(bytes, off);
  const pageOff = targetAddr & 0xfff;
  let shift: i64 = 0;
  // LDR/STR (unsigned offset): bits 27..24 = 1001 or 1101 -> (insn & 0x3b000000) === 0x39000000.
  if ((insn & 0x3b000000) === 0x39000000) {
    const size = (insn >> 30) & 3;
    const isSimd = (insn & 0x04000000) !== 0;
    const is128 = isSimd && size === 0 && ((insn >> 23) & 1) !== 0;
    shift = is128 ? 4 : size;
  }
  const mask = ((1 as i64) << shift) - 1;
  if ((pageOff & mask) !== 0)
    throw new Error(
      `macholink: ${context} page offset 0x${pageOff.toString(16)} is not ${1 << shift}-byte aligned`,
    );
  const imm12 = (pageOff >> shift) & 0xfff;
  const patched = (insn & 0xffc003ff) | (imm12 << 10);
  patchU32LE(bytes, off, patched);
}

// Builds a 12-byte arm64 stub: adrp x16, got@PAGE; ldr x16, [x16, got@PAGEOFF]; br x16.
/** @throws {Error} */
function encodeStub(stubAddr: i64, gotSlotAddr: i64, symName: string): u8[] {
  let code: u8[] = [];
  wrU32LE(code, 0x90000010); // adrp x16, #0
  wrU32LE(code, 0xf9400210); // ldr x16, [x16, #0]
  wrU32LE(code, 0xd61f0200); // br x16
  patchAdrp(code, 0, stubAddr, gotSlotAddr, `stub for '${symName}'`);
  patchPageOff12(code, 4, gotSlotAddr, `stub for '${symName}'`);
  return code;
}

// Encodes the LC_DYLD_CHAINED_FIXUPS payload and patches the chained fixup slots in-place
// inside `dataConstBytes` and `dataBytes`.
/** @throws {Error} */
function buildChainedFixups(
  segCount: i64,
  dataConstSegIdx: i64,
  dataConstVm: i64,
  dataConstBytes: Mut<u8[]>,
  dataSegIdx: i64,
  dataVm: i64,
  dataBytes: Mut<u8[]>,
  imports: Ref<{ name: string; weak: boolean }[]>,
  fixups: Ref<FixupEntry[]>,
): u8[] {
  // Partition fixups by segment: 0 = __DATA_CONST, 1 = __DATA.
  let dcFixups: FixupEntry[] = [];
  let dFixups: FixupEntry[] = [];
  for (const f of fixups) {
    if (f.segIdx === 0) dcFixups.push({ ...f });
    else dFixups.push({ ...f });
  }
  dcFixups.sort((a, b) => (a.segOffset < b.segOffset ? -1 : a.segOffset > b.segOffset ? 1 : 0));
  dFixups.sort((a, b) => (a.segOffset < b.segOffset ? -1 : a.segOffset > b.segOffset ? 1 : 0));

  const patchSegmentFixups = (
    list: Ref<FixupEntry[]>,
    segVm: i64,
    segBytes: Mut<u8[]>,
  ): u8[] => {
    if (list.length === 0) return [];
    const lastPage = list[list.length - 1]!.segOffset / PAGE_SIZE;
    const pageCount = lastPage + 1;
    let pageStarts: i64[] = new Array(pageCount as usize).fill(
      DYLD_CHAINED_PTR_START_NONE,
    );

    // Group and chain fixups within each 16 KiB page.
    let i: usize = 0;
    while (i < list.length) {
      const page = list[i]!.segOffset / PAGE_SIZE;
      let j = i + 1;
      while (j < list.length && list[j]!.segOffset / PAGE_SIZE === page) j++;
      pageStarts[page as usize] = list[i]!.segOffset - page * PAGE_SIZE;

      for (let k = i; k < j; k++) {
        const cur: Ref<FixupEntry> = list[k]!;
        if (cur.segOffset < 0 || (cur.segOffset & 3) !== 0)
          throw new Error(
            `macholink: chained fixup offset 0x${cur.segOffset.toString(16)} is not 4-byte aligned`,
          );
        const pageOff = cur.segOffset - page * PAGE_SIZE;
        if (pageOff > PAGE_SIZE - 8)
          throw new Error(
            `macholink: chained fixup at page offset 0x${pageOff.toString(16)} crosses a 16 KiB page boundary`,
          );
        if ((cur.segOffset + 8) as usize > segBytes.length)
          throw new Error(
            `macholink: chained fixup offset 0x${cur.segOffset.toString(16)} exceeds segment backing size`,
          );
        let nextStride: i64 = 0;
        if (k + 1 < j) {
          const delta = list[k + 1]!.segOffset - cur.segOffset;
          if (delta <= 0 || (delta & 3) !== 0)
            throw new Error(
              `macholink: chained fixup stride ${delta} at offset 0x${cur.segOffset.toString(16)} is not a positive multiple of 4`,
            );
          nextStride = delta >> 2;
        }
        let encoded: i64;
        if (cur.isBind) {
          if (cur.addend < 0 || cur.addend > 255)
            throw new Error(
              `macholink: chained bind addend ${cur.addend} exceeds 8-bit DYLD_CHAINED_PTR_64_OFFSET limit`,
            );
          encoded =
            ((1 as i64) << 63) |
            ((nextStride & 0xfff) << 51) |
            ((cur.addend & 0xff) << 24) |
            (cur.ordinal & 0xffffff);
        } else {
          encoded =
            ((nextStride & 0xfff) << 51) | (cur.targetOffset & 0xfffffffff);
        }
        patchU64LE(segBytes, cur.segOffset, encoded);
      }
      i = j;
    }

    let segInfo: u8[] = [];
    const rawSize = 22 + pageCount * 2;
    const paddedSize = alignUp(rawSize, 4);
    wrU32LE(segInfo, paddedSize);
    wrU16LE(segInfo, PAGE_SIZE);
    wrU16LE(segInfo, DYLD_CHAINED_PTR_64_OFFSET);
    wrU64LE(segInfo, segVm - TEXT_VMADDR);
    wrU32LE(segInfo, 0); // max_valid_pointer
    wrU16LE(segInfo, pageCount);
    for (const ps of pageStarts) wrU16LE(segInfo, ps);
    while ((segInfo.length as i64) < paddedSize) segInfo.push(0);
    return segInfo;
  };

  const dcInfo = patchSegmentFixups(dcFixups, dataConstVm, dataConstBytes);
  const dInfo = patchSegmentFixups(dFixups, dataVm, dataBytes);

  // Build dyld_chained_starts_in_image.
  let starts: u8[] = [];
  const startsHeaderSize = 4 + segCount * 4;
  let dcInfoOff: i64 = 0;
  let dInfoOff: i64 = 0;
  let cursor = alignUp(startsHeaderSize, 4);
  if (dcInfo.length > 0 && dataConstSegIdx >= 0) {
    dcInfoOff = cursor;
    cursor = alignUp(cursor + (dcInfo.length as i64), 4);
  }
  if (dInfo.length > 0 && dataSegIdx >= 0) {
    dInfoOff = cursor;
    cursor = alignUp(cursor + (dInfo.length as i64), 4);
  }

  wrU32LE(starts, segCount);
  for (let s: i64 = 0; s < segCount; s++) {
    if (s === dataConstSegIdx && dcInfoOff > 0) wrU32LE(starts, dcInfoOff);
    else if (s === dataSegIdx && dInfoOff > 0) wrU32LE(starts, dInfoOff);
    else wrU32LE(starts, 0);
  }
  while ((starts.length as i64) < dcInfoOff) starts.push(0);
  for (const b of dcInfo) starts.push(b);
  while (dInfoOff > 0 && (starts.length as i64) < dInfoOff) starts.push(0);
  for (const b of dInfo) starts.push(b);
  while (starts.length % 4 !== 0) starts.push(0);

  // Build imports table and symbols pool.
  let symPool: u8[] = [0]; // offset 0 reserved as empty string
  let importEntries: u8[] = [];
  for (const imp of imports) {
    const nameOff = symPool.length as i64;
    const raw = new TextEncoder().encode(imp.name);
    for (const b of raw) symPool.push(b);
    symPool.push(0);
    const libOrdinal: i64 = 1; // /usr/lib/libSystem.B.dylib
    const weakBit: i64 = imp.weak ? 1 : 0;
    const word =
      (libOrdinal & 0xff) | ((weakBit & 1) << 8) | ((nameOff & 0x7fffff) << 9);
    wrU32LE(importEntries, word);
  }

  const startsOffset: i64 = 32;
  const importsOffset = alignUp(startsOffset + (starts.length as i64), 4);
  const symbolsOffset = importsOffset + (importEntries.length as i64);

  let blob: u8[] = [];
  // dyld_chained_fixups_header (28 bytes + 4 bytes padding).
  wrU32LE(blob, 0); // fixups_version
  wrU32LE(blob, startsOffset);
  wrU32LE(blob, importsOffset);
  wrU32LE(blob, symbolsOffset);
  wrU32LE(blob, imports.length as i64);
  wrU32LE(blob, DYLD_CHAINED_IMPORT);
  wrU32LE(blob, 0); // symbols_format (uncompressed)
  wrU32LE(blob, 0); // pad to 32 bytes

  for (const b of starts) blob.push(b);
  while ((blob.length as i64) < importsOffset) blob.push(0);
  for (const b of importEntries) blob.push(b);
  for (const b of symPool) blob.push(b);
  while (blob.length % 8 !== 0) blob.push(0);
  return blob;
}

// Computes the exact size of the ad-hoc SHA-256 CS_SuperBlob for a given codeLimit and identifier.
function codeSignatureSize(codeLimit: i64, identByteLen: i64): i64 {
  const nCodeSlots = (codeLimit + CS_PAGE_SIZE - 1) / CS_PAGE_SIZE;
  const cdLen = 88 + identByteLen + nCodeSlots * 32;
  return 20 + cdLen;
}

// Builds the ad-hoc SHA-256 LC_CODE_SIGNATURE blob over `image[0..codeLimit]`.
function buildCodeSignature(
  image: Ref<u8[]>,
  codeLimit: i64,
  textFileSize: i64,
  identifier: string,
): u8[] {
  let identBytes = new TextEncoder().encode(identifier);
  identBytes.push(0);
  const nCodeSlots = (codeLimit + CS_PAGE_SIZE - 1) / CS_PAGE_SIZE;
  const identOffset: i64 = 88;
  const hashOffset = identOffset + (identBytes.length as i64);
  const cdLen = hashOffset + nCodeSlots * 32;
  const totalLen = 20 + cdLen;

  let sig: u8[] = [];
  // CS_SuperBlob (20 bytes, big-endian).
  wrU32BE(sig, CSMAGIC_EMBEDDED_SIGNATURE);
  wrU32BE(sig, totalLen);
  wrU32BE(sig, 1); // count
  wrU32BE(sig, 0); // CSSLOT_CODEDIRECTORY
  wrU32BE(sig, 20); // offset to CodeDirectory

  // CS_CodeDirectory v0x20400 (88 bytes header, big-endian).
  wrU32BE(sig, CSMAGIC_CODEDIRECTORY);
  wrU32BE(sig, cdLen);
  wrU32BE(sig, CS_CD_VERSION);
  wrU32BE(sig, CS_ADHOC_LINKER_SIGNED);
  wrU32BE(sig, hashOffset);
  wrU32BE(sig, identOffset);
  wrU32BE(sig, 0); // nSpecialSlots
  wrU32BE(sig, nCodeSlots);
  wrU32BE(sig, codeLimit);
  sig.push(32 as u8); // hashSize (SHA-256)
  sig.push(CS_HASHTYPE_SHA256 as u8);
  sig.push(0 as u8); // platform
  sig.push(12 as u8); // pageSize (log2(4096) = 12)
  wrU32BE(sig, 0); // spare2
  wrU32BE(sig, 0); // scatterOffset
  wrU32BE(sig, 0); // teamOffset
  wrU32BE(sig, 0); // spare3
  wrU64BE(sig, 0); // codeLimit64
  wrU64BE(sig, 0); // execSegBase
  wrU64BE(sig, textFileSize); // execSegLimit
  wrU64BE(sig, CS_EXECSEG_MAIN_BINARY); // execSegFlags

  for (const b of identBytes) sig.push(b);

  for (let p: i64 = 0; p < nCodeSlots; p++) {
    const start = p * CS_PAGE_SIZE;
    const end =
      start + CS_PAGE_SIZE < codeLimit ? start + CS_PAGE_SIZE : codeLimit;
    const pageSlice = image.slice(start, end);
    const digest = createHash("sha256").update(pageSlice).digest();
    for (let k: usize = 0; k < 32; k++) sig.push(digest[k]!);
  }
  return sig;
}

type GotSlot = {
  key: string;
  isImport: boolean;
  importOrdinal: i64;
  objIdx: i64;
  symIdx: i64;
  globalName: string;
};

function ensureGotSlot(
  gotSlots: Mut<GotSlot[]>,
  gotSlotMap: Mut<Map<string, i64>>,
  key: string,
  isImport: boolean,
  importOrdinal: i64,
  objIdx: i64,
  symIdx: i64,
  globalName: string,
): i64 {
  const existing = gotSlotMap.get(key);
  if (existing !== undefined) return existing;
  const idx = gotSlots.length as i64;
  gotSlotMap.set(key, idx);
  gotSlots.push({
    key,
    isImport,
    importOrdinal,
    objIdx,
    symIdx,
    globalName,
  });
  return idx;
}

function addStrtab(strtabBytes: Mut<u8[]>, s: string): i64 {
  const off = strtabBytes.length as i64;
  const raw = new TextEncoder().encode(s);
  for (const b of raw) strtabBytes.push(b);
  strtabBytes.push(0);
  return off;
}

function writeSectionHeader(out: Mut<u8[]>, s: Ref<OutSection>): void {
  wrFixed(out, s.sectName, 16);
  wrFixed(out, s.segName, 16);
  wrU64LE(out, s.vmaddr);
  wrU64LE(out, s.size);
  wrU32LE(out, s.fileoff);
  wrU32LE(out, s.align);
  wrU32LE(out, 0); // reloff
  wrU32LE(out, 0); // nreloc
  wrU32LE(out, s.flags);
  wrU32LE(out, 0); // reserved1
  wrU32LE(out, s.reserved2);
  wrU32LE(out, 0); // reserved3
}

function resolveGlobalAddr(
  objects: Ref<ParsedObject[]>,
  globals: Ref<Map<string, GlobalDef>>,
  outSects: Ref<OutSection[]>,
  name: string,
): i64 {
  const g = globals.get(name)!;
  if (g.kind === 0) {
    const sect: Ref<ParsedSection> =
      objects[g.objIdx as usize]!.sections[g.sectIdx as usize]!;
    return outSects[sect.outKind as usize]!.vmaddr + sect.outOffset + g.offset;
  }
  if (g.kind === 1) {
    return outSects[OUT_COMMON as usize]!.vmaddr + g.commonOffset;
  }
  if (g.kind === 2) return g.absValue;
  return 0;
}

/** @throws {Error} */
function resolveLocalAddr(
  objects: Ref<ParsedObject[]>,
  outSects: Ref<OutSection[]>,
  objIdx: i64,
  symIdx: i64,
): i64 {
  const obj: Ref<ParsedObject> = objects[objIdx as usize]!;
  if (symIdx < 0 || (symIdx as usize) >= obj.symbols.length)
    throw new Error(
      `macholink: '${obj.name}' invalid symbol index ${symIdx} in relocation`,
    );
  const sym: Ref<ParsedSymbol> = obj.symbols[symIdx as usize]!;
  const baseType = sym.nType & N_TYPE;
  if (baseType === N_ABS) return sym.nValue;
  if (sym.nSect < 1 || (sym.nSect as usize) > obj.sections.length)
    throw new Error(
      `macholink: '${obj.name}' local symbol '${sym.name}' has invalid section index ${sym.nSect}`,
    );
  const sect: Ref<ParsedSection> = obj.sections[(sym.nSect - 1) as usize]!;
  if (sect.skipped || sect.outKind < 0)
    throw new Error(
      `macholink: '${obj.name}' local symbol '${sym.name}' references skipped section ${sect.segName},${sect.sectName}`,
    );
  return (
    outSects[sect.outKind as usize]!.vmaddr +
    sect.outOffset +
    (sym.nValue - sect.addr)
  );
}

// Links in-memory Mach-O objects and static archives into a runnable, ad-hoc signed
// arm64 macOS Mach-O executable.
/** @throws {Error} */
export function linkMachO(
  inputs: Ref<MachOInputObject[]>,
  options: MachOLinkOptions = {},
): u8[] {
  if (inputs.length === 0)
    throw new Error("macholink: no input object files provided");

  let objects: ParsedObject[] = [];
  let archives: ParsedObject[][] = [];

  for (const inp of inputs) {
    if (isArchiveBytes(inp.bytes)) {
      archives.push(parseArchive(inp.name, inp.bytes));
    } else {
      objects.push(parseMachOObject(inp.name, inp.bytes));
    }
  }

  let globals = new Map<string, GlobalDef>();
  for (let i: usize = 0; i < objects.length; i++) {
    registerObjectSymbols(objects[i]!, i as i64, globals);
  }

  // Lazy static archive extraction: pull in any archive member that defines a currently
  // undefined external symbol, repeating until fixed point.
  if (archives.length > 0) {
    let archiveUsed: boolean[][] = [];
    let archiveDefs: string[][][] = [];
    for (let a: usize = 0; a < archives.length; a++) {
      let used: boolean[] = [];
      let defs: string[][] = [];
      for (let m: usize = 0; m < archives[a]!.length; m++) {
        used.push(false);
        defs.push(archiveMemberDefines(archives[a]![m]!));
      }
      archiveUsed.push(used);
      archiveDefs.push(defs);
    }

    let progress = true;
    while (progress) {
      progress = false;
      const undefs = collectUndefinedSymbols(objects, globals);
      if (undefs.size === 0) break;
      for (let a: usize = 0; a < archives.length; a++) {
        for (let m: usize = 0; m < archives[a]!.length; m++) {
          if (archiveUsed[a]![m]!) continue;
          let needed = false;
          for (const d of archiveDefs[a]![m]!) {
            if (undefs.has(d)) {
              needed = true;
              break;
            }
          }
          if (needed) {
            archiveUsed[a]![m] = true;
            const member = archives[a]![m]!.clone();
            const newIdx = objects.length as i64;
            objects.push(member);
            registerObjectSymbols(objects[newIdx as usize]!, newIdx, globals);
            progress = true;
          }
        }
      }
    }
  }

  // Check entry point symbol.
  const entryName = options.entry ?? "_main";
  const entryDef = globals.get(entryName);
  if (entryDef === undefined || entryDef.kind !== 0)
    throw new Error(`macholink: undefined entry point symbol '${entryName}'`);

  // Resolve remaining undefined external symbols against libSystem.B.dylib.
  const libSystemSyms = loadLibSystemSymbols(options);
  let imports: { name: string; weak: boolean }[] = [];
  let importMap = new Map<string, i64>();
  let undefinedErrors: string[] = [];
  let seenUndef = new Set<string>();

  for (const obj of objects) {
    for (const sym of obj.symbols) {
      if ((sym.nType & N_STAB) !== 0) continue;
      if ((sym.nType & N_EXT) === 0) continue;
      const baseType = sym.nType & N_TYPE;
      if (baseType === N_UNDF && sym.nValue === 0) {
        if (globals.has(sym.name)) continue;
        const isWeakRef = (sym.nDesc & N_WEAK_REF) !== 0;
        if (libSystemSyms.has(sym.name) || isWeakRef) {
          let ord = importMap.get(sym.name);
          if (ord === undefined) {
            ord = imports.length as i64;
            importMap.set(sym.name, ord);
            imports.push({ name: sym.name, weak: isWeakRef });
            globals.set(sym.name, {
              kind: 3,
              objIdx: -1,
              sectIdx: -1,
              offset: 0,
              size: 0,
              align: 8,
              weak: isWeakRef,
              absValue: 0,
              importOrdinal: ord,
              commonOffset: 0,
              sourceName: "/usr/lib/libSystem.B.dylib",
            });
          }
        } else if (!seenUndef.has(sym.name)) {
          seenUndef.add(sym.name);
          undefinedErrors.push(sym.name);
        }
      }
    }
  }
  if (undefinedErrors.length > 0) {
    undefinedErrors.sort();
    throw new Error(
      `macholink: undefined symbol(s): ${undefinedErrors.join(", ")}`,
    );
  }

  // Scan relocations to determine which symbols need GOT slots and which imports need stubs.
  // Key for GOT: "G:<name>" for global/import, "L:<objIdx>:<symIdx>" for local symbol.
  let gotSlots: GotSlot[] = [];
  let gotSlotMap = new Map<string, i64>();
  let stubImports: i64[] = [];
  let stubSlotMap = new Map<i64, i64>(); // importOrdinal -> stubIndex

  for (let o: usize = 0; o < objects.length; o++) {
    const obj: Ref<ParsedObject> = objects[o]!;
    for (const sect of obj.sections) {
      if (sect.skipped) continue;
      for (const rel of sect.relocs) {
        if (rel.relType === ARM64_RELOC_ADDEND) continue;
        if (!rel.isExtern) continue;
        if (rel.symbolNum < 0 || (rel.symbolNum as usize) >= obj.symbols.length)
          throw new Error(
            `macholink: '${obj.name}' relocation symbol index ${rel.symbolNum} out of range`,
          );
        const sym: Ref<ParsedSymbol> = obj.symbols[rel.symbolNum as usize]!;
        const isExt = (sym.nType & N_EXT) !== 0;
        const isGotRel =
          rel.relType === ARM64_RELOC_GOT_LOAD_PAGE21 ||
          rel.relType === ARM64_RELOC_GOT_LOAD_PAGEOFF12 ||
          rel.relType === ARM64_RELOC_POINTER_TO_GOT;
        if (isGotRel) {
          if (isExt) {
            const g = globals.get(sym.name)!;
            if (g.kind === 3) {
              ensureGotSlot(
                gotSlots,
                gotSlotMap,
                `G:${sym.name}`,
                true,
                g.importOrdinal,
                -1,
                -1,
                sym.name,
              );
            } else {
              ensureGotSlot(
                gotSlots,
                gotSlotMap,
                `G:${sym.name}`,
                false,
                -1,
                -1,
                -1,
                sym.name,
              );
            }
          } else {
            ensureGotSlot(
              gotSlots,
              gotSlotMap,
              `L:${o}:${rel.symbolNum}`,
              false,
              -1,
              o as i64,
              rel.symbolNum,
              "",
            );
          }
        } else if (isExt) {
          const g = globals.get(sym.name);
          if (g !== undefined && g.kind === 3) {
            if (
              rel.relType === ARM64_RELOC_BRANCH26 ||
              rel.relType === ARM64_RELOC_PAGE21 ||
              rel.relType === ARM64_RELOC_PAGEOFF12
            ) {
              ensureGotSlot(
                gotSlots,
                gotSlotMap,
                `G:${sym.name}`,
                true,
                g.importOrdinal,
                -1,
                -1,
                sym.name,
              );
              if (!stubSlotMap.has(g.importOrdinal)) {
                stubSlotMap.set(g.importOrdinal, stubImports.length as i64);
                stubImports.push(g.importOrdinal);
              }
            }
          }
        }
      }
    }
  }

  // Merge input sections into output section buckets.
  let outSects = makeOutSections();
  for (let o: usize = 0; o < objects.length; o++) {
    const nSects = objects[o]!.sections.length;
    for (let s: usize = 0; s < nSects; s++) {
      if (objects[o]!.sections[s]!.skipped || objects[o]!.sections[s]!.size === 0)
        continue;
      const k = objects[o]!.sections[s]!.outKind as usize;
      const sectAlign = objects[o]!.sections[s]!.align;
      const sectSize = objects[o]!.sections[s]!.size;
      if (sectAlign > outSects[k]!.align) outSects[k]!.align = sectAlign;
      const alignBytes = pow2(sectAlign);
      if (isZeroFillOut(k as i64)) {
        const off = alignUp(outSects[k]!.zerofillSize, alignBytes);
        objects[o]!.sections[s]!.outOffset = off;
        outSects[k]!.zerofillSize = off + sectSize;
      } else {
        const off = alignUp(outSects[k]!.bytes.length as i64, alignBytes);
        while ((outSects[k]!.bytes.length as i64) < off)
          outSects[k]!.bytes.push(0);
        objects[o]!.sections[s]!.outOffset = off;
        const nBytes = objects[o]!.sections[s]!.bytes.length;
        for (let b: usize = 0; b < nBytes; b++)
          outSects[k]!.bytes.push(objects[o]!.sections[s]!.bytes[b]!);
      }
    }
  }

  // Allocate tentative/common symbols in OUT_COMMON.
  let commonNames: string[] = [];
  for (const [name, def] of globals) {
    if (def.kind === 1) commonNames.push(name);
  }
  for (const name of commonNames) {
    const def = globals.get(name)!;
    const off = alignUp(outSects[OUT_COMMON as usize]!.zerofillSize, def.align);
    globals.set(name, { ...def, commonOffset: off });
    outSects[OUT_COMMON as usize]!.zerofillSize = off + def.size;
  }

  // Reserve __stubs and __got bytes.
  if (stubImports.length > 0) {
    outSects[OUT_STUBS as usize]!.bytes = new Array(
      stubImports.length * 12,
    ).fill(0 as u8);
  }
  if (gotSlots.length > 0) {
    outSects[OUT_GOT as usize]!.bytes = new Array(gotSlots.length * 8).fill(
      0 as u8,
    );
  }

  // Determine active output sections per segment.
  const activeInRange = (from: usize, to: usize): usize[] => {
    let res: usize[] = [];
    for (let k = from; k <= to; k++) {
      const sz = isZeroFillOut(outSects[k]!.kind)
        ? outSects[k]!.zerofillSize
        : (outSects[k]!.bytes.length as i64);
      if (sz > 0) res.push(k);
    }
    return res;
  };

  const textSects = activeInRange(OUT_TEXT as usize, OUT_EXCEPT_TAB as usize);
  const dataConstSects = activeInRange(OUT_GOT as usize, OUT_MOD_INIT as usize);
  const dataSects = activeInRange(OUT_DATA as usize, OUT_COMMON as usize);

  const hasDataConst = dataConstSects.length > 0;
  const hasData = dataSects.length > 0;

  // Compute load commands size so we know where __TEXT sections start.
  const dylinkerPath = "/usr/lib/dyld";
  const dylinkerCmdSize = alignUp(12 + (dylinkerPath.length as i64) + 1, 8);
  const libSystemPath = "/usr/lib/libSystem.B.dylib";
  const dylibCmdSize = alignUp(24 + (libSystemPath.length as i64) + 1, 8);

  let segCount: i64 = 3; // __PAGEZERO, __TEXT, __LINKEDIT
  let dataConstSegIdx: i64 = -1;
  let dataSegIdx: i64 = -1;
  let nextSegIdx: i64 = 2;
  if (hasDataConst) {
    dataConstSegIdx = nextSegIdx;
    nextSegIdx++;
    segCount++;
  }
  if (hasData) {
    dataSegIdx = nextSegIdx;
    nextSegIdx++;
    segCount++;
  }

  const pageZeroCmdSize: i64 = 72;
  const textCmdSize: i64 = 72 + 80 * (textSects.length as i64);
  const dataConstCmdSize: i64 = hasDataConst
    ? 72 + 80 * (dataConstSects.length as i64)
    : 0;
  const dataCmdSize: i64 = hasData ? 72 + 80 * (dataSects.length as i64) : 0;
  const linkeditCmdSize: i64 = 72;

  const ncmds: i64 = segCount + 8; // chained_fixups, symtab, dysymtab, dylinker, build_version, main, dylib, code_sig
  const sizeofcmds: i64 =
    pageZeroCmdSize +
    textCmdSize +
    dataConstCmdSize +
    dataCmdSize +
    linkeditCmdSize +
    16 + // LC_DYLD_CHAINED_FIXUPS
    24 + // LC_SYMTAB
    80 + // LC_DYSYMTAB
    dylinkerCmdSize + // LC_LOAD_DYLINKER
    24 + // LC_BUILD_VERSION
    24 + // LC_MAIN
    dylibCmdSize + // LC_LOAD_DYLIB
    16; // LC_CODE_SIGNATURE

  // Assign virtual addresses and file offsets for __TEXT.
  let textCursor = alignUp(32 + sizeofcmds, 16);
  for (const k of textSects) {
    const a = pow2(outSects[k]!.align);
    textCursor = alignUp(textCursor, a);
    outSects[k]!.fileoff = textCursor;
    outSects[k]!.vmaddr = TEXT_VMADDR + textCursor;
    outSects[k]!.size = outSects[k]!.bytes.length as i64;
    textCursor += outSects[k]!.size;
  }
  const textFileSize = alignUp(textCursor, PAGE_SIZE);
  const textVmSize = textFileSize;

  // Assign virtual addresses and file offsets for __DATA_CONST.
  const dataConstVm = TEXT_VMADDR + textVmSize;
  const dataConstFileOff = textFileSize;
  let dataConstCursor: i64 = 0;
  for (const k of dataConstSects) {
    const a = pow2(outSects[k]!.align);
    dataConstCursor = alignUp(dataConstCursor, a);
    outSects[k]!.fileoff = dataConstFileOff + dataConstCursor;
    outSects[k]!.vmaddr = dataConstVm + dataConstCursor;
    outSects[k]!.size = outSects[k]!.bytes.length as i64;
    dataConstCursor += outSects[k]!.size;
  }
  const dataConstFileSize = hasDataConst ? alignUp(dataConstCursor, PAGE_SIZE) : 0;
  const dataConstVmSize = dataConstFileSize;

  // Assign virtual addresses and file offsets for __DATA.
  const dataVm = dataConstVm + dataConstVmSize;
  const dataFileOff = dataConstFileOff + dataConstFileSize;
  let dataFileCursor: i64 = 0;
  let dataVmCursor: i64 = 0;
  for (const k of dataSects) {
    const a = pow2(outSects[k]!.align);
    if (isZeroFillOut(outSects[k]!.kind)) {
      dataVmCursor = alignUp(dataVmCursor, a);
      outSects[k]!.fileoff = 0;
      outSects[k]!.vmaddr = dataVm + dataVmCursor;
      outSects[k]!.size = outSects[k]!.zerofillSize;
      dataVmCursor += outSects[k]!.size;
    } else {
      dataFileCursor = alignUp(dataFileCursor, a);
      outSects[k]!.fileoff = dataFileOff + dataFileCursor;
      outSects[k]!.vmaddr = dataVm + dataFileCursor;
      outSects[k]!.size = outSects[k]!.bytes.length as i64;
      dataFileCursor += outSects[k]!.size;
      dataVmCursor = dataFileCursor;
    }
  }
  const dataFileSize =
    hasData && dataFileCursor > 0 ? alignUp(dataFileCursor, PAGE_SIZE) : 0;
  const dataVmSize = hasData ? alignUp(dataVmCursor, PAGE_SIZE) : 0;

  const linkeditVm = dataVm + dataVmSize;
  const linkeditFileOff = dataFileOff + dataFileSize;

  // Populate __stubs and record GOT chained fixups.
  let fixups: FixupEntry[] = [];
  if (gotSlots.length > 0) {
    const gotSegOff = outSects[OUT_GOT as usize]!.vmaddr - dataConstVm;
    for (let i: usize = 0; i < gotSlots.length; i++) {
      const slot: Ref<GotSlot> = gotSlots[i]!;
      const segOffset = gotSegOff + (i as i64) * 8;
      if (slot.isImport) {
        fixups.push({
          segIdx: 0,
          segOffset,
          isBind: true,
          ordinal: slot.importOrdinal,
          addend: 0,
          targetOffset: 0,
        });
      } else {
        const targetVm =
          slot.globalName !== ""
            ? resolveGlobalAddr(objects, globals, outSects, slot.globalName)
            : resolveLocalAddr(objects, outSects, slot.objIdx, slot.symIdx);
        fixups.push({
          segIdx: 0,
          segOffset,
          isBind: false,
          ordinal: 0,
          addend: 0,
          targetOffset: targetVm - TEXT_VMADDR,
        });
      }
    }
  }

  if (stubImports.length > 0) {
    const stubsBase = outSects[OUT_STUBS as usize]!.vmaddr;
    const gotBase = outSects[OUT_GOT as usize]!.vmaddr;
    for (let i: usize = 0; i < stubImports.length; i++) {
      const ord = stubImports[i]!;
      const impName = imports[ord as usize]!.name;
      const gotIdx = gotSlotMap.get(`G:${impName}`)!;
      const stubAddr = stubsBase + (i as i64) * 12;
      const gotSlotAddr = gotBase + gotIdx * 8;
      const encoded = encodeStub(stubAddr, gotSlotAddr, impName);
      for (let b: usize = 0; b < 12; b++)
        outSects[OUT_STUBS as usize]!.bytes[i * 12 + b] = encoded[b]!;
    }
  }

  // Apply all relocations across all input objects.
  for (let o: usize = 0; o < objects.length; o++) {
    const obj: Ref<ParsedObject> = objects[o]!;
    for (let s: usize = 0; s < obj.sections.length; s++) {
      const sect: Ref<ParsedSection> = obj.sections[s]!;
      if (sect.skipped || sect.relocs.length === 0) continue;
      const outIdx = sect.outKind as usize;
      const outSegName = outSects[outIdx]!.segName;
      const baseOff = sect.outOffset;
      const baseVm = outSects[outIdx]!.vmaddr + baseOff;

      let pendingAddend: i64 = 0;
      let hasSubtractor = false;
      let subtractorAddr: i64 = 0;

      for (let r: usize = 0; r < sect.relocs.length; r++) {
        const rel: Ref<ParsedReloc> = sect.relocs[r]!;
        if (rel.relType === ARM64_RELOC_ADDEND) {
          let val = rel.symbolNum;
          if ((val & 0x800000) !== 0) val -= 0x1000000;
          pendingAddend = val;
          continue;
        }

        const placeOff = baseOff + rel.address;
        const placeVm = baseVm + rel.address;
        const addend = pendingAddend;
        pendingAddend = 0;

        // Validate relocation write bounds against both the input section and output buffer.
        if (rel.relType !== ARM64_RELOC_SUBTRACTOR) {
          const width: i64 =
            (rel.relType === ARM64_RELOC_UNSIGNED && rel.length === 3) ||
            (rel.relType === ARM64_RELOC_POINTER_TO_GOT && !rel.pcrel)
              ? 8
              : 4;
          if (rel.address < 0 || rel.address + width > sect.size)
            throw new Error(
              `macholink: '${obj.name}' relocation offset 0x${rel.address.toString(16)} (+${width}) exceeds section ${sect.segName},${sect.sectName} size ${sect.size}`,
            );
          if (
            placeOff < 0 ||
            (placeOff + width) as usize > outSects[outIdx]!.bytes.length
          )
            throw new Error(
              `macholink: '${obj.name}' relocation output offset 0x${placeOff.toString(16)} exceeds output section size`,
            );
        }

        // Resolve target of relocation.
        let isImport = false;
        let importOrd: i64 = -1;
        let targetVm: i64 = 0;
        let targetName: string;
        let gotSlotAddr: i64 = 0;

        if (rel.isExtern) {
          if (
            rel.symbolNum < 0 ||
            (rel.symbolNum as usize) >= obj.symbols.length
          )
            throw new Error(
              `macholink: '${obj.name}' relocation symbol index ${rel.symbolNum} out of range`,
            );
          const sym: Ref<ParsedSymbol> = obj.symbols[rel.symbolNum as usize]!;
          targetName = sym.name;
          if ((sym.nType & N_EXT) !== 0) {
            const g = globals.get(sym.name);
            if (g === undefined)
              throw new Error(
                `macholink: '${obj.name}' unresolved external symbol '${sym.name}'`,
              );
            if (g.kind === 3) {
              isImport = true;
              importOrd = g.importOrdinal;
              const gotIdx = gotSlotMap.get(`G:${sym.name}`);
              if (gotIdx !== undefined)
                gotSlotAddr = outSects[OUT_GOT as usize]!.vmaddr + gotIdx * 8;
              const stubIdx = stubSlotMap.get(importOrd);
              if (stubIdx !== undefined)
                targetVm = outSects[OUT_STUBS as usize]!.vmaddr + stubIdx * 12;
            } else {
              targetVm = resolveGlobalAddr(objects, globals, outSects, sym.name);
              const gotIdx = gotSlotMap.get(`G:${sym.name}`);
              if (gotIdx !== undefined)
                gotSlotAddr = outSects[OUT_GOT as usize]!.vmaddr + gotIdx * 8;
            }
          } else {
            targetVm = resolveLocalAddr(objects, outSects, o as i64, rel.symbolNum);
            const gotIdx = gotSlotMap.get(`L:${o}:${rel.symbolNum}`);
            if (gotIdx !== undefined)
              gotSlotAddr = outSects[OUT_GOT as usize]!.vmaddr + gotIdx * 8;
          }
        } else {
          // Non-extern section relocation: symbolNum is 1-based section index.
          const targetSectIdx = rel.symbolNum - 1;
          if (
            targetSectIdx < 0 ||
            (targetSectIdx as usize) >= obj.sections.length
          )
            throw new Error(
              `macholink: '${obj.name}' invalid section index ${rel.symbolNum} in relocation`,
            );
          const targetSect: Ref<ParsedSection> =
            obj.sections[targetSectIdx as usize]!;
          if (targetSect.skipped || targetSect.outKind < 0)
            throw new Error(
              `macholink: '${obj.name}' relocation references skipped section ${targetSect.segName},${targetSect.sectName}`,
            );
          targetName = `${targetSect.segName},${targetSect.sectName}`;
          const targetBucketVm = outSects[targetSect.outKind as usize]!.vmaddr;
          if (rel.relType === ARM64_RELOC_UNSIGNED && rel.length === 3) {
            const inPlace = rdU64LE(outSects[outIdx]!.bytes, placeOff);
            targetVm =
              targetBucketVm +
              targetSect.outOffset +
              (inPlace - targetSect.addr);
          } else if (rel.relType === ARM64_RELOC_UNSIGNED && rel.length === 2) {
            const inPlace = rdI32LE(outSects[outIdx]!.bytes, placeOff);
            targetVm =
              targetBucketVm +
              targetSect.outOffset +
              (inPlace - targetSect.addr);
          } else {
            targetVm = targetBucketVm + targetSect.outOffset;
          }
        }

        if (rel.relType === ARM64_RELOC_SUBTRACTOR) {
          hasSubtractor = true;
          subtractorAddr = targetVm;
          continue;
        }

        if (rel.relType === ARM64_RELOC_BRANCH26) {
          const dest = targetVm + addend;
          const delta = dest - placeVm;
          if ((delta & 3) !== 0)
            throw new Error(
              `macholink: ARM64_RELOC_BRANCH26 target '${targetName}' in '${obj.name}' is not 4-byte aligned`,
            );
          if (delta < -134217728 || delta > 134217724)
            throw new Error(
              `macholink: ARM64_RELOC_BRANCH26 to '${targetName}' in '${obj.name}' out of +-128 MiB range (${delta} bytes)`,
            );
          const insn = rdU32LE(outSects[outIdx]!.bytes, placeOff);
          const patched = (insn & 0xfc000000) | ((delta >> 2) & 0x03ffffff);
          patchU32LE(outSects[outIdx]!.bytes, placeOff, patched);
        } else if (
          rel.relType === ARM64_RELOC_PAGE21 ||
          rel.relType === ARM64_RELOC_TLVP_LOAD_PAGE21
        ) {
          patchAdrp(
            outSects[outIdx]!.bytes,
            placeOff,
            placeVm,
            targetVm + addend,
            `ARM64_RELOC_PAGE21 to '${targetName}' in '${obj.name}'`,
          );
        } else if (rel.relType === ARM64_RELOC_PAGEOFF12) {
          patchPageOff12(
            outSects[outIdx]!.bytes,
            placeOff,
            targetVm + addend,
            `ARM64_RELOC_PAGEOFF12 to '${targetName}' in '${obj.name}'`,
          );
        } else if (rel.relType === ARM64_RELOC_TLVP_LOAD_PAGEOFF12) {
          const targetAddr = targetVm + addend;
          const insn = rdU32LE(outSects[outIdx]!.bytes, placeOff);
          if (!isImport && (insn & 0xffc00000) === 0xf9400000) {
            // Rewrite `ldr Xd, [Xn, #imm]` to `add Xd, Xn, #pageOff` for an in-image TLV descriptor.
            const pageOff = targetAddr & 0xfff;
            const rewritten =
              0x91000000 | (insn & 0x000003ff) | (pageOff << 10);
            patchU32LE(outSects[outIdx]!.bytes, placeOff, rewritten);
          } else {
            patchPageOff12(
              outSects[outIdx]!.bytes,
              placeOff,
              targetAddr,
              `ARM64_RELOC_TLVP_LOAD_PAGEOFF12 to '${targetName}' in '${obj.name}'`,
            );
          }
        } else if (rel.relType === ARM64_RELOC_GOT_LOAD_PAGE21) {
          patchAdrp(
            outSects[outIdx]!.bytes,
            placeOff,
            placeVm,
            gotSlotAddr,
            `ARM64_RELOC_GOT_LOAD_PAGE21 to '${targetName}' in '${obj.name}'`,
          );
        } else if (rel.relType === ARM64_RELOC_GOT_LOAD_PAGEOFF12) {
          patchPageOff12(
            outSects[outIdx]!.bytes,
            placeOff,
            gotSlotAddr,
            `ARM64_RELOC_GOT_LOAD_PAGEOFF12 to '${targetName}' in '${obj.name}'`,
          );
        } else if (rel.relType === ARM64_RELOC_POINTER_TO_GOT) {
          if (rel.pcrel) {
            const delta = gotSlotAddr - placeVm;
            if (delta < -2147483648 || delta > 2147483647)
              throw new Error(
                `macholink: ARM64_RELOC_POINTER_TO_GOT to '${targetName}' in '${obj.name}' out of 32-bit range`,
              );
            patchU32LE(outSects[outIdx]!.bytes, placeOff, delta);
          } else {
            const segIdx: i64 = outSegName === "__DATA_CONST" ? 0 : 1;
            const segBase = segIdx === 0 ? dataConstVm : dataVm;
            fixups.push({
              segIdx,
              segOffset: placeVm - segBase,
              isBind: false,
              ordinal: 0,
              addend: 0,
              targetOffset: gotSlotAddr - TEXT_VMADDR,
            });
          }
        } else if (rel.relType === ARM64_RELOC_UNSIGNED) {
          if (hasSubtractor) {
            hasSubtractor = false;
            const inPlace =
              rel.length === 3
                ? rdU64LE(outSects[outIdx]!.bytes, placeOff)
                : rdI32LE(outSects[outIdx]!.bytes, placeOff);
            const diff =
              (rel.isExtern ? targetVm + inPlace : targetVm) +
              addend -
              subtractorAddr;
            if (rel.length === 3) {
              patchU64LE(outSects[outIdx]!.bytes, placeOff, diff);
            } else {
              if (diff < -2147483648 || diff > 4294967295)
                throw new Error(
                  `macholink: 32-bit ARM64_RELOC_SUBTRACTOR/UNSIGNED in '${obj.name}' out of range (${diff})`,
                );
              patchU32LE(outSects[outIdx]!.bytes, placeOff, diff);
            }
          } else if (rel.length === 3) {
            const inPlace = rel.isExtern
              ? rdU64LE(outSects[outIdx]!.bytes, placeOff)
              : 0;
            const totalAddend = inPlace + addend;
            if (outSegName === "__DATA_CONST" || outSegName === "__DATA") {
              const segIdx: i64 = outSegName === "__DATA_CONST" ? 0 : 1;
              const segBase = segIdx === 0 ? dataConstVm : dataVm;
              if (isImport) {
                fixups.push({
                  segIdx,
                  segOffset: placeVm - segBase,
                  isBind: true,
                  ordinal: importOrd,
                  addend: totalAddend,
                  targetOffset: 0,
                });
              } else {
                fixups.push({
                  segIdx,
                  segOffset: placeVm - segBase,
                  isBind: false,
                  ordinal: 0,
                  addend: 0,
                  targetOffset: targetVm + totalAddend - TEXT_VMADDR,
                });
              }
            } else {
              patchU64LE(outSects[outIdx]!.bytes, placeOff, targetVm + totalAddend);
            }
          } else if (rel.length === 2) {
            const inPlace = rel.isExtern
              ? rdI32LE(outSects[outIdx]!.bytes, placeOff)
              : 0;
            const val = targetVm + inPlace + addend;
            if (val < -2147483648 || val > 4294967295)
              throw new Error(
                `macholink: 32-bit ARM64_RELOC_UNSIGNED to '${targetName}' in '${obj.name}' out of range`,
              );
            patchU32LE(outSects[outIdx]!.bytes, placeOff, val);
          } else {
            throw new Error(
              `macholink: unsupported ARM64_RELOC_UNSIGNED length ${rel.length} in '${obj.name}'`,
            );
          }
        } else {
          throw new Error(
            `macholink: unsupported arm64 relocation type ${rel.relType} in '${obj.name}'`,
          );
        }
      }
    }
  }

  // Assemble segment backing buffers for __DATA_CONST and __DATA so chained fixups can
  // patch their pointer chains in place.
  let dataConstBuf: u8[] = new Array(dataConstFileSize as usize).fill(0 as u8);
  for (const k of dataConstSects) {
    const s: Ref<OutSection> = outSects[k]!;
    const relOff = s.fileoff - dataConstFileOff;
    for (let i: usize = 0; i < s.bytes.length; i++)
      dataConstBuf[(relOff as usize) + i] = s.bytes[i]!;
  }

  let dataBuf: u8[] = new Array(dataFileSize as usize).fill(0 as u8);
  for (const k of dataSects) {
    const s: Ref<OutSection> = outSects[k]!;
    if (isZeroFillOut(s.kind)) continue;
    const relOff = s.fileoff - dataFileOff;
    for (let i: usize = 0; i < s.bytes.length; i++)
      dataBuf[(relOff as usize) + i] = s.bytes[i]!;
  }

  // Build LC_DYLD_CHAINED_FIXUPS payload and patch pointer chains in dataConstBuf/dataBuf.
  const fixupsBlob = buildChainedFixups(
    segCount,
    dataConstSegIdx,
    dataConstVm,
    dataConstBuf,
    dataSegIdx,
    dataVm,
    dataBuf,
    imports,
    fixups,
  );

  // Build minimal LC_SYMTAB (entry point + imports).
  let symtabBytes: u8[] = [];
  let strtabBytes: u8[] = [0];

  // Defined external symbol: entry point (in section 1 = __TEXT,__text).
  const entryVm = resolveGlobalAddr(objects, globals, outSects, entryName);
  const entryStrx = addStrtab(strtabBytes, entryName);
  wrU32LE(symtabBytes, entryStrx);
  symtabBytes.push((N_SECT | N_EXT) as u8);
  symtabBytes.push(1 as u8);
  wrU16LE(symtabBytes, 0);
  wrU64LE(symtabBytes, entryVm);

  // Undefined external symbols: imports.
  for (const imp of imports) {
    const strx = addStrtab(strtabBytes, imp.name);
    wrU32LE(symtabBytes, strx);
    symtabBytes.push((N_UNDF | N_EXT) as u8);
    symtabBytes.push(0 as u8);
    // High byte of n_desc = library ordinal (1 = libSystem), low bits = N_WEAK_REF if weak.
    const desc = (1 << 8) | (imp.weak ? N_WEAK_REF : 0);
    wrU16LE(symtabBytes, desc);
    wrU64LE(symtabBytes, 0);
  }
  while (strtabBytes.length % 8 !== 0) strtabBytes.push(0);

  const nExtDefSyms: i64 = 1;
  const nUndefSyms: i64 = imports.length as i64;
  const nSyms: i64 = nExtDefSyms + nUndefSyms;

  // Compute __LINKEDIT layout.
  const fixupsOff = linkeditFileOff;
  const fixupsSize = fixupsBlob.length as i64;
  const symOff = alignUp(fixupsOff + fixupsSize, 8);
  const strOff = symOff + (symtabBytes.length as i64);
  const strSize = strtabBytes.length as i64;
  const codeSigOff = alignUp(strOff + strSize, 16);

  const identifier = options.identifier ?? "a.out";
  const identByteLen = (new TextEncoder().encode(identifier).length as i64) + 1;
  const codeSigSize = codeSignatureSize(codeSigOff, identByteLen);
  const linkeditFileSize = codeSigOff + codeSigSize - linkeditFileOff;
  const linkeditVmSize = alignUp(linkeditFileSize, PAGE_SIZE);

  // Emit final Mach-O image.
  let out: u8[] = [];

  // mach_header_64 (32 bytes).
  wrU32LE(out, MH_MAGIC_64);
  wrU32LE(out, CPU_TYPE_ARM64);
  wrU32LE(out, 0); // CPU_SUBTYPE_ARM64_ALL
  wrU32LE(out, MH_EXECUTE);
  wrU32LE(out, ncmds);
  wrU32LE(out, sizeofcmds);
  wrU32LE(out, MH_FLAGS_PIE_EXEC);
  wrU32LE(out, 0);

  // 1. __PAGEZERO.
  wrU32LE(out, LC_SEGMENT_64);
  wrU32LE(out, 72);
  wrFixed(out, "__PAGEZERO", 16);
  wrU64LE(out, 0);
  wrU64LE(out, TEXT_VMADDR);
  wrU64LE(out, 0);
  wrU64LE(out, 0);
  wrU32LE(out, 0);
  wrU32LE(out, 0);
  wrU32LE(out, 0);
  wrU32LE(out, 0);

  // 2. __TEXT.
  wrU32LE(out, LC_SEGMENT_64);
  wrU32LE(out, textCmdSize);
  wrFixed(out, "__TEXT", 16);
  wrU64LE(out, TEXT_VMADDR);
  wrU64LE(out, textVmSize);
  wrU64LE(out, 0);
  wrU64LE(out, textFileSize);
  wrU32LE(out, 5); // R|X
  wrU32LE(out, 5); // R|X
  wrU32LE(out, textSects.length as i64);
  wrU32LE(out, 0);
  for (const k of textSects) writeSectionHeader(out, outSects[k]!);

  // 3. __DATA_CONST (optional).
  if (hasDataConst) {
    wrU32LE(out, LC_SEGMENT_64);
    wrU32LE(out, dataConstCmdSize);
    wrFixed(out, "__DATA_CONST", 16);
    wrU64LE(out, dataConstVm);
    wrU64LE(out, dataConstVmSize);
    wrU64LE(out, dataConstFileOff);
    wrU64LE(out, dataConstFileSize);
    wrU32LE(out, 3); // R|W
    wrU32LE(out, 3); // R|W
    wrU32LE(out, dataConstSects.length as i64);
    wrU32LE(out, SG_READ_ONLY);
    for (const k of dataConstSects) writeSectionHeader(out, outSects[k]!);
  }

  // 4. __DATA (optional).
  if (hasData) {
    wrU32LE(out, LC_SEGMENT_64);
    wrU32LE(out, dataCmdSize);
    wrFixed(out, "__DATA", 16);
    wrU64LE(out, dataVm);
    wrU64LE(out, dataVmSize);
    wrU64LE(out, dataFileOff);
    wrU64LE(out, dataFileSize);
    wrU32LE(out, 3); // R|W
    wrU32LE(out, 3); // R|W
    wrU32LE(out, dataSects.length as i64);
    wrU32LE(out, 0);
    for (const k of dataSects) writeSectionHeader(out, outSects[k]!);
  }

  // 5. __LINKEDIT.
  wrU32LE(out, LC_SEGMENT_64);
  wrU32LE(out, 72);
  wrFixed(out, "__LINKEDIT", 16);
  wrU64LE(out, linkeditVm);
  wrU64LE(out, linkeditVmSize);
  wrU64LE(out, linkeditFileOff);
  wrU64LE(out, linkeditFileSize);
  wrU32LE(out, 1); // R
  wrU32LE(out, 1); // R
  wrU32LE(out, 0);
  wrU32LE(out, 0);

  // 6. LC_DYLD_CHAINED_FIXUPS.
  wrU32LE(out, LC_DYLD_CHAINED_FIXUPS);
  wrU32LE(out, 16);
  wrU32LE(out, fixupsOff);
  wrU32LE(out, fixupsSize);

  // 7. LC_SYMTAB.
  wrU32LE(out, LC_SYMTAB);
  wrU32LE(out, 24);
  wrU32LE(out, symOff);
  wrU32LE(out, nSyms);
  wrU32LE(out, strOff);
  wrU32LE(out, strSize);

  // 8. LC_DYSYMTAB.
  wrU32LE(out, LC_DYSYMTAB);
  wrU32LE(out, 80);
  wrU32LE(out, 0); // ilocalsym
  wrU32LE(out, 0); // nlocalsym
  wrU32LE(out, 0); // iextdefsym
  wrU32LE(out, nExtDefSyms); // nextdefsym
  wrU32LE(out, nExtDefSyms); // iundefsym
  wrU32LE(out, nUndefSyms); // nundefsym
  for (let k = 0; k < 12; k++) wrU32LE(out, 0);

  // 9. LC_LOAD_DYLINKER.
  wrU32LE(out, LC_LOAD_DYLINKER);
  wrU32LE(out, dylinkerCmdSize);
  wrU32LE(out, 12);
  wrFixed(out, dylinkerPath, dylinkerCmdSize - 12);

  // 10. LC_BUILD_VERSION (macOS 11.0).
  wrU32LE(out, LC_BUILD_VERSION);
  wrU32LE(out, 24);
  wrU32LE(out, 1); // PLATFORM_MACOS
  wrU32LE(out, 0x000b0000); // minos 11.0
  wrU32LE(out, 0x000e0000); // sdk 14.0
  wrU32LE(out, 0); // ntools

  // 11. LC_MAIN.
  wrU32LE(out, LC_MAIN);
  wrU32LE(out, 24);
  wrU64LE(out, entryVm - TEXT_VMADDR);
  wrU64LE(out, 0); // stacksize

  // 12. LC_LOAD_DYLIB (/usr/lib/libSystem.B.dylib).
  wrU32LE(out, LC_LOAD_DYLIB);
  wrU32LE(out, dylibCmdSize);
  wrU32LE(out, 24);
  wrU32LE(out, 2); // timestamp
  wrU32LE(out, 0x054f0000); // current_version
  wrU32LE(out, 0x00010000); // compatibility_version
  wrFixed(out, libSystemPath, dylibCmdSize - 24);

  // 13. LC_CODE_SIGNATURE.
  wrU32LE(out, LC_CODE_SIGNATURE);
  wrU32LE(out, 16);
  wrU32LE(out, codeSigOff);
  wrU32LE(out, codeSigSize);

  // Write __TEXT section contents.
  for (const k of textSects) {
    const s: Ref<OutSection> = outSects[k]!;
    while ((out.length as i64) < s.fileoff) out.push(0);
    for (const b of s.bytes) out.push(b);
  }
  while ((out.length as i64) < textFileSize) out.push(0);

  // Write __DATA_CONST and __DATA backing pages.
  for (const b of dataConstBuf) out.push(b);
  for (const b of dataBuf) out.push(b);

  // Write __LINKEDIT: chained fixups, symtab, strtab.
  while ((out.length as i64) < fixupsOff) out.push(0);
  for (const b of fixupsBlob) out.push(b);
  while ((out.length as i64) < symOff) out.push(0);
  for (const b of symtabBytes) out.push(b);
  while ((out.length as i64) < strOff) out.push(0);
  for (const b of strtabBytes) out.push(b);
  while ((out.length as i64) < codeSigOff) out.push(0);

  // Compute and append ad-hoc SHA-256 LC_CODE_SIGNATURE.
  const sig = buildCodeSignature(out, codeSigOff, textFileSize, identifier);
  for (const b of sig) out.push(b);
  return out;
}

// Validates external link flags for `--linker fish` (which currently links against
// `/usr/lib/libSystem.B.dylib` only) and extracts any `--sysroot` path from `targetCompile`.
/** @throws {Error} */
export function validateFishLinkerFlags(
  links: Ref<string[]>,
  extraLinkFlags: Ref<string[]>,
  targetCompile: Ref<string[]>,
): string | undefined {
  for (const lib of links) {
    if (lib !== "System" && lib !== "System.B")
      throw new Error(
        `fishc: '--linker fish' currently supports libSystem.B.dylib only (cannot link '-l${lib}'); omit '--linker fish' when linking extra libraries or frameworks`,
      );
  }
  for (const flag of extraLinkFlags) {
    if (
      flag === "-lSystem" ||
      flag === "-lSystem.B" ||
      flag === "-lm" ||
      flag === "-lpthread" ||
      flag === "-pthread"
    )
      continue;
    throw new Error(
      `fishc: '--linker fish' currently supports libSystem.B.dylib only (unsupported link flag '${flag}'); omit '--linker fish' when linking extra libraries or frameworks`,
    );
  }
  for (let i: usize = 0; i < targetCompile.length; i++) {
    const f = targetCompile[i]!;
    if (f === "--sysroot" && i + 1 < targetCompile.length)
      return targetCompile[i + 1]!;
    if (f.startsWith("--sysroot=")) return f.slice(10);
  }
  return undefined;
}

// Links `.o` and `.a` files on disk into an executable Mach-O binary at `outPath` (chmod 0o755).
/** @throws {Error | IoError} */
export function linkMachOFiles(
  inputPaths: Ref<string[]>,
  outPath: string,
  options: MachOLinkOptions = {},
): void {
  let inputs: MachOInputObject[] = [];
  for (const p of inputPaths) {
    inputs.push({ name: p, bytes: readFileSync(p) });
  }
  const mergedOptions: MachOLinkOptions = {
    ...options,
    identifier: options.identifier ?? basename(outPath),
  };
  const bytes = linkMachO(inputs, mergedOptions);
  writeFileSync(outPath, bytes);
  chmodSync(outPath, 0o755);
}
