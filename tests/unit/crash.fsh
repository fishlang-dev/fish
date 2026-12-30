// `fishc crash`: crash report parsing, build-ID matching (Mach-O UUID and ELF GNU build ID),
// split debug info (.dSYM / .debug) discovery, `.fshnames` lookup, symbolizer parsing, and
// end-to-end symbolication of a real Fish binary built with `-g`.
import { spawnSync } from "std:child_process";
import { existsSync, mkdirSync, readdirSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import {
  buildIdsFromBytes,
  buildIdsMatch,
  findNamesTable,
  fishSymbolName,
  formatCrashJson,
  formatCrashText,
  isValidBuildId,
  locateSymbols,
  normalizeBuildId,
  parseAtosLine,
  parseCrashReport,
  parseGnuSymbolizerOutput,
  parseHexU64,
  readBuildIds,
  relativeAddress,
  reportBinaryStem,
  resolveAddresses,
  symbolicateCrash,
} from "../../src/crash.fsh";
import { helperName, namesFrom, namesText } from "../../src/demangle.fsh";
import { fishc, removed, same, scratch, text } from "./support.fsh";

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

// Builds a minimal 64-bit little-endian Mach-O buffer containing a single LC_UUID load command.
function syntheticMachO(uuid: Ref<u8[]>): Uint8Array {
  let buf = new Uint8Array(64);
  writeU32LE(buf, 0, 0xfeedfacf); // MH_MAGIC_64
  writeU32LE(buf, 16, 1); // ncmds = 1
  writeU32LE(buf, 20, 24); // sizeofcmds = 24
  writeU32LE(buf, 32, 0x1b); // LC_UUID
  writeU32LE(buf, 36, 24); // cmdsize = 24
  for (let i: usize = 0; i < 16 && i < uuid.length; i++) buf[40 + i] = uuid[i];
  return buf;
}

// Builds a minimal 64-bit little-endian ELF buffer with a GNU build-id note in either an SHT_NOTE
// section (like `.debug`) or a PT_NOTE program header (like a stripped executable).
function syntheticElf(
  buildIdBytes: Ref<u8[]>,
  viaSection: boolean,
): Uint8Array {
  let buf = new Uint8Array(256);
  buf[0] = 0x7f;
  buf[1] = 0x45; // 'E'
  buf[2] = 0x4c; // 'L'
  buf[3] = 0x46; // 'F'
  buf[4] = 2; // ELFCLASS64
  buf[5] = 1; // ELFDATA2LSB

  const noteOff: usize = 128;
  const noteSize: usize = 16 + buildIdBytes.length;
  writeU32LE(buf, noteOff, 4); // namesz
  writeU32LE(buf, noteOff + 4, buildIdBytes.length as i64); // descsz
  writeU32LE(buf, noteOff + 8, 3); // NT_GNU_BUILD_ID
  buf[noteOff + 12] = 71; // 'G'
  buf[noteOff + 13] = 78; // 'N'
  buf[noteOff + 14] = 85; // 'U'
  buf[noteOff + 15] = 0;
  for (let i: usize = 0; i < buildIdBytes.length; i++)
    buf[noteOff + 16 + i] = buildIdBytes[i];

  if (viaSection) {
    const shOff: usize = 64;
    writeU64LE(buf, 40, shOff as i64); // e_shoff
    writeU16LE(buf, 58, 64); // e_shentsize
    writeU16LE(buf, 60, 1); // e_shnum
    writeU32LE(buf, shOff + 4, 7); // SHT_NOTE
    writeU64LE(buf, shOff + 24, noteOff as i64); // sh_offset
    writeU64LE(buf, shOff + 32, noteSize as i64); // sh_size
  } else {
    const phOff: usize = 64;
    writeU64LE(buf, 32, phOff as i64); // e_phoff
    writeU16LE(buf, 54, 56); // e_phentsize
    writeU16LE(buf, 56, 1); // e_phnum
    writeU32LE(buf, phOff, 4); // PT_NOTE
    writeU64LE(buf, phOff + 8, noteOff as i64); // p_offset
    writeU64LE(buf, phOff + 32, noteSize as i64); // p_filesz
  }
  return buf;
}

function sampleNames(): Map<string, string> {
  try {
    return namesFrom(
      namesText([
        ["fsh.first#nnl9lf", "first<string>"],
        ["fsh.helper#xk90uj", 'helper<"hi">'],
        ["fsh.drop.13syk5vj9doth", helperName("drop Box<string>")],
      ]),
    );
  } catch (e) {
    assert(false, (e as { message: string }).message);
    return new Map<string, string>();
  }
}

test("parseCrashReport parses runtime headers, multiline messages, and backtrace addresses", () => {
  const raw = [
    "fish crash report",
    "fishc: 0.1.5",
    "build id: 058EF42C-63B0-3F62-ABFE-0E8DB3CA7486",
    "load address: 0x104180000",
    "message:",
    "panicked at boom.fsh:3:13:",
    "index out of bounds: the len is 2 but the index is 5",
    "backtrace:",
    "  0x104181f8c",
    "  0x104188348",
    "  0x1041d1d34",
    "",
  ].join("\n");
  try {
    const r = parseCrashReport(raw);
    same(r.fishc ?? "", "0.1.5", "fishc version");
    same(r.buildId ?? "", "058EF42C-63B0-3F62-ABFE-0E8DB3CA7486", "build id");
    same(r.loadAddress ?? "", "0x104180000", "load address");
    same(
      r.message,
      "panicked at boom.fsh:3:13:\nindex out of bounds: the len is 2 but the index is 5",
      "multiline message",
    );
    assert(r.addresses.length === 3, "three frames");
    same(r.addresses[0]!, "0x104181f8c", "frame 0");
    same(r.addresses[2]!, "0x1041d1d34", "frame 2");
  } catch (e) {
    assert(false, (e as { message: string }).message);
  }
});

test("parseCrashReport handles build id none, optional binary/signal headers, and rejects invalid text", () => {
  const raw =
    "fish crash report\r\nfishc: 0.1.5\r\nbuild id: none\r\nbinary: /app/server\r\nsignal: SIGSEGV\r\nload address: 0x555555554000\r\nmessage:\r\nsegmentation fault\r\nbacktrace:\r\n  #0 0x555555558120\r\n";
  try {
    const r = parseCrashReport(raw);
    assert(r.buildId === undefined, "build id 'none' should be undefined");
    same(r.binary ?? "", "/app/server", "binary path");
    same(r.signal ?? "", "SIGSEGV", "signal");
    assert(r.addresses.length === 1, "one frame");
    same(r.addresses[0]!, "0x555555558120", "extracted hex");
  } catch (e) {
    assert(false, (e as { message: string }).message);
  }

  let failed = "";
  try {
    parseCrashReport("not a crash report\n");
  } catch (e) {
    failed = (e as { message: string }).message;
  }
  assert(failed.includes("fish crash report"), `got: ${failed}`);
});

test("fishSymbolName resolves .fshnames entries and falls back to plain Fish demangling", () => {
  const names = sampleNames();
  same(
    fishSymbolName("fsh.first#nnl9lf", names),
    "first<string>",
    "exact table",
  );
  same(
    fishSymbolName("_fsh.drop.13syk5vj9doth", names),
    "drop<Box<string>>",
    "Mach-O underscore prefix",
  );
  same(
    fishSymbolName("fsh.first#zzzzzz", names),
    "first",
    "demangle fallback without table entry",
  );
  same(
    fishSymbolName("_fsh.C.#secret", names),
    "C.#secret",
    "private field preserved",
  );
  same(
    fishSymbolName("fsh_rt_panic", names),
    "fsh_rt_panic",
    "runtime C symbol preserved",
  );
});

test("parseAtosLine and parseGnuSymbolizerOutput parse frames and map Fish symbols", () => {
  const names = sampleNames();
  const f0 = parseAtosLine(
    "fsh.helper#xk90uj (in boom) (boom.fsh:3)",
    "0x1041d1d34",
    0,
    names,
  );
  assert(f0.resolved, "atos loc resolved");
  same(f0.name ?? "", 'helper<"hi">', "atos Fish name");
  same(f0.file ?? "", "boom.fsh", "atos file");
  assert(f0.line === 3, "atos line");

  const f1 = parseAtosLine(
    "fsh_rt_panic (in boom) + 1876",
    "0x104181f8c",
    1,
    names,
  );
  assert(f1.resolved, "atos offset resolved");
  same(f1.name ?? "", "fsh_rt_panic", "atos runtime name");
  same(f1.offset ?? "", "+1876", "atos offset");

  const f2 = parseAtosLine("0x0000000180001234", "0x180001234", 2, names);
  assert(!f2.resolved, "atos unresolved");

  const gnu = parseGnuSymbolizerOutput(
    [
      "fsh.first#nnl9lf",
      "/src/app.fsh:42 (discriminator 1)",
      "??",
      "??:0",
      "fsh_rt_panic",
      "/rt/process.c:250",
    ].join("\n"),
    ["0x555555558100", "0x7ffff7a00000", "0x555555556200"],
    names,
  );
  assert(gnu.length === 3, "three gnu frames");
  same(gnu[0]!.name ?? "", "first<string>", "gnu Fish name");
  same(gnu[0]!.file ?? "", "/src/app.fsh", "gnu file");
  assert(gnu[0]!.line === 42, "gnu line");
  assert(!gnu[1]!.resolved, "gnu unresolved frame");
  same(gnu[2]!.name ?? "", "fsh_rt_panic", "gnu runtime name");
  assert(gnu[2]!.line === 250, "gnu runtime line");
});

test("relativeAddress and parseHexU64 handle PIE slides and non-PIE bases", () => {
  assert(parseHexU64("0x104180000") === (0x104180000 as u64), "parse hex");
  same(
    relativeAddress("0x555555558120", "0x555555554000"),
    "0x4120",
    "PIE subtraction",
  );
  same(relativeAddress("0x401234", "0x0"), "0x401234", "non-PIE zero base");
  same(
    relativeAddress("0x1000", "0x555555554000"),
    "0x1000",
    "address below base kept",
  );
  // 64-bit addresses > 2^53 (high-bit / kernel-space or large PIE addresses)
  const hiAddr = parseHexU64("0xffffffff80102030");
  assert(hiAddr !== undefined, "parse high 64-bit address");
  same(
    relativeAddress("0xffffffff80102030", "0xffffffff80100000"),
    "0x2030",
    "64-bit subtraction > 2^53",
  );
});

test("security: rejects path-traversal buildId, flag-injecting addresses/loadAddress, and gives --symbols precedence over report.binary", () => {
  // 1. Path traversal in buildId must be rejected by isValidBuildId and skipped in findNamesTable
  assert(!isValidBuildId("../../etc/passwd"), "traversal buildId rejected");
  assert(!isValidBuildId("ab/cd"), "slash in buildId rejected");
  assert(
    isValidBuildId("058EF42C-63B0-3F62-ABFE-0E8DB3CA7486"),
    "valid UUID accepted",
  );
  assert(isValidBuildId("deadbeef0123456789ab"), "valid GNU build ID accepted");

  const root = scratch("fish-crash-sec-");
  try {
    const symDir = join(root, "symbols");
    mkdirSync(symDir, { recursive: true });
    // Put a `.fshnames` file outside `symbols/` that `../escaped` would reach if unvalidated
    writeFileSync(
      join(root, "escaped.fshnames"),
      namesText([["fsh.x#111111", "x"]]),
    );
    const leaked = findNamesTable(
      undefined,
      join(symDir, "none"),
      symDir,
      "../escaped",
      undefined,
    );
    assert(
      leaked === undefined,
      `expected traversal buildId not to escape symbolsDir, got: ${leaked ?? ""}`,
    );

    // 2. Non-hex / flag-injecting loadAddress rejected by parseCrashReport and resolveAddresses
    let badLoadErr = "";
    try {
      parseCrashReport(
        "fish crash report\nload address: --evil-flag\nmessage:\nboom\nbacktrace:\n  0x1000\n",
      );
    } catch (e) {
      badLoadErr = (e as { message: string }).message;
    }
    assert(
      badLoadErr.includes("invalid load address"),
      `expected invalid load address error, got: ${badLoadErr}`,
    );

    let badAddrErr = "";
    try {
      resolveAddresses(
        join(root, "dummy"),
        "0x1000",
        ["-p", "1234"],
        new Map<string, string>(),
      );
    } catch (e) {
      badAddrErr = (e as { message: string }).message;
    }
    assert(
      badAddrErr.includes("invalid backtrace address"),
      `expected invalid backtrace address error, got: ${badAddrErr}`,
    );

    let badResolveLoadErr = "";
    try {
      resolveAddresses(
        join(root, "dummy"),
        "-o",
        ["0x1000"],
        new Map<string, string>(),
      );
    } catch (e) {
      badResolveLoadErr = (e as { message: string }).message;
    }
    assert(
      badResolveLoadErr.includes("invalid load address"),
      `expected invalid load address error from resolveAddresses, got: ${badResolveLoadErr}`,
    );

    // 3. Explicit --symbols must take precedence over untrusted `binary:` in crash report
    const uuid: u8[] = [
      0x12, 0x34, 0x56, 0x78, 0x9a, 0xbc, 0xde, 0xf0, 0x11, 0x22, 0x33, 0x44,
      0x55, 0x66, 0x77, 0x88,
    ];
    const reportBin = join(root, "untrusted-bin");
    writeFileSync(reportBin, syntheticMachO(uuid));
    const trustedDwarfDir = join(
      symDir,
      "app.dSYM",
      "Contents",
      "Resources",
      "DWARF",
    );
    mkdirSync(trustedDwarfDir, { recursive: true });
    const trustedDwarf = join(trustedDwarfDir, "app");
    writeFileSync(trustedDwarf, syntheticMachO(uuid));

    const craftedReport = parseCrashReport(
      `fish crash report\nbuild id: 12345678-9ABC-DEF0-1122-334455667788\nbinary: ${reportBin}\nload address: 0x100000000\nmessage:\nboom\nbacktrace:\n  0x100001000\n`,
    );
    const located = locateSymbols(
      craftedReport,
      join(root, "app-1-1.crash"),
      undefined,
      symDir,
    );
    same(
      located.debugPath,
      trustedDwarf,
      "--symbols must override untrusted report.binary",
    );
  } catch (e) {
    assert(false, (e as { message: string }).message);
  }
  removed(root);
});

test("buildIdsFromBytes extracts Mach-O UUID and ELF GNU build IDs (SHT_NOTE and PT_NOTE)", () => {
  const uuidBytes: u8[] = [
    0x05, 0x8e, 0xf4, 0x2c, 0x63, 0xb0, 0x3f, 0x62, 0xab, 0xfe, 0x0e, 0x8d,
    0xb3, 0xca, 0x74, 0x86,
  ];
  const machoIds = buildIdsFromBytes(syntheticMachO(uuidBytes));
  assert(machoIds.length === 1, "one Mach-O UUID");
  same(
    machoIds[0]!,
    "058EF42C-63B0-3F62-ABFE-0E8DB3CA7486",
    "Mach-O UUID formatting",
  );
  assert(
    buildIdsMatch(machoIds[0]!, "058ef42c63b03f62abfe0e8db3ca7486"),
    "normalized UUID match",
  );
  same(normalizeBuildId("058EF42C-63B0"), "058ef42c63b0", "normalizeBuildId");

  const elfIdBytes: u8[] = [
    0xde, 0xad, 0xbe, 0xef, 0x01, 0x23, 0x45, 0x67, 0x89, 0xab,
  ];
  const elfSecIds = buildIdsFromBytes(syntheticElf(elfIdBytes, true));
  assert(elfSecIds.length === 1, "one ELF SHT_NOTE build id");
  same(elfSecIds[0]!, "deadbeef0123456789ab", "ELF SHT_NOTE build id");

  const elfSegIds = buildIdsFromBytes(syntheticElf(elfIdBytes, false));
  assert(elfSegIds.length === 1, "one ELF PT_NOTE build id");
  same(elfSegIds[0]!, "deadbeef0123456789ab", "ELF PT_NOTE build id");
});

test("locateSymbols discovers .dSYM, .build-id/.debug, and .fshnames, and rejects mismatched build IDs", () => {
  const root = scratch("fish-crash-locate-");
  try {
    // 1. Mach-O .dSYM bundle inside a symbols directory
    const symDir = join(root, "symbols");
    const dsymDwarfDir = join(
      symDir,
      "app.dSYM",
      "Contents",
      "Resources",
      "DWARF",
    );
    mkdirSync(dsymDwarfDir, { recursive: true });
    const uuid: u8[] = [
      0xaa, 0xbb, 0xcc, 0xdd, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88,
      0x99, 0x00, 0xab, 0xcd,
    ];
    const dwarfPath = join(dsymDwarfDir, "app");
    writeFileSync(dwarfPath, syntheticMachO(uuid));
    const namesPath = join(symDir, "app.fshnames");
    writeFileSync(namesPath, namesText([["fsh.go#111111", "go<i64>"]]));

    const macReport = parseCrashReport(
      "fish crash report\nfishc: 0.1.5\nbuild id: AABBCCDD-1122-3344-5566-77889900ABCD\nload address: 0x100000000\nmessage:\nboom\nbacktrace:\n  0x100001000\n",
    );
    const macSources = locateSymbols(
      macReport,
      join(root, "app-999-1.crash"),
      undefined,
      symDir,
    );
    same(macSources.debugPath, dwarfPath, "discovered .dSYM DWARF file");
    same(macSources.namesPath ?? "", namesPath, "discovered .fshnames");

    // 2. ELF .build-id/<xx>/<rest>.debug inside a symbols directory
    const elfSymDir = join(root, "elf-symbols");
    const buildIdDir = join(elfSymDir, ".build-id", "de");
    mkdirSync(buildIdDir, { recursive: true });
    const elfId: u8[] = [0xde, 0xad, 0xbe, 0xef, 0x12, 0x34];
    const elfDebugPath = join(buildIdDir, "adbeef1234.debug");
    writeFileSync(elfDebugPath, syntheticElf(elfId, true));

    const elfReport = parseCrashReport(
      "fish crash report\nfishc: 0.1.5\nbuild id: deadbeef1234\nload address: 0x555555554000\nmessage:\nboom\nbacktrace:\n  0x555555558000\n",
    );
    const elfSources = locateSymbols(
      elfReport,
      join(root, "svc-42-1.crash"),
      undefined,
      elfSymDir,
    );
    same(
      elfSources.debugPath,
      elfDebugPath,
      "discovered .build-id .debug file",
    );

    // 3. Explicit --binary with mismatched build ID must fail
    const wrongBin = join(root, "wrong");
    const wrongUuid: u8[] = [
      0x11, 0x11, 0x11, 0x11, 0x22, 0x22, 0x33, 0x33, 0x44, 0x44, 0x55, 0x55,
      0x66, 0x66, 0x77, 0x77,
    ];
    writeFileSync(wrongBin, syntheticMachO(wrongUuid));
    let mismatchErr = "";
    try {
      locateSymbols(macReport, undefined, wrongBin, undefined);
    } catch (e) {
      mismatchErr = (e as { message: string }).message;
    }
    assert(
      mismatchErr.includes("build id mismatch"),
      `expected build id mismatch, got: ${mismatchErr}`,
    );

    same(
      reportBinaryStem("/tmp/my-app-12345-1.crash") ?? "",
      "my-app",
      "reportBinaryStem",
    );
  } catch (e) {
    assert(false, (e as { message: string }).message);
  }
  removed(root);
});

test("formatCrashText and formatCrashJson render readable text and valid structured JSON", () => {
  const report = {
    fishc: "0.1.5" as string | undefined,
    buildId: "058EF42C-63B0-3F62-ABFE-0E8DB3CA7486" as string | undefined,
    loadAddress: "0x104180000" as string | undefined,
    binary: "/tmp/boom" as string | undefined,
    debugInfo: "/tmp/boom.dSYM/Contents/Resources/DWARF/boom",
    namesTable: "/tmp/boom.fshnames" as string | undefined,
    signal: undefined as string | undefined,
    message: "panicked at boom.fsh:3:13:\nindex out of bounds",
    frames: [
      {
        index: 0 as i64,
        address: "0x1041d1d34",
        symbol: "fsh.helper#xk90uj" as string | undefined,
        name: 'helper<"hi">' as string | undefined,
        file: "boom.fsh" as string | undefined,
        line: 3 as i64 | undefined,
        offset: undefined as string | undefined,
        resolved: true,
      },
    ],
  };
  const txt = formatCrashText(report);
  assert(txt.includes('helper<"hi"> at boom.fsh:3'), `text:\n${txt}`);
  assert(txt.includes("build id: 058EF42C-63B0-3F62-ABFE-0E8DB3CA7486"), txt);

  const json = formatCrashJson(report);
  assert(json.includes('"name": "helper<\\"hi\\">"'), `json:\n${json}`);
  assert(json.includes('"file": "boom.fsh"'), `json:\n${json}`);
  assert(json.includes('"line": 3'), `json:\n${json}`);
});

test(
  "end-to-end: symbolicateCrash resolves a real release -g binary's crash report via split debug info and .fshnames",
  () => {
    const root = scratch("fish-crash-e2e-");
    const srcPath = join(root, "boom.fsh");
    const binPath = join(root, "boom");
    const crashDir = join(root, "crashes");
    try {
      mkdirSync(crashDir, { recursive: true });
      writeFileSync(
        srcPath,
        `function helper<T>(x: T): T {
  const xs: i64[] = [1, 2];
  const n = xs[5];
  console.log(n);
  return x;
}

function main() {
  console.log(helper("hi"));
}
`,
      );
    } catch (e) {
      assert(false, (e as { message: string }).message);
    }

    const build = fishc(root, [
      "build",
      srcPath,
      "--release",
      "-g",
      "-o",
      binPath,
    ]);
    assert(
      build.code === 0,
      `build failed (${build.code}):\n${build.out}\n${build.err}`,
    );
    assert(
      existsSync(`${binPath}.fshnames`),
      "expected .fshnames beside binary",
    );

    const run = spawnSync(
      "env",
      ["FISH_CRASH_REPORTS=1", `FISH_CRASH_DIR=${crashDir}`, binPath],
      {
        cwd: root,
      },
    );
    assert((run.status ?? 0) !== 0, "expected binary to panic");

    let crashPath = "";
    try {
      const files = readdirSync(crashDir);
      const found = files.find((f) => f.endsWith(".crash"));
      assert(
        found !== undefined,
        `no .crash file in ${crashDir}: ${JSON.stringify(files)}; stderr: ${text(run.stderr)}`,
      );
      crashPath = join(crashDir, found!);
    } catch (e) {
      assert(false, (e as { message: string }).message);
    }

    const binIds = readBuildIds(binPath);
    assert(binIds.length > 0, "expected binary to have a build ID");

    // 1. Discover via --symbols <dir> (using split .dSYM / .debug and .fshnames)
    try {
      const sym = symbolicateCrash(crashPath, undefined, root);
      assert(
        sym.buildId !== undefined && buildIdsMatch(sym.buildId!, binIds[0]!),
        `build id mismatch: ${sym.buildId ?? "none"} vs ${binIds[0]!}`,
      );
      assert(
        sym.namesTable !== undefined && sym.namesTable!.endsWith(".fshnames"),
        `expected .fshnames, got ${sym.namesTable ?? "none"}`,
      );
      if (process.platform === "darwin")
        assert(
          sym.debugInfo.includes(".dSYM"),
          `expected .dSYM debug info on macOS, got ${sym.debugInfo}`,
        );
      else
        assert(
          sym.debugInfo.endsWith(".debug"),
          `expected .debug split info on Linux, got ${sym.debugInfo}`,
        );

      const helperFrame = sym.frames.find(
        (f) =>
          f.name !== undefined &&
          f.name!.includes('helper<"hi">') &&
          f.file !== undefined &&
          f.file!.endsWith("boom.fsh") &&
          f.line === 3,
      );
      assert(
        helperFrame !== undefined,
        `expected helper<"hi"> at boom.fsh:3 in:\n${formatCrashText(sym)}`,
      );

      // 2. Also verify explicit --binary <path>
      const viaBin = symbolicateCrash(crashPath, binPath, undefined);
      assert(
        viaBin.frames.some(
          (f) => f.name !== undefined && f.name!.includes('helper<"hi">'),
        ),
        `expected helper<"hi"> via --binary:\n${formatCrashText(viaBin)}`,
      );
    } catch (e) {
      assert(false, (e as { message: string }).message);
    }

    removed(root);
  },
  { timeout: 120_000 },
);
