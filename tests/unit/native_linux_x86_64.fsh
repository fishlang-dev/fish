// Unit tests for ELF64 object emission (AArch64 Linux and x86-64 Linux), x86-64 native lowering,
// DWARF .eh_frame unwind tables, .gcc_except_table LSDAs, and x86-64 Mach-O packaging.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join, relative, resolve } from "std:path";
import { Lowering } from "../../src/arm64.fsh";
import {
  elfArm64ObjectOf,
  elfX86_64ObjectOf,
  EM_AARCH64,
  EM_X86_64,
} from "../../src/elf.fsh";
import { Ir } from "../../src/irread.fsh";
import { machoX86_64ObjectOf } from "../../src/macho.fsh";
import { X64Lowering } from "../../src/x86_64.fsh";
import { fishcPath, removed, same, scratch, text } from "./support.fsh";

function readU16(buf: Ref<u8[]>, off: usize): i64 {
  return (buf[off]! as i64) | ((buf[off + 1]! as i64) << 8);
}

function readU32(buf: Ref<u8[]>, off: usize): i64 {
  return (
    (buf[off]! as i64) |
    ((buf[off + 1]! as i64) << 8) |
    ((buf[off + 2]! as i64) << 16) |
    ((buf[off + 3]! as i64) << 24)
  );
}

function readU64(buf: Ref<u8[]>, off: usize): i64 {
  return readU32(buf, off) | (readU32(buf, off + 4) << 32);
}

function readCString(buf: Ref<u8[]>, off: usize): string {
  let end = off;
  while (end < buf.length && buf[end]! !== 0) end++;
  return new TextDecoder().decode(buf.slice(off as i64, end as i64));
}

function elfSectionNames(obj: Ref<u8[]>): string[] {
  const shoff = readU64(obj, 40) as usize;
  const shentsize = readU16(obj, 58) as usize;
  const shnum = readU16(obj, 60) as usize;
  const shstrndx = readU16(obj, 62) as usize;
  const strShOff = shoff + shstrndx * shentsize;
  const strOff = readU64(obj, strShOff + 24) as usize;
  let names: string[] = [];
  for (let i: usize = 0; i < shnum; i++) {
    const off = shoff + i * shentsize;
    const nameIdx = readU32(obj, off) as usize;
    names.push(readCString(obj, strOff + nameIdx));
  }
  return names;
}

function runObjdump(obj: Ref<u8[]>, filename: string, args: string[]): string {
  const dir = scratch("fish-native-obj-");
  const path = join(dir, filename);
  try {
    writeFileSync(path, obj.clone());
  } catch (e) {
    removed(dir);
    assert(false, `failed to write ${path}: ${e.message}`);
  }
  const res = spawnSync("objdump", [...args, path]);
  const out = text(res.stdout);
  const err = text(res.stderr);
  removed(dir);
  assert(
    res.status === 0,
    `objdump ${args.join(" ")} failed (${res.status ?? -1}): ${err}`,
  );
  return out;
}

const RICH_IR = [
  "@ro_const = private constant [4 x i8] c\"hi!\\00\", align 4",
  "@mut_val = global i64 42, align 8",
  "@zero_bss = global [16 x i8] zeroinitializer, align 8",
  "@ptr_table = global ptr @mut_val, align 8",
  "@llvm.global_ctors = appending global [1 x { i32, ptr, ptr }] [{ i32, ptr, ptr } { i32 65535, ptr @init_fn, ptr null }]",
  "",
  "declare i64 @ext_helper(i64, double)",
  "declare i32 @__gcc_personality_v0(...)",
  "declare void @_Unwind_Resume(ptr)",
  "",
  "define void @init_fn() {",
  "entry:",
  "  store i64 99, ptr @mut_val",
  "  ret void",
  "}",
  "",
  "define i64 @arith_and_ctrl(i64 %a, i64 %b, double %x) {",
  "entry:",
  "  %slot = alloca { i64, i64 }",
  "  %p0 = getelementptr inbounds { i64, i64 }, ptr %slot, i64 0, i32 0",
  "  store i64 %a, ptr %p0",
  "  %p1 = getelementptr inbounds { i64, i64 }, ptr %slot, i64 0, i32 1",
  "  store i64 %b, ptr %p1",
  "  %sum = add i64 %a, %b",
  "  %prod = mul i64 %sum, %b",
  "  %quot = sdiv i64 %prod, 3",
  "  %rem = urem i64 %a, 7",
  "  %sh = shl i64 %rem, 2",
  "  %mix = xor i64 %quot, %sh",
  "  %dx = fadd double %x, %x",
  "  %dm = fmul double %dx, %x",
  "  %fc = fcmp ogt double %dm, %x",
  "  %fi = fptosi double %dm to i64",
  "  %cmp = icmp sgt i64 %mix, 10",
  "  %sel = select i1 %fc, i64 %fi, i64 %mix",
  "  br i1 %cmp, label %then, label %else",
  "then:",
  "  %c1 = call i64 @ext_helper(i64 %sel, double %dm)",
  "  br label %merge",
  "else:",
  "  %loaded = load i64, ptr @mut_val",
  "  %c2 = add i64 %loaded, %sel",
  "  br label %merge",
  "merge:",
  "  %res = phi i64 [ %c1, %then ], [ %c2, %else ]",
  "  switch i64 %res, label %def [",
  "    i64 0, label %case0",
  "    i64 1, label %case1",
  "  ]",
  "case0:",
  "  ret i64 100",
  "case1:",
  "  ret i64 200",
  "def:",
  "  ret i64 %res",
  "}",
  "",
  "define i64 @may_throw(i64 %n) personality ptr @__gcc_personality_v0 {",
  "entry:",
  "  %r = invoke i64 @ext_helper(i64 %n, double 1.5) to label %ok unwind label %lpad",
  "ok:",
  "  ret i64 %r",
  "lpad:",
  "  %lp = landingpad { ptr, i32 } cleanup",
  "  resume { ptr, i32 } %lp",
  "}",
  "",
].join("\n");

test("AArch64 Linux ELF64 header, sections, relocations, and DWARF .eh_frame are valid", () => {
  const obj = elfArm64ObjectOf(new TextEncoder().encode(RICH_IR));
  // ELF64 magic + class + endian + ET_REL + EM_AARCH64.
  same(`${obj[0]!}`, "127", "ELF magic 0");
  same(`${obj[1]!}`, "69", "ELF magic E");
  same(`${obj[2]!}`, "76", "ELF magic L");
  same(`${obj[3]!}`, "70", "ELF magic F");
  same(`${obj[4]!}`, "2", "ELFCLASS64");
  same(`${obj[5]!}`, "1", "ELFDATA2LSB");
  same(`${readU16(obj, 16)}`, "1", "ET_REL");
  same(`${readU16(obj, 18)}`, `${EM_AARCH64}`, "EM_AARCH64");

  const secs = elfSectionNames(obj);
  for (const name of [
    ".text",
    ".rodata",
    ".data",
    ".bss",
    ".init_array",
    ".eh_frame",
    ".gcc_except_table",
    ".note.GNU-stack",
    ".symtab",
    ".strtab",
    ".shstrtab",
    ".rela.text",
    ".rela.data",
    ".rela.init_array",
    ".rela.eh_frame",
  ]) {
    assert(secs.includes(name), `missing ELF section ${name}: ${secs.join(", ")}`);
  }

  const dis = runObjdump(obj, "arm64.o", ["-d", "-r"]);
  assert(dis.includes("<init_fn>:"), `missing init_fn in arm64 disasm:\n${dis}`);
  assert(dis.includes("<arith_and_ctrl>:"), `missing arith_and_ctrl in arm64 disasm:\n${dis}`);
  assert(dis.includes("<may_throw>:"), `missing may_throw in arm64 disasm:\n${dis}`);
  assert(dis.includes("R_AARCH64_CALL26"), `missing R_AARCH64_CALL26:\n${dis}`);
  assert(dis.includes("R_AARCH64_ADR_PREL_PG_HI21"), `missing R_AARCH64_ADR_PREL_PG_HI21:\n${dis}`);
  assert(dis.includes("R_AARCH64_ADD_ABS_LO12_NC"), `missing R_AARCH64_ADD_ABS_LO12_NC:\n${dis}`);

  const frames = runObjdump(obj, "arm64_eh.o", ["--dwarf=frames"]);
  assert(frames.includes("CIE"), `missing CIE in arm64 .eh_frame:\n${frames}`);
  assert(frames.includes("FDE"), `missing FDE in arm64 .eh_frame:\n${frames}`);
  assert(frames.includes("zPLR"), `missing zPLR augmentation in arm64 .eh_frame:\n${frames}`);
  assert(frames.includes("Augmentation data:     9B"), `expected indirect personality 0x9b in arm64 .eh_frame:\n${frames}`);
  assert(frames.includes("DW_CFA_def_cfa_register"), `missing CFA register rule:\n${frames}`);
});

test("x86-64 Linux ELF64 header, sections, disassembly, relocations, and DWARF .eh_frame are valid", () => {
  const obj = elfX86_64ObjectOf(new TextEncoder().encode(RICH_IR));
  same(`${obj[0]!}`, "127", "ELF magic 0");
  same(`${obj[4]!}`, "2", "ELFCLASS64");
  same(`${readU16(obj, 16)}`, "1", "ET_REL");
  same(`${readU16(obj, 18)}`, `${EM_X86_64}`, "EM_X86_64");

  const secs = elfSectionNames(obj);
  for (const name of [
    ".text",
    ".rodata",
    ".data",
    ".bss",
    ".init_array",
    ".eh_frame",
    ".gcc_except_table",
    ".note.GNU-stack",
    ".symtab",
    ".strtab",
    ".shstrtab",
    ".rela.text",
    ".rela.data",
    ".rela.init_array",
    ".rela.eh_frame",
  ]) {
    assert(secs.includes(name), `missing x86-64 ELF section ${name}: ${secs.join(", ")}`);
  }

  const dis = runObjdump(obj, "x86_64.o", ["-d", "-r"]);
  assert(dis.includes("<init_fn>:"), `missing init_fn in x86-64 disasm:\n${dis}`);
  assert(dis.includes("<arith_and_ctrl>:"), `missing arith_and_ctrl in x86-64 disasm:\n${dis}`);
  assert(dis.includes("<may_throw>:"), `missing may_throw in x86-64 disasm:\n${dis}`);
  assert(dis.includes("pushq\t%rbp"), `missing pushq %rbp prologue:\n${dis}`);
  assert(dis.includes("movq\t%rsp, %rbp"), `missing movq %rsp, %rbp prologue:\n${dis}`);
  assert(dis.includes("addsd"), `missing addsd float op:\n${dis}`);
  assert(dis.includes("mulsd"), `missing mulsd float op:\n${dis}`);
  assert(dis.includes("ucomisd"), `missing ucomisd float cmp:\n${dis}`);
  assert(dis.includes("cvttsd2si"), `missing cvttsd2si conversion:\n${dis}`);
  assert(dis.includes("idivq"), `missing idivq signed div:\n${dis}`);
  assert(dis.includes("R_X86_64_PLT32"), `missing R_X86_64_PLT32 call reloc:\n${dis}`);
  assert(dis.includes("R_X86_64_PC32"), `missing R_X86_64_PC32 local sym reloc:\n${dis}`);
  assert(dis.includes("_Unwind_Resume"), `missing _Unwind_Resume in landingpad:\n${dis}`);

  const rels = runObjdump(obj, "x86_64_rel.o", ["-r"]);
  assert(rels.includes("R_X86_64_64"), `missing R_X86_64_64 data reloc:\n${rels}`);
  assert(rels.includes("__gcc_personality_v0"), `missing personality reloc:\n${rels}`);
  assert(rels.includes("DW.ref.__gcc_personality_v0"), `missing indirect personality ref symbol:\n${rels}`);

  const frames = runObjdump(obj, "x86_64_eh.o", ["--dwarf=frames"]);
  assert(frames.includes("CIE"), `missing CIE in x86-64 .eh_frame:\n${frames}`);
  assert(frames.includes("FDE"), `missing FDE in x86-64 .eh_frame:\n${frames}`);
  assert(frames.includes("zPLR"), `missing zPLR augmentation in x86-64 .eh_frame:\n${frames}`);
  assert(frames.includes("Augmentation data:     9B"), `expected indirect personality 0x9b in x86-64 .eh_frame:\n${frames}`);
  assert(frames.includes("Return address column: 16"), `missing x86-64 RIP return column 16:\n${frames}`);
  assert(frames.includes("DW_CFA_def_cfa_offset: +16"), `missing CFA offset +16:\n${frames}`);
  assert(
    frames.includes("DW_CFA_def_cfa_register: reg6") ||
      frames.includes("DW_CFA_def_cfa_register: RBP"),
    `missing CFA register RBP (reg6):\n${frames}`,
  );
  assert(frames.includes("LSDA Address:"), `missing LSDA pointer in FDE:\n${frames}`);
  assert(frames.includes("ZERO terminator"), `missing .eh_frame terminator:\n${frames}`);

  // Verify .gcc_except_table LSDA header (0xff, 0xff, 0x01).
  const shoff = readU64(obj, 40) as usize;
  const shentsize = readU16(obj, 58) as usize;
  const lsdaIdx = secs.indexOf(".gcc_except_table");
  assert(lsdaIdx > 0, "missing .gcc_except_table section index");
  const lsdaOff = readU64(obj, shoff + (lsdaIdx as usize) * shentsize + 24) as usize;
  const lsdaSize = readU64(obj, shoff + (lsdaIdx as usize) * shentsize + 32);
  assert(lsdaSize >= 8, `LSDA too small: ${lsdaSize}`);
  same(`${obj[lsdaOff]!}`, "255", "LSDA LPStart omitted (0xff)");
  same(`${obj[lsdaOff + 1]!}`, "255", "LSDA TType omitted (0xff)");
  same(`${obj[lsdaOff + 2]!}`, "1", "LSDA call-site encoding uleb128 (0x01)");
  assert((obj[lsdaOff + 3]! as i64) > 0, "LSDA call-site table should be non-empty");
});

test("x86-64 indirect calls, external GOT references, and aggregate extract/insert disassemble cleanly", () => {
  const ir = [
    "@ext_global = external global i64",
    "",
    "define i64 @indirect_and_agg(ptr %fn, { i64, i64 } %pair) {",
    "entry:",
    "  %a = extractvalue { i64, i64 } %pair, 0",
    "  %b = extractvalue { i64, i64 } %pair, 1",
    "  %p2 = insertvalue { i64, i64 } %pair, i64 %b, 0",
    "  %x = extractvalue { i64, i64 } %p2, 0",
    "  %g = load i64, ptr @ext_global",
    "  %r = call i64 %fn(i64 %a, i64 %x)",
    "  %out = add i64 %r, %g",
    "  ret i64 %out",
    "}",
    "",
  ].join("\n");
  const obj = elfX86_64ObjectOf(new TextEncoder().encode(ir));
  const dis = runObjdump(obj, "x86_64_got.o", ["-d", "-r"]);
  assert(dis.includes("R_X86_64_GOTPCREL"), `missing R_X86_64_GOTPCREL:\n${dis}`);
  assert(dis.includes("callq\t*%r11"), `missing indirect callq *%r11:\n${dis}`);
});

test("x86-64 Mach-O object header, disassembly, and DWARF __eh_frame are valid", () => {
  const obj = machoX86_64ObjectOf(new TextEncoder().encode(RICH_IR));
  // MH_MAGIC_64 = 0xfeedfacf, CPU_TYPE_X86_64 = 0x01000007.
  same(`${readU32(obj, 0)}`, `${0xfeedfacf}`, "MH_MAGIC_64");
  same(`${readU32(obj, 4)}`, `${0x01000007}`, "CPU_TYPE_X86_64");

  const dis = runObjdump(obj, "x86_64_macho.o", ["-d", "-r"]);
  assert(dis.includes("<_arith_and_ctrl>:"), `missing _arith_and_ctrl:\n${dis}`);
  assert(dis.includes("<_may_throw>:"), `missing _may_throw:\n${dis}`);
  assert(dis.includes("pushq\t%rbp"), `missing pushq %rbp:\n${dis}`);

  const frames = runObjdump(obj, "x86_64_macho_eh.o", ["--dwarf=frames"]);
  assert(frames.includes("CIE"), `missing CIE in Mach-O __eh_frame:\n${frames}`);
  assert(frames.includes("FDE"), `missing FDE in Mach-O __eh_frame:\n${frames}`);
  assert(frames.includes("zPLR"), `missing zPLR in Mach-O __eh_frame:\n${frames}`);
  assert(frames.includes("Augmentation data:     9B"), `expected indirect personality 0x9b in Mach-O __eh_frame:\n${frames}`);
});

test("x86-64 handles discarded sret, constant aggregates, and 64-bit fptoui", () => {
  const ir = [
    "declare { i64, i64, i64 } @make_big()",
    "declare void @take_pair({ i64, i64 })",
    "",
    "define { i64, i64 } @const_and_sret(double %x) {",
    "entry:",
    "  call { i64, i64, i64 } @make_big()",
    "  call void @take_pair({ i64, i64 } zeroinitializer)",
    "  call void @take_pair({ i64, i64 } { i64 7, i64 9 })",
    "  %u = fptoui double %x to i64",
    "  ret { i64, i64 } { i64 11, i64 22 }",
    "}",
    "",
  ].join("\n");
  const obj = elfX86_64ObjectOf(new TextEncoder().encode(ir));
  const dis = runObjdump(obj, "x86_64_edge.o", ["-d", "-r"]);
  assert(dis.includes("<const_and_sret>:"), `missing const_and_sret:\n${dis}`);
  assert(dis.includes("ucomisd"), `missing 64-bit fptoui threshold compare:\n${dis}`);
  assert(dis.includes("subsd"), `missing 64-bit fptoui 2^63 subtract:\n${dis}`);
  assert(dis.includes("cvttsd2si"), `missing 64-bit fptoui cvttsd2si:\n${dis}`);
  assert(dis.includes("orq"), `missing 64-bit fptoui high-bit OR:\n${dis}`);
});

test("Linux AArch64 passes variadic arguments in registers per AAPCS64", () => {
  const ir = "define void @f(i64 %a, i64 %b, double %c) {\nentry:\n  ret void\n}\n";
  let read = new Ir(new TextEncoder().encode(ir));
  const lines = read.scan();
  read.func(lines.defines[0]!);
  let types: i64[] = [];
  for (const v of read.f.params) types.push(read.f.vty[v as usize]!);

  const linuxLow = new Lowering(read, false);
  const linuxPl = linuxLow.places(types, 1);
  same(
    `${linuxPl.at[0]!} ${linuxPl.at[1]!} ${linuxPl.at[2]!}`,
    "0 1 32",
    "Linux AAPCS64 variadic args go in x1 and d0",
  );

  let read2 = new Ir(new TextEncoder().encode(ir));
  const lines2 = read2.scan();
  read2.func(lines2.defines[0]!);
  const darwinLow = new Lowering(read2, true);
  const darwinPl = darwinLow.places(types, 1);
  same(
    `${darwinPl.at[0]!} ${darwinPl.at[1]!} ${darwinPl.at[2]!}`,
    "0 64 72",
    "Darwin AAPCS64 variadic args go on the stack",
  );

  // Spilled narrow scalars on Linux AAPCS64 take 8-byte stack slots (not packed like Darwin).
  const spillIr =
    "define void @g(i64 %a0, i64 %a1, i64 %a2, i64 %a3, i64 %a4, i64 %a5, i64 %a6, i64 %a7, i8 %s0, i16 %s1) {\nentry:\n  ret void\n}\n";
  let rLinux = new Ir(new TextEncoder().encode(spillIr));
  const lLinux = rLinux.scan();
  rLinux.func(lLinux.defines[0]!);
  let sTypes: i64[] = [];
  for (const v of rLinux.f.params) sTypes.push(rLinux.f.vty[v as usize]!);
  const spLinux = new Lowering(rLinux, false).places(sTypes, -1);
  same(
    `${spLinux.at[8]!} ${spLinux.at[9]!}`,
    "64 72",
    "Linux AAPCS64 pads spilled i8/i16 args to 8-byte slots",
  );

  // x86-64 returnsInMemory agrees with classifyAgg for packed <=16B structs with unaligned fields.
  const packedIr =
    "define <{ i8, i64 }> @p() {\nentry:\n  ret <{ i8, i64 }> zeroinitializer\n}\n";
  let rPacked = new Ir(new TextEncoder().encode(packedIr));
  const lPacked = rPacked.scan();
  rPacked.func(lPacked.defines[0]!);
  const retTy = rPacked.f.returns;
  const x64Low = new X64Lowering(rPacked);
  assert(
    x64Low.returnsInMemory(retTy),
    "packed <{ i8, i64 }> must return in memory (sret) on x86-64",
  );
});

test("unsupported x86-64 instructions refuse cleanly with exit status 3", () => {
  const dir = scratch("fish-x64-refuse-");
  const elfMod = relative(dir, resolve("../../src/elf.fsh"));
  const probe = join(dir, "probe.fsh");
  const src = [
    `import { elfX86_64ObjectOf } from "${elfMod}";`,
    `function main() {`,
    `  const ir = "define i64 @f(ptr %p) {\\nentry:\\n  %v = atomicrmw add ptr %p, i64 1 seq_cst\\n  ret i64 %v\\n}\\n";`,
    `  elfX86_64ObjectOf(new TextEncoder().encode(ir));`,
    `}`,
    ``,
  ].join("\n");
  try {
    writeFileSync(probe, src);
  } catch (e) {
    removed(dir);
    assert(false, `failed to write probe: ${e.message}`);
  }
  const run = spawnSync(fishcPath(), ["run", probe], { cwd: dir });
  const err = text(run.stderr);
  removed(dir);
  same(
    `${run.status ?? -1}`,
    "3",
    `expected clean refusal exit status 3, got ${run.status ?? -1}: ${err}`,
  );
  assert(
    err.includes("fishc native-object:"),
    `expected native-object refusal message, got: ${err}`,
  );
});
