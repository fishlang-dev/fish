// End-to-end tests for the pure-Fish arm64 Mach-O linker (`src/macholink.fsh`):
// links real Mach-O objects (from `fishc native-object` and `clang -c`) and BSD static
// archives (`.a`) into directly executable, ad-hoc signed macOS arm64 binaries without
// invoking `ld` or `codesign`, executes them, checks stdout/exit status/codesign validity,
// and tests error handling for undefined symbols, duplicate symbols, and relocation range/alignment.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import {
  linkMachO,
  linkMachOFiles,
  validateFishLinkerFlags,
} from "../../src/macholink.fsh";
import { fishcPath, removed, same, scratch, text } from "./support.fsh";

const IS_DARWIN_ARM64 =
  process.platform === "darwin" && process.arch === "arm64";

function compileC(dir: string, name: string, source: string): string {
  const cPath = join(dir, `${name}.c`);
  const oPath = join(dir, `${name}.o`);
  try {
    writeFileSync(cPath, source);
  } catch (e) {
    assert(false, `can't write ${cPath}: ${e.message}`);
  }
  const res = spawnSync("clang", ["-c", "-O1", cPath, "-o", oPath]);
  assert(
    res.status === 0,
    `clang -c ${name}.c failed (status ${res.status ?? -1}):\n${text(res.stderr)}`,
  );
  return oPath;
}

function linkFiles(inputs: Ref<string[]>, outPath: string): void {
  try {
    linkMachOFiles(inputs, outPath);
  } catch (e) {
    assert(false, `linkMachOFiles failed: ${e.message}`);
  }
}

function compileNativeIr(dir: string, name: string, ir: string): string {
  const oPath = join(dir, `${name}.o`);
  const res = spawnSync(fishcPath(), ["native-object", "-o", oPath], {
    input: ir,
  });
  assert(
    res.status === 0,
    `fishc native-object ${name} failed (status ${res.status ?? -1}):\n${text(res.stderr)}`,
  );
  return oPath;
}

function verifyCodesign(binPath: string): void {
  const res = spawnSync("codesign", ["-v", "--strict", binPath]);
  assert(
    res.status === 0,
    `codesign -v --strict failed (status ${res.status ?? -1}):\n${text(res.stderr)}`,
  );
}

function pushU16(out: Mut<u8[]>, v: i64): void {
  out.push((v & 0xff) as u8);
  out.push(((v >> 8) & 0xff) as u8);
}

function pushU32(out: Mut<u8[]>, v: i64): void {
  out.push((v & 0xff) as u8);
  out.push(((v >> 8) & 0xff) as u8);
  out.push(((v >> 16) & 0xff) as u8);
  out.push(((v >> 24) & 0xff) as u8);
}

function pushU64(out: Mut<u8[]>, v: i64): void {
  for (let i: i64 = 0; i < 8; i++) out.push(((v >> (i * 8)) & 0xff) as u8);
}

function pushFixed(out: Mut<u8[]>, s: string, n: i64): void {
  const raw = new TextEncoder().encode(s);
  for (let i: i64 = 0; i < n; i++)
    out.push((i as usize) < raw.length ? raw[i as usize]! : (0 as u8));
}

// Helper to build a minimal synthetic arm64 Mach-O .o with one __TEXT,__text instruction,
// one relocation, and one external symbol (defined as N_ABS at `targetAbsAddr`).
function buildSyntheticRelocObject(
  insn: i64,
  relType: i64,
  pcrel: boolean,
  targetAbsAddr: i64,
): u8[] {
  let out: u8[] = [];

  // Layout: header (32) + LC_SEGMENT_64 (72 + 80 = 152) + LC_SYMTAB (24) = 208.
  const segCmdSize: i64 = 152;
  const symCmdSize: i64 = 24;
  const sizeofcmds = segCmdSize + symCmdSize;
  const textOff: i64 = 32 + sizeofcmds; // 208
  const textSize: i64 = 8; // 2 instructions
  const relOff: i64 = textOff + textSize; // 216
  const symOff: i64 = relOff + 8; // 224 (1 reloc)
  const strOff: i64 = symOff + 32; // 256 (2 symbols: _main, _target)
  const strBytes = new TextEncoder().encode("\0_main\0_target\0");

  // mach_header_64
  pushU32(out, 0xfeedfacf);
  pushU32(out, 0x0100000c);
  pushU32(out, 0);
  pushU32(out, 1); // MH_OBJECT
  pushU32(out, 2); // ncmds
  pushU32(out, sizeofcmds);
  pushU32(out, 0);
  pushU32(out, 0);

  // LC_SEGMENT_64
  pushU32(out, 0x19);
  pushU32(out, segCmdSize);
  pushFixed(out, "", 16);
  pushU64(out, 0);
  pushU64(out, textSize);
  pushU64(out, textOff);
  pushU64(out, textSize);
  pushU32(out, 7);
  pushU32(out, 7);
  pushU32(out, 1);
  pushU32(out, 0);

  // section_64 (__TEXT, __text)
  pushFixed(out, "__text", 16);
  pushFixed(out, "__TEXT", 16);
  pushU64(out, 0);
  pushU64(out, textSize);
  pushU32(out, textOff);
  pushU32(out, 2);
  pushU32(out, relOff);
  pushU32(out, 1);
  pushU32(out, 0x80000400);
  pushU32(out, 0);
  pushU32(out, 0);
  pushU32(out, 0);

  // LC_SYMTAB
  pushU32(out, 0x2);
  pushU32(out, symCmdSize);
  pushU32(out, symOff);
  pushU32(out, 2);
  pushU32(out, strOff);
  pushU32(out, strBytes.length as i64);

  // __text bytes: insn + ret (0xd65f03c0)
  pushU32(out, insn);
  pushU32(out, 0xd65f03c0);

  // relocation_info: r_address=0, symbolnum=1 (_target), pcrel, length=2 (4 bytes), extern=1, relType
  pushU32(out, 0);
  pushU32(
    out,
    1 |
      ((pcrel ? 1 : 0) << 24) |
      (2 << 25) |
      (1 << 27) |
      ((relType & 0xf) << 28),
  );

  // sym 0: _main (N_SECT | N_EXT, sect=1, value=0)
  pushU32(out, 1);
  out.push(0x0f as u8);
  out.push(1 as u8);
  pushU16(out, 0);
  pushU64(out, 0);

  // sym 1: _target (N_ABS | N_EXT, sect=0, value=targetAbsAddr)
  pushU32(out, 7);
  out.push(0x03 as u8);
  out.push(0 as u8);
  pushU16(out, 0);
  pushU64(out, targetAbsAddr);

  // string table
  for (const b of strBytes) out.push(b);
  return out;
}

test("links a fishc native-object arm64 .o with multiple libSystem imports and executes it", () => {
  if (!IS_DARWIN_ARM64) return;
  const dir = scratch("fish-macholink-native-");
  try {
    const ir = [
      '@msg1 = private unnamed_addr constant [7 x i8] c"first!\\0A"',
      '@msg2 = private unnamed_addr constant [8 x i8] c"second!\\0A"',
      "declare i64 @write(i32, ptr, i64)",
      "declare void @_exit(i32)",
      "define i32 @main() {",
      "entry:",
      "  %r1 = call i64 @write(i32 1, ptr @msg1, i64 7)",
      "  %r2 = call i64 @write(i32 1, ptr @msg2, i64 8)",
      "  call void @_exit(i32 42)",
      "  ret i32 0",
      "}",
      "",
    ].join("\n");
    const obj = compileNativeIr(dir, "multi", ir);
    const bin = join(dir, "multi_bin");
    linkFiles([obj], bin);
    verifyCodesign(bin);

    const run = spawnSync(bin, []);
    same(`${run.status ?? -1}`, "42", "exit code");
    same(text(run.stdout), "first!\nsecond!\n", "stdout");
  } finally {
    removed(dir);
  }
});

test("links multiple arm64 .o files with cross-object calls, globals, rebases, strings, and libSystem", () => {
  if (!IS_DARWIN_ARM64) return;
  const dir = scratch("fish-macholink-multi-");
  try {
    const helperObj = compileC(
      dir,
      "helper",
      `
#include <stdint.h>

int64_t g_counter = 10;
int64_t g_bss_value;
const char *g_greeting = "hello from helper";

int64_t add_and_bump(int64_t x) {
  g_counter += x;
  g_bss_value += 2;
  return g_counter + g_bss_value;
}

typedef int64_t (*fn_t)(int64_t);
fn_t g_fn_ptr = add_and_bump;

__attribute__((weak)) int64_t weak_override(void) {
  return 111;
}
`,
    );

    const mainObj = compileC(
      dir,
      "main",
      `
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

extern int64_t g_counter;
extern int64_t g_bss_value;
extern const char *g_greeting;
extern int64_t add_and_bump(int64_t x);
typedef int64_t (*fn_t)(int64_t);
extern fn_t g_fn_ptr;

int64_t weak_override(void) {
  return 777;
}

int main(void) {
  int64_t a = add_and_bump(5);
  int64_t b = g_fn_ptr(3);
  puts(g_greeting);
  printf("a=%lld b=%lld counter=%lld bss=%lld weak=%lld\\n",
         (long long)a, (long long)b, (long long)g_counter,
         (long long)g_bss_value, (long long)weak_override());
  fflush(stdout);
  const char *tail = "done\\n";
  write(1, tail, 5);
  exit(7);
}
`,
    );

    const bin = join(dir, "multi_c");
    linkFiles([mainObj, helperObj], bin);
    verifyCodesign(bin);

    const run = spawnSync(bin, []);
    same(`${run.status ?? -1}`, "7", "exit code");
    same(
      text(run.stdout),
      "hello from helper\na=17 b=22 counter=18 bss=4 weak=777\ndone\n",
      "stdout",
    );
  } finally {
    removed(dir);
  }
});

test("links static BSD archive (.a) with lazy member extraction", () => {
  if (!IS_DARWIN_ARM64) return;
  const dir = scratch("fish-macholink-archive-");
  try {
    const usedObj = compileC(
      dir,
      "used",
      `
#include <stdint.h>
int64_t archive_mul(int64_t a, int64_t b) {
  return a * b;
}
`,
    );
    // Unused member references a nonexistent symbol; lazy archive extraction must skip it.
    const unusedObj = compileC(
      dir,
      "unused",
      `
extern int nonexistent_never_called(void);
int dead_archive_fn(void) {
  return nonexistent_never_called();
}
`,
    );
    const archivePath = join(dir, "libcalc.a");
    const arRes = spawnSync("ar", ["rcs", archivePath, usedObj, unusedObj]);
    assert(
      arRes.status === 0,
      `ar rcs failed:\n${text(arRes.stderr)}`,
    );

    const mainObj = compileC(
      dir,
      "main",
      `
#include <stdint.h>
#include <stdio.h>
extern int64_t archive_mul(int64_t a, int64_t b);
int main(void) {
  printf("product=%lld\\n", (long long)archive_mul(6, 7));
  return 0;
}
`,
    );

    const bin = join(dir, "archive_bin");
    linkFiles([mainObj, archivePath], bin);
    verifyCodesign(bin);

    const run = spawnSync(bin, []);
    same(`${run.status ?? -1}`, "0", "exit code");
    same(text(run.stdout), "product=42\n", "stdout");
  } finally {
    removed(dir);
  }
});

test("reports undefined symbol errors clearly", () => {
  if (!IS_DARWIN_ARM64) return;
  const dir = scratch("fish-macholink-undef-");
  try {
    const obj = compileC(
      dir,
      "undef",
      `
extern int totally_missing_symbol_xyz(void);
int main(void) {
  return totally_missing_symbol_xyz();
}
`,
    );
    let errMsg = "";
    try {
      linkMachOFiles([obj], join(dir, "out"));
    } catch (e) {
      errMsg = e.message;
    }
    assert(
      errMsg.includes("undefined symbol") &&
        errMsg.includes("_totally_missing_symbol_xyz"),
      `expected undefined symbol error, got: ${errMsg}`,
    );
  } finally {
    removed(dir);
  }
});

test("reports duplicate strong symbol errors clearly", () => {
  if (!IS_DARWIN_ARM64) return;
  const dir = scratch("fish-macholink-dup-");
  try {
    const o1 = compileC(
      dir,
      "dup1",
      `
int collide(void) { return 1; }
int main(void) { return collide(); }
`,
    );
    const o2 = compileC(
      dir,
      "dup2",
      `
int collide(void) { return 2; }
`,
    );
    let errMsg = "";
    try {
      linkMachOFiles([o1, o2], join(dir, "out"));
    } catch (e) {
      errMsg = e.message;
    }
    assert(
      errMsg.includes("duplicate symbol") && errMsg.includes("_collide"),
      `expected duplicate symbol error, got: ${errMsg}`,
    );
  } finally {
    removed(dir);
  }
});

test("rejects out-of-range BRANCH26, out-of-range PAGE21, and misaligned PAGEOFF12 relocations", () => {
  // 1. Out-of-range ARM64_RELOC_BRANCH26 (bl #0 targeting 0x120000000, > +128 MiB from __TEXT).
  {
    const objBytes = buildSyntheticRelocObject(
      0x94000000, // bl #0
      2, // ARM64_RELOC_BRANCH26
      true,
      0x120000000,
    );
    let errMsg = "";
    try {
      linkMachO([{ name: "branch_oob.o", bytes: objBytes }]);
    } catch (e) {
      errMsg = e.message;
    }
    assert(
      errMsg.includes("ARM64_RELOC_BRANCH26") && errMsg.includes("out of"),
      `expected BRANCH26 range error, got: ${errMsg}`,
    );
  }

  // 2. Out-of-range ARM64_RELOC_PAGE21 (adrp x0, #0 targeting 0x500000000, > +4 GiB from __TEXT).
  {
    const objBytes = buildSyntheticRelocObject(
      0x90000000, // adrp x0, #0
      3, // ARM64_RELOC_PAGE21
      true,
      0x500000000,
    );
    let errMsg = "";
    try {
      linkMachO([{ name: "page21_oob.o", bytes: objBytes }]);
    } catch (e) {
      errMsg = e.message;
    }
    assert(
      errMsg.includes("ARM64_RELOC_PAGE21") && errMsg.includes("out of"),
      `expected PAGE21 range error, got: ${errMsg}`,
    );
  }

  // 3. Misaligned ARM64_RELOC_PAGEOFF12 (64-bit ldr x0, [x0, #0] targeting odd address 0x100000003).
  {
    const objBytes = buildSyntheticRelocObject(
      0xf9400000, // ldr x0, [x0, #0] (size=3 -> 8-byte aligned)
      4, // ARM64_RELOC_PAGEOFF12
      false,
      0x100000003,
    );
    let errMsg = "";
    try {
      linkMachO([{ name: "pageoff12_unaligned.o", bytes: objBytes }]);
    } catch (e) {
      errMsg = e.message;
    }
    assert(
      errMsg.includes("ARM64_RELOC_PAGEOFF12") &&
        errMsg.includes("not 8-byte aligned"),
      `expected PAGEOFF12 alignment error, got: ${errMsg}`,
    );
  }
});

test("rejects malformed Mach-O headers, sections, relocations, and BSD archives", () => {
  // 1. Load command exceeding 32 + sizeofcmds.
  {
    let bad = buildSyntheticRelocObject(0xd503201f, 2, true, 0x100000000);
    // Shrink sizeofcmds (offset 20) to 16 while ncmds=2 and first cmdsize=152.
    bad[20] = 16 as u8;
    bad[21] = 0 as u8;
    let errMsg = "";
    try {
      linkMachO([{ name: "bad_sizeofcmds.o", bytes: bad }]);
    } catch (e) {
      errMsg = e.message;
    }
    assert(
      errMsg.includes("invalid load command size"),
      `expected load command bounds error, got: ${errMsg}`,
    );
  }

  // 2. LC_SEGMENT_64 with negative section size (bit 63 set).
  {
    let bad = buildSyntheticRelocObject(0xd503201f, 2, true, 0x100000000);
    // Section 0 starts at 32 + 72 = 104; size is at 104 + 40 = 144 (8 bytes). Set bit 63.
    bad[151] = 0x80 as u8;
    let errMsg = "";
    try {
      linkMachO([{ name: "neg_sect_size.o", bytes: bad }]);
    } catch (e) {
      errMsg = e.message;
    }
    assert(
      errMsg.includes("negative size"),
      `expected negative section size error, got: ${errMsg}`,
    );
  }

  // 3. Truncated LC_SYMTAB string table.
  {
    let bad = buildSyntheticRelocObject(0xd503201f, 2, true, 0x100000000);
    // LC_SYMTAB starts at 32 + 152 = 184; strsize is at 184 + 20 = 204. Set strsize = 0x00010000.
    bad[204] = 0x00 as u8;
    bad[205] = 0x00 as u8;
    bad[206] = 0x01 as u8;
    bad[207] = 0x00 as u8;
    let errMsg = "";
    try {
      linkMachO([{ name: "trunc_strtab.o", bytes: bad }]);
    } catch (e) {
      errMsg = e.message;
    }
    assert(
      errMsg.includes("truncated string table"),
      `expected truncated string table error, got: ${errMsg}`,
    );
  }

  // 4. Relocation with out-of-range symbol index.
  {
    let bad = buildSyntheticRelocObject(0xd503201f, 2, true, 0x100000000);
    // Reloc 0 is at offset 216; r_info is at 220; set symbolNum = 99 (only 2 symbols exist).
    bad[220] = 99 as u8;
    let errMsg = "";
    try {
      linkMachO([{ name: "oob_symnum.o", bytes: bad }]);
    } catch (e) {
      errMsg = e.message;
    }
    assert(
      errMsg.includes("symbol index") && errMsg.includes("out of range"),
      `expected OOB symbol index error, got: ${errMsg}`,
    );
  }

  // 5. Relocation with out-of-range r_address (past section size).
  {
    let bad = buildSyntheticRelocObject(0xd503201f, 2, true, 0x100000000);
    // Reloc 0 r_address is at offset 216; set r_address = 6 (6 + 4 > 8).
    bad[216] = 6 as u8;
    let errMsg = "";
    try {
      linkMachO([{ name: "oob_reloc_addr.o", bytes: bad }]);
    } catch (e) {
      errMsg = e.message;
    }
    assert(
      errMsg.includes("relocation offset") && errMsg.includes("exceeds section"),
      `expected OOB relocation address error, got: ${errMsg}`,
    );
  }

  // 6. Malformed BSD archive with #1/999 extended name exceeding rawSize (10).
  {
    const header =
      "!<arch>\n" +
      "#1/999          " + // 16-byte name
      "0           " + // 12-byte mtime
      "0     " + // 6-byte uid
      "0     " + // 6-byte gid
      "100644  " + // 8-byte mode
      "10        " + // 10-byte size
      "`\n" + // 2-byte fmag
      "0123456789"; // 10-byte payload
    const bytes = new TextEncoder().encode(header);
    let errMsg = "";
    try {
      linkMachO([{ name: "bad.a", bytes }]);
    } catch (e) {
      errMsg = e.message;
    }
    assert(
      errMsg.includes("invalid BSD extended member name length"),
      `expected invalid BSD extended member name error, got: ${errMsg}`,
    );
  }
});

test("--linker fish validates external link flags and forwards sysroot", () => {
  // Allowed system flags and sysroot extraction.
  const sysroot = validateFishLinkerFlags(
    ["System"],
    ["-lSystem", "-lm", "-lpthread"],
    ["--sysroot", "/tmp/sdk"],
  );
  same(sysroot ?? "", "/tmp/sdk", "extracted sysroot");

  // Extra -l library is rejected clearly.
  let errLib = "";
  try {
    validateFishLinkerFlags(["z"], [], []);
  } catch (e) {
    errLib = e.message;
  }
  assert(
    errLib.includes("libSystem.B.dylib only") && errLib.includes("-lz"),
    `expected -lz rejection, got: ${errLib}`,
  );

  // Extra framework or native link flag is rejected clearly.
  let errFlag = "";
  try {
    validateFishLinkerFlags([], ["-framework", "Security"], []);
  } catch (e) {
    errFlag = e.message;
  }
  assert(
    errFlag.includes("libSystem.B.dylib only") && errFlag.includes("-framework"),
    `expected -framework rejection, got: ${errFlag}`,
  );
});
