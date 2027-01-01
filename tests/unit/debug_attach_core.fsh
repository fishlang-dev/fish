// Unit tests for `fishc debug --attach <pid>` and `fishc debug --core <file> <binary>`:
// CLI parsing, file validation, build-ID extraction, embedded DWARF detection,
// split debug info discovery, lldb argument construction, and attach-refusal diagnostics.
import { mkdirSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import {
  buildLldbArgs,
  diagnoseAttachError,
  extractBuildId,
  findSplitDebugInfo,
  hasEmbeddedDebugInfoBytes,
  parseDebugMode,
  parseDwarfdumpUuid,
  parseLsofExecutable,
  parseOtoolUuid,
  parsePid,
  parseReadelfBuildId,
  preflightAttach,
  validateDebugTarget,
  type DebugInfoResult,
  type DebugMode,
} from "../../src/debug.fsh";
import { removed, same, scratch } from "./support.fsh";

function putText(path: string, content: string): void {
  try {
    writeFileSync(path, content);
  } catch (e) {
    assert(false, `writeFileSync failed for ${path}`);
  }
}

function putBytes(path: string, content: Uint8Array): void {
  try {
    writeFileSync(path, content);
  } catch (e) {
    assert(false, `writeFileSync failed for ${path}`);
  }
}

function makeDir(path: string): void {
  try {
    mkdirSync(path, { recursive: true });
  } catch (e) {
    assert(false, `mkdirSync failed for ${path}`);
  }
}

function writeU16LE(buf: Mut<Uint8Array>, off: usize, val: i64): void {
  buf[off] = (val & 0xff) as u8;
  buf[off + 1] = ((val >> 8) & 0xff) as u8;
}

function writeU32LE(buf: Mut<Uint8Array>, off: usize, val: i64): void {
  buf[off] = (val & 0xff) as u8;
  buf[off + 1] = ((val >> 8) & 0xff) as u8;
  buf[off + 2] = ((val >> 16) & 0xff) as u8;
  buf[off + 3] = ((val >> 24) & 0xff) as u8;
}

function writeU64LE(buf: Mut<Uint8Array>, off: usize, val: i64): void {
  writeU32LE(buf, off, val & 0xffffffff);
  writeU32LE(buf, off + 4, (val >> 32) & 0xffffffff);
}

function writeAscii(buf: Mut<Uint8Array>, off: usize, text: string): void {
  for (let i: i64 = 0; i < (text.length as i64); i++)
    buf[off + (i as usize)] = text.charCodeAt(i as usize) as u8;
}

// Builds a minimal 64-bit little-endian Mach-O with LC_UUID and optional __DWARF segment.
function fakeMacho(uuidBytes: Ref<i64[]>, withDwarf: boolean): Uint8Array {
  const ncmds: i64 = withDwarf ? 2 : 1;
  const dwarfCmdSize: i64 = 72;
  const totalSize: usize = withDwarf ? 32 + 24 + 72 : 32 + 24;
  let buf = new Uint8Array(totalSize);
  writeU32LE(buf, 0, 0xfeedfacf); // MH_MAGIC_64
  writeU32LE(buf, 16, ncmds);
  writeU32LE(buf, 20, withDwarf ? 24 + dwarfCmdSize : 24);
  // LC_UUID = 0x1b, cmdsize = 24
  writeU32LE(buf, 32, 0x1b);
  writeU32LE(buf, 36, 24);
  for (let i: i64 = 0; i < 16; i++)
    buf[40 + (i as usize)] = uuidBytes[i as usize]! as u8;
  if (withDwarf) {
    // LC_SEGMENT_64 = 0x19, cmdsize = 72, segname = "__DWARF"
    writeU32LE(buf, 56, 0x19);
    writeU32LE(buf, 60, dwarfCmdSize);
    writeAscii(buf, 64, "__DWARF");
  }
  return buf;
}

// Builds a minimal 64-bit little-endian ELF with a GNU build-id note and optional `.debug_info`.
function fakeElf(buildIdBytes: Ref<i64[]>, withDwarf: boolean): Uint8Array {
  const noteSize: usize = 16 + buildIdBytes.length;
  const noteOff: usize = 64;
  const shstr = withDwarf
    ? "\0.shstrtab\0.note.gnu.build-id\0.debug_info\0"
    : "\0.shstrtab\0.note.gnu.build-id\0";
  const shstrOff: usize = noteOff + ((noteSize + 7) & ~7);
  const shstrSize: usize = shstr.length as usize;
  const shoff: usize = shstrOff + ((shstrSize + 7) & ~7);
  const shnum: i64 = withDwarf ? 4 : 3;
  let buf = new Uint8Array(shoff + (shnum as usize) * 64);

  // ELF64 LE header
  buf[0] = 0x7f;
  buf[1] = 0x45;
  buf[2] = 0x4c;
  buf[3] = 0x46;
  buf[4] = 2; // 64-bit
  buf[5] = 1; // LE
  writeU64LE(buf, 40, shoff as i64);
  writeU16LE(buf, 58, 64);
  writeU16LE(buf, 60, shnum);
  writeU16LE(buf, 62, 1); // shstrndx = 1

  // Note payload: namesz=4, descsz=len, type=3 (NT_GNU_BUILD_ID), "GNU\0", bytes
  writeU32LE(buf, noteOff, 4);
  writeU32LE(buf, noteOff + 4, buildIdBytes.length as i64);
  writeU32LE(buf, noteOff + 8, 3);
  writeAscii(buf, noteOff + 12, "GNU");
  buf[noteOff + 15] = 0;
  for (let i: i64 = 0; i < (buildIdBytes.length as i64); i++)
    buf[noteOff + 16 + (i as usize)] = buildIdBytes[i as usize]! as u8;

  // Section header string table
  writeAscii(buf, shstrOff, shstr);

  // Section 1: .shstrtab (offset 1 in shstr)
  const s1 = shoff + 64;
  writeU32LE(buf, s1, 1);
  writeU32LE(buf, s1 + 4, 3); // SHT_STRTAB
  writeU64LE(buf, s1 + 24, shstrOff as i64);
  writeU64LE(buf, s1 + 32, shstrSize as i64);

  // Section 2: .note.gnu.build-id (offset 11 in shstr)
  const s2 = shoff + 128;
  writeU32LE(buf, s2, 11);
  writeU32LE(buf, s2 + 4, 7); // SHT_NOTE
  writeU64LE(buf, s2 + 24, noteOff as i64);
  writeU64LE(buf, s2 + 32, noteSize as i64);

  if (withDwarf) {
    // Section 3: .debug_info (offset 30 in shstr)
    const s3 = shoff + 192;
    writeU32LE(buf, s3, 30);
    writeU32LE(buf, s3 + 4, 1); // SHT_PROGBITS
  }
  return buf;
}

function expectParseError(
  attachOpt: string | undefined,
  coreOpt: string | undefined,
  symbolsDir: string | undefined,
  positionals: Ref<string[]>,
  flags: Ref<string[]>,
  panicName: string,
  needle: string,
): void {
  let caught: string | undefined = undefined;
  try {
    parseDebugMode(
      attachOpt,
      coreOpt,
      symbolsDir,
      positionals,
      flags,
      panicName,
    );
  } catch (e) {
    caught = (e as { message: string }).message;
  }
  assert(
    caught !== undefined,
    `expected error containing '${needle}', got none`,
  );
  assert(
    caught!.includes(needle),
    `expected error containing '${needle}', got: ${caught!}`,
  );
}

function expectValidateError(mode: Ref<DebugMode>, needle: string): void {
  let caught: string | undefined = undefined;
  try {
    validateDebugTarget(mode);
  } catch (e) {
    caught = (e as { message: string }).message;
  }
  assert(
    caught !== undefined,
    `expected error containing '${needle}', got none`,
  );
  assert(
    caught!.includes(needle),
    `expected error containing '${needle}', got: ${caught!}`,
  );
}

test("parsePid accepts positive integers and rejects zero, negative, or non-integer text", () => {
  assert(parsePid("1") === 1, "pid 1");
  assert(parsePid("42195") === 42195, "pid 42195");
  assert(parsePid("  987  ") === 987, "trimmed pid");
  assert(parsePid("0") === undefined, "zero rejected");
  assert(parsePid("-5") === undefined, "negative rejected");
  assert(parsePid("abc") === undefined, "alpha rejected");
  assert(parsePid("12.3") === undefined, "float rejected");
  assert(parsePid("") === undefined, "empty rejected");
  assert(parsePid("999999999999") === undefined, "overflow rejected");
});

test("parseDebugMode validates --attach, --core, mutual exclusion, and extra flags", () => {
  const attached = parseDebugMode(
    "4321",
    undefined,
    "/tmp/syms",
    [],
    ["attach", "symbols", "panic"],
    "unwind",
  );
  assert(attached.kind === "attach", "attach kind");
  if (attached.kind === "attach") {
    same(`${attached.pid}`, "4321", "parsed pid");
    same(attached.symbolsDir ?? "", "/tmp/syms", "symbols dir");
  }

  const core = parseDebugMode(
    undefined,
    "app.core",
    undefined,
    ["./app"],
    ["core", "panic"],
    "unwind",
  );
  assert(core.kind === "core", "core kind");
  if (core.kind === "core") {
    same(core.coreFile, "app.core", "core file");
    same(core.binary, "./app", "binary");
  }

  expectParseError(
    "123",
    "app.core",
    undefined,
    ["./app"],
    ["attach", "core", "panic"],
    "unwind",
    "cannot be used together",
  );
  expectParseError(
    "0",
    undefined,
    undefined,
    [],
    ["attach", "panic"],
    "unwind",
    "positive integer PID",
  );
  expectParseError(
    "123",
    undefined,
    undefined,
    ["main.fsh"],
    ["attach", "panic"],
    "unwind",
    "takes no source file",
  );
  expectParseError(
    undefined,
    "app.core",
    undefined,
    [],
    ["core", "panic"],
    "unwind",
    "expected a binary path",
  );
  expectParseError(
    undefined,
    "app.core",
    undefined,
    ["./app", "extra"],
    ["core", "panic"],
    "unwind",
    "got extra argument 'extra'",
  );
  expectParseError(
    "123",
    undefined,
    undefined,
    [],
    ["attach", "release", "panic"],
    "unwind",
    "'--release' cannot be used",
  );
  expectParseError(
    "123",
    undefined,
    undefined,
    [],
    ["attach", "panic"],
    "abort",
    "'--panic=abort'",
  );
});

test("validateDebugTarget checks existence and file types for --core and --symbols", () => {
  const root = scratch("fish-debug-validate-");
  const core = join(root, "dump.core");
  const bin = join(root, "prog");
  const syms = join(root, "syms");
  putText(core, "core");
  putText(bin, "bin");
  makeDir(syms);

  const valid: DebugMode = {
    kind: "core",
    coreFile: core,
    binary: bin,
    symbolsDir: syms,
  };
  let validErr: string | undefined = undefined;
  try {
    validateDebugTarget(valid);
  } catch (e) {
    validErr = (e as { message: string }).message;
  }
  assert(validErr === undefined, `unexpected error: ${validErr ?? ""}`);

  expectValidateError(
    {
      kind: "core",
      coreFile: join(root, "missing.core"),
      binary: bin,
      symbolsDir: undefined,
    },
    "core file",
  );
  expectValidateError(
    {
      kind: "core",
      coreFile: syms,
      binary: bin,
      symbolsDir: undefined,
    },
    "not a regular file",
  );
  expectValidateError(
    {
      kind: "core",
      coreFile: core,
      binary: join(root, "missing-bin"),
      symbolsDir: undefined,
    },
    "binary",
  );
  expectValidateError(
    {
      kind: "attach",
      pid: 123,
      symbolsDir: join(root, "no-syms"),
    },
    "symbols directory",
  );
  expectValidateError(
    {
      kind: "attach",
      pid: 123,
      symbolsDir: bin,
    },
    "not a directory",
  );
  removed(root);
});

test("build-ID output parsers handle dwarfdump, otool, and readelf formats", () => {
  same(
    parseDwarfdumpUuid(
      "UUID: 12345678-9abc-def0-1234-56789abcdef0 (arm64) /tmp/prog\n",
    ) ?? "",
    "12345678-9ABC-DEF0-1234-56789ABCDEF0",
    "dwarfdump UUID",
  );
  same(
    parseOtoolUuid(
      "Load command 4\n  cmd LC_SYMTAB\nLoad command 5\n  cmd LC_UUID\n  cmdsize 24\n  uuid aa11bb22-cc33-dd44-ee55-ff6677889900\n",
    ) ?? "",
    "AA11BB22-CC33-DD44-EE55-FF6677889900",
    "otool LC_UUID",
  );
  same(
    parseReadelfBuildId(
      "Displaying notes found in: .note.gnu.build-id\n  Owner  Data size  Description\n  GNU    0x00000014 NT_GNU_BUILD_ID (unique build ID bitstring)\n    Build ID: DEADBEEF0123456789ABCDEF\n",
    ) ?? "",
    "deadbeef0123456789abcdef",
    "readelf Build ID",
  );
});

test("hasEmbeddedDebugInfoBytes detects Mach-O __DWARF and ELF .debug_info", () => {
  const uuid = [
    0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xaa, 0xbb, 0xcc,
    0xdd, 0xee, 0xff, 0x00,
  ];
  assert(
    hasEmbeddedDebugInfoBytes(fakeMacho(uuid, true)),
    "Mach-O with __DWARF",
  );
  assert(
    !hasEmbeddedDebugInfoBytes(fakeMacho(uuid, false)),
    "Mach-O without __DWARF",
  );

  const buildId = [0xde, 0xad, 0xbe, 0xef, 0x12, 0x34, 0x56, 0x78];
  assert(
    hasEmbeddedDebugInfoBytes(fakeElf(buildId, true)),
    "ELF with .debug_info",
  );
  assert(
    !hasEmbeddedDebugInfoBytes(fakeElf(buildId, false)),
    "ELF without .debug_info",
  );
});

test("findSplitDebugInfo resolves adjacent .dSYM, .build-id cache, mismatches, and missing debug info", () => {
  const root = scratch("fish-debug-split-");
  // 1. Mach-O with matching adjacent .dSYM
  const uuidA = [
    0xaa, 0xbb, 0xcc, 0xdd, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88,
    0x99, 0x00, 0xab, 0xcd,
  ];
  const uuidB = [
    0x10, 0x20, 0x30, 0x40, 0x50, 0x60, 0x70, 0x80, 0x90, 0xa0, 0xb0, 0xc0,
    0xd0, 0xe0, 0xf0, 0x01,
  ];
  const macBin = join(root, "app");
  putBytes(macBin, fakeMacho(uuidA, false));
  same(
    extractBuildId(macBin) ?? "",
    "AABBCCDD-1122-3344-5566-77889900ABCD",
    "extracted Mach-O UUID",
  );
  const dsymDwarfDir = join(root, "app.dSYM", "Contents", "Resources", "DWARF");
  makeDir(dsymDwarfDir);
  const dsymDwarf = join(dsymDwarfDir, "app");
  putBytes(dsymDwarf, fakeMacho(uuidA, true));

  const foundMac = findSplitDebugInfo(macBin, undefined, []);
  same(foundMac.symbolFile ?? "", dsymDwarf, "found adjacent .dSYM DWARF");
  assert(foundMac.warning === undefined, "no warning when .dSYM matches");

  // 2. Mismatched adjacent .dSYM is rejected with a clear warning
  putBytes(dsymDwarf, fakeMacho(uuidB, true));
  const mismatchMac = findSplitDebugInfo(macBin, undefined, []);
  assert(mismatchMac.symbolFile === undefined, "mismatched .dSYM not selected");
  assert(
    mismatchMac.warning !== undefined &&
      mismatchMac.warning!.includes("AABBCCDD-1122-3344-5566-77889900ABCD") &&
      mismatchMac.warning!.includes("10203040-5060-7080-90A0-B0C0D0E0F001"),
    `expected mismatch warning, got: ${mismatchMac.warning ?? "<none>"}`,
  );

  // 3. ELF split debug info resolved via `.build-id/<xx>/<rest>.debug` in symbols dir
  const elfId = [0xab, 0xcd, 0xef, 0x01, 0x23, 0x45, 0x67, 0x89];
  const elfBin = join(root, "srv");
  putBytes(elfBin, fakeElf(elfId, false));
  same(
    extractBuildId(elfBin) ?? "",
    "abcdef0123456789",
    "extracted ELF build ID",
  );
  const cacheDir = join(root, "debugcache");
  const buildIdFile = join(cacheDir, ".build-id", "ab", "cdef0123456789.debug");
  makeDir(join(cacheDir, ".build-id", "ab"));
  putBytes(buildIdFile, fakeElf(elfId, true));

  const foundElf = findSplitDebugInfo(elfBin, cacheDir, []);
  same(foundElf.symbolFile ?? "", buildIdFile, "found .build-id .debug");
  assert(foundElf.warning === undefined, "no warning when .build-id matches");

  // 4. Embedded DWARF binary produces no warning even without split files
  const embeddedBin = join(root, "embedded");
  putBytes(embeddedBin, fakeElf(elfId, true));
  const embeddedRes = findSplitDebugInfo(embeddedBin, undefined, []);
  assert(embeddedRes.embedded, "detected embedded DWARF");
  assert(embeddedRes.warning === undefined, "no warning for embedded DWARF");

  // 5. Stripped binary with no split debug info emits a clear warning
  const strippedBin = join(root, "stripped");
  putBytes(strippedBin, fakeElf([0x99, 0x88, 0x77, 0x66, 0x55, 0x44], false));
  const missingRes = findSplitDebugInfo(strippedBin, undefined, []);
  assert(
    missingRes.warning !== undefined &&
      missingRes.warning!.includes("no debug info found") &&
      missingRes.warning!.includes("998877665544"),
    `expected missing debug info warning, got: ${missingRes.warning ?? "<none>"}`,
  );
  removed(root);
});

test("buildLldbArgs loads display rules, split symbols, detach-running settings, and core flags", () => {
  const info: DebugInfoResult = {
    buildId: "abcdef0123456789",
    symbolFile: "/tmp/syms/app.debug",
    searchPaths: ["/tmp/syms"],
    embedded: false,
    warning: undefined,
  };

  const attachArgs = buildLldbArgs(
    { kind: "attach", pid: 7777, symbolsDir: "/tmp/syms" },
    "/tmp/scratch/fish_lldb.py",
    info,
  );
  assert(
    attachArgs.includes('command script import "/tmp/scratch/fish_lldb.py"'),
    "attach loads fish_lldb.py",
  );
  assert(
    attachArgs.includes(
      "settings set target.process.detach-keeps-stopped false",
    ),
    "attach leaves program running on detach",
  );
  assert(
    attachArgs.includes("process attach --pid 7777"),
    "attach runs process attach --pid",
  );
  assert(
    attachArgs.includes('target symbols add "/tmp/syms/app.debug"'),
    "attach adds split symbols",
  );
  assert(
    attachArgs.includes(
      'settings set target.debug-file-search-paths "/tmp/syms"',
    ),
    "attach sets debug-file-search-paths",
  );

  const coreArgs = buildLldbArgs(
    {
      kind: "core",
      coreFile: "/tmp/app.core",
      binary: "/tmp/app",
      symbolsDir: "/tmp/syms",
    },
    "/tmp/scratch/fish_lldb.py",
    info,
  );
  assert(
    coreArgs.includes('command script import "/tmp/scratch/fish_lldb.py"'),
    "core loads fish_lldb.py",
  );
  assert(coreArgs.includes("--core"), "core passes --core");
  assert(coreArgs.includes("/tmp/app.core"), "core passes core file");
  assert(coreArgs.includes("/tmp/app"), "core passes binary");
  assert(
    coreArgs.includes('target symbols add "/tmp/syms/app.debug"'),
    "core adds split symbols",
  );
});

test("buildLldbArgs escapes spaces, quotes, backslashes, and backticks in lldb paths", () => {
  const trickyDir = '/tmp/my "syms"\\dir/`expr`';
  const trickySym = '/tmp/my "syms"\\dir/`expr`/app.debug';
  const trickyRules = '/tmp/my "rules"\\`id`/fish_lldb.py';
  const info: DebugInfoResult = {
    buildId: "abcdef0123456789",
    symbolFile: trickySym,
    searchPaths: [trickyDir],
    embedded: false,
    warning: undefined,
  };

  const args = buildLldbArgs(
    { kind: "attach", pid: 42, symbolsDir: trickyDir },
    trickyRules,
    info,
  );
  assert(
    args.includes(
      'command script import "/tmp/my \\"rules\\"\\\\\\`id\\`/fish_lldb.py"',
    ),
    `escaped rules path: ${args.join(" | ")}`,
  );
  assert(
    args.includes(
      'settings set target.debug-file-search-paths "/tmp/my \\"syms\\"\\\\dir/\\`expr\\`"',
    ),
    `escaped search path: ${args.join(" | ")}`,
  );
  assert(
    args.includes(
      'target symbols add "/tmp/my \\"syms\\"\\\\dir/\\`expr\\`/app.debug"',
    ),
    `escaped symbol path: ${args.join(" | ")}`,
  );
});

test("parseLsofExecutable and diagnoseAttachError handle macOS SIP, Linux Yama, and missing PIDs", () => {
  same(
    parseLsofExecutable(
      "p1234\nftxt\nn/usr/local/bin/myapp\nftxt\nn/usr/lib/dyld\n",
    ) ?? "",
    "/usr/local/bin/myapp",
    "lsof main executable",
  );

  const sip = diagnoseAttachError(
    "error: attach failed: attach failed (Not allowed to attach to process. Look in Console.app near debugserver)",
    1234,
    "darwin",
    undefined,
  );
  assert(
    sip !== undefined &&
      sip!.includes("System Integrity Protection") &&
      sip!.includes("DevToolsSecurity"),
    `SIP diagnostic: ${sip ?? "<none>"}`,
  );

  const yama1 = diagnoseAttachError(
    "error: attach failed: Operation not permitted",
    5678,
    "linux",
    "1",
  );
  assert(
    yama1 !== undefined &&
      yama1!.includes("kernel.yama.ptrace_scope=1") &&
      yama1!.includes("sysctl"),
    `Yama 1 diagnostic: ${yama1 ?? "<none>"}`,
  );

  const yama3 = diagnoseAttachError("ptrace_scope", 5678, "linux", "3");
  assert(
    yama3 !== undefined && yama3!.includes("kernel.yama.ptrace_scope=3"),
    `Yama 3 diagnostic: ${yama3 ?? "<none>"}`,
  );

  const missing = diagnoseAttachError(
    "kill: 999999: No such process",
    999999,
    "darwin",
    undefined,
  );
  assert(
    missing !== undefined && missing!.includes("does not exist"),
    `missing PID diagnostic: ${missing ?? "<none>"}`,
  );

  const pre = preflightAttach(2147483640, undefined);
  assert(
    !pre.ok && pre.error !== undefined,
    "preflightAttach rejects nonexistent PID",
  );
});
