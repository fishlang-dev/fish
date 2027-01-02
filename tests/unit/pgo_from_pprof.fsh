// Unit and end-to-end tests for `--pgo-from <pprof>` (production pprof CPU samples feeding
// LLVM SamplePGO via `-fprofile-sample-use`).
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { gzipSync } from "std:zlib";
import {
  buildSampleProfile,
  decodePprof,
  formatSampleCoverage,
  rewriteIrForSamplePgo,
  withSampleProfileAttr,
  type ProfiledFunction,
} from "../../src/sample_pprof.fsh";
import { fishc, removed, scratch, text } from "./support.fsh";

// Minimal protobuf encoder helpers for building valid and malformed pprof fixtures in memory.
function encodeVarint(out: Mut<u8[]>, value: i64): void {
  let v = value;
  while (true) {
    const b = (v & 0x7f) as u8;
    v = v >> 7;
    if (v === 0) {
      out.push(b);
      return;
    }
    out.push((b | 0x80) as u8);
  }
}

function pushTag(out: Mut<u8[]>, fieldNum: i64, wireType: i64): void {
  encodeVarint(out, (fieldNum << 3) | wireType);
}

function pushVarintField(out: Mut<u8[]>, fieldNum: i64, value: i64): void {
  pushTag(out, fieldNum, 0);
  encodeVarint(out, value);
}

function pushBytesField(out: Mut<u8[]>, fieldNum: i64, data: Ref<u8[]>): void {
  pushTag(out, fieldNum, 2);
  encodeVarint(out, data.length as i64);
  for (const b of data) out.push(b);
}

function utf8Bytes(s: string): u8[] {
  const enc = new TextEncoder().encode(s);
  let out: u8[] = [];
  for (let i: usize = 0; i < enc.length; i++) out.push(enc[i]!);
  return out;
}

type FixtureSample = {
  fnName: string;
  filename: string;
  line: i64;
  weight: i64;
};

function makePprofBytes(
  sampleTypeName: string,
  entries: Ref<FixtureSample[]>,
): u8[] {
  let strings: string[] = [""];
  const intern = (s: string): i64 => {
    const idx = strings.indexOf(s);
    if (idx >= 0) return idx;
    strings.push(s);
    return (strings.length - 1) as i64;
  };

  let out: u8[] = [];

  // Field 1: ValueType { type: 1, unit: 2 }
  let vt: u8[] = [];
  pushVarintField(vt, 1, intern(sampleTypeName));
  pushVarintField(vt, 2, intern("count"));
  pushBytesField(out, 1, vt);

  // Deduplicate functions by name+file.
  let fnIds = new Map<string, i64>();
  let nextFnId: i64 = 1;
  let nextLocId: i64 = 1;

  for (const entry of entries) {
    const fnKey = `${entry.fnName}\0${entry.filename}`;
    let fnId = fnIds.get(fnKey);
    if (fnId === undefined) {
      fnId = nextFnId;
      nextFnId++;
      fnIds.set(fnKey, fnId);
      let fnMsg: u8[] = [];
      pushVarintField(fnMsg, 1, fnId);
      pushVarintField(fnMsg, 2, intern(entry.fnName));
      pushVarintField(fnMsg, 4, intern(entry.filename));
      pushBytesField(out, 5, fnMsg);
    }

    const locId = nextLocId;
    nextLocId++;
    let lineMsg: u8[] = [];
    pushVarintField(lineMsg, 1, fnId);
    if (entry.line > 0) pushVarintField(lineMsg, 2, entry.line);

    let locMsg: u8[] = [];
    pushVarintField(locMsg, 1, locId);
    pushBytesField(locMsg, 4, lineMsg);
    pushBytesField(out, 4, locMsg);

    let sampleMsg: u8[] = [];
    pushVarintField(sampleMsg, 1, locId);
    pushVarintField(sampleMsg, 2, entry.weight);
    pushBytesField(out, 2, sampleMsg);
  }

  // Field 6: string_table
  for (const s of strings) pushBytesField(out, 6, utf8Bytes(s));
  return out;
}

test("decodePprof decodes raw and gzipped pprof and converts line-level and function-level samples", () => {
  const raw = makePprofBytes("samples", [
    { fnName: "fsh.score", filename: "main.fsh", line: 2, weight: 9000 },
    { fnName: "fsh.score", filename: "main.fsh", line: 3, weight: 100 },
    { fnName: "main", filename: "main.fsh", line: 0, weight: 500 },
    { fnName: "stale_removed_fn", filename: "old.fsh", line: 10, weight: 400 },
  ]);

  let gz: u8[] = [];
  try {
    gz = gzipSync(raw.clone());
  } catch (e) {
    assert(false, `gzipSync failed: ${e.message}`);
  }

  try {
    const decRaw = decodePprof(raw);
    const decGz = decodePprof(gz);
    assert(decRaw.sampleType === "samples", `sampleType: ${decRaw.sampleType}`);
    assert(decRaw.totalWeight === 10000, `raw total: ${decRaw.totalWeight}`);
    assert(decGz.totalWeight === 10000, `gz total: ${decGz.totalWeight}`);
    assert(
      decRaw.samples.length === 4 && decGz.samples.length === 4,
      "expected 4 decoded samples",
    );

    const funcs: ProfiledFunction[] = [
      {
        rawSymbol: "fsh.score",
        canonicalSymbol: "fsh_score",
        fishName: "score",
        file: "main.fsh",
        startLine: 1,
      },
      {
        rawSymbol: "fsh.main",
        canonicalSymbol: "fsh_main",
        fishName: "main",
        file: "main.fsh",
        startLine: 6,
      },
    ];

    const res = buildSampleProfile(decGz, funcs);
    assert(res.matchedFunctions === 2, `matchedFunctions=${res.matchedFunctions}`);
    assert(res.totalFunctions === 2, `totalFunctions=${res.totalFunctions}`);
    assert(res.matchedSamples === 9600, `matchedSamples=${res.matchedSamples}`);
    assert(res.totalSamples === 10000, `totalSamples=${res.totalSamples}`);
    assert(
      res.unmatchedNames.length === 1 &&
        res.unmatchedNames[0] === "stale_removed_fn",
      `unexpected unmatched: ${res.unmatchedNames.join(",")}`,
    );

    // Relative line offsets: line 2 - startLine 1 = 1 (hot 9000), line 3 - startLine 1 = 2 (cold 100).
    // Function-level fallback (line 0) for main -> offset 0 (500).
    assert(
      res.profileText.includes("fsh_score:9100:9100\n 1: 9000\n 2: 100\n"),
      `unexpected fsh_score record:\n${res.profileText}`,
    );
    assert(
      res.profileText.includes("fsh_main:500:500\n 0: 500\n"),
      `unexpected fsh_main record:\n${res.profileText}`,
    );

    const msg = formatSampleCoverage(res, "prod.pprof");
    assert(
      msg.includes("warning:") &&
        msg.includes("9600/10000") &&
        msg.includes("1 unmatched"),
      `unexpected coverage message: ${msg}`,
    );
  } catch (e) {
    assert(false, `decodePprof/buildSampleProfile failed: ${e.message}`);
  }
});

test("decodePprof rejects empty, malformed protobuf, and corrupt gzip inputs", () => {
  const cases: [string, u8[]][] = [
    ["empty", []],
    ["invalid wire type", [0x0f as u8]],
    ["truncated varint", [0x08 as u8, 0x80 as u8]],
    ["corrupt gzip", [0x1f as u8, 0x8b as u8, 0x00 as u8, 0x01 as u8]],
    ["plain text", utf8Bytes("not a pprof file")],
  ];
  for (const [label, data] of cases) {
    let threw = false;
    try {
      decodePprof(data);
    } catch (_e) {
      threw = true;
    }
    assert(threw, `expected decodePprof to reject ${label}`);
  }
});

test("withSampleProfileAttr + rewriteIrForSamplePgo feeds clang -fprofile-sample-use", () => {
  const dir = scratch("fish-spgo-ir-");
  try {
    const rawHeader = `define i64 @"fsh.score"(i64 %n) unnamed_addr uwtable !dbg !5 {`;
    const attrHeader = withSampleProfileAttr(rawHeader);
    assert(
      attrHeader ===
        `define i64 @"fsh.score"(i64 %n) unnamed_addr "use-sample-profile" uwtable !dbg !5 {`,
      `unexpected attrHeader: ${attrHeader}`,
    );
    assert(
      withSampleProfileAttr(attrHeader) === attrHeader,
      "withSampleProfileAttr must be idempotent",
    );

    const lined = [
      attrHeader,
      `entry:`,
      `  %rem = srem i64 %n, 3, !dbg !6`,
      `  %cmp = icmp eq i64 %rem, 0, !dbg !6`,
      `  br i1 %cmp, label %then, label %else, !dbg !6`,
      `then:`,
      `  %mul = mul i64 %n, 2, !dbg !7`,
      `  ret i64 %mul, !dbg !7`,
      `else:`,
      `  %add = add i64 %n, 1, !dbg !8`,
      `  ret i64 %add, !dbg !8`,
      `}`,
      ``,
      `define i32 @main() {`,
      `entry:`,
      `  %r = call i64 @"fsh.score"(i64 9)`,
      `  %c = trunc i64 %r to i32`,
      `  ret i32 %c`,
      `}`,
      ``,
      `!llvm.dbg.cu = !{!0}`,
      `!llvm.module.flags = !{!1, !2}`,
      `!0 = distinct !DICompileUnit(language: DW_LANG_C, file: !4, producer: "fishc", isOptimized: true, runtimeVersion: 0, emissionKind: LineTablesOnly)`,
      `!1 = !{i32 7, !"Dwarf Version", i32 4}`,
      `!2 = !{i32 2, !"Debug Info Version", i32 3}`,
      `!3 = !DISubroutineType(types: !{})`,
      `!4 = !DIFile(filename: "main.fsh", directory: ".")`,
      `!5 = distinct !DISubprogram(name: "score", scope: !4, file: !4, line: 1, type: !3, scopeLine: 1, spFlags: DISPFlagDefinition | DISPFlagOptimized, unit: !0)`,
      `!6 = !DILocation(line: 2, column: 3, scope: !5)`,
      `!7 = !DILocation(line: 3, column: 5, scope: !5)`,
      `!8 = !DILocation(line: 5, column: 3, scope: !5)`,
    ].join("\n");

    const rewritten = rewriteIrForSamplePgo(lined);
    assert(
      rewritten.ir.includes('define i64 @"fsh_score"'),
      "expected dot-free define symbol fsh_score",
    );
    assert(
      rewritten.ir.includes('call i64 @"fsh_score"'),
      "expected dot-free call site fsh_score",
    );
    assert(
      !rewritten.ir.includes('@"fsh.score"'),
      "no dotted @\"fsh.score\" should remain in rewritten IR",
    );

    const pprofBytes = makePprofBytes("cpu", [
      { fnName: "fsh.score", filename: "main.fsh", line: 2, weight: 100000 },
      { fnName: "fsh.score", filename: "main.fsh", line: 3, weight: 99000 },
      { fnName: "fsh.score", filename: "main.fsh", line: 5, weight: 1000 },
    ]);
    const decoded = decodePprof(pprofBytes);
    const sampleRes = buildSampleProfile(decoded, rewritten.functions);
    assert(sampleRes.matchedSamples === 200000, "all samples should match");

    const profPath = join(dir, "sample.prof");
    const llPath = join(dir, "prog.ll");
    const optLlPath = join(dir, "opt.ll");
    const binPath = join(dir, "prog");
    writeFileSync(profPath, sampleRes.profileText);
    writeFileSync(llPath, rewritten.ir);

    // Verify clang accepts the generated IR and sample profile cleanly.
    const optRun = spawnSync("clang", [
      "-O2",
      "-S",
      "-emit-llvm",
      `-fprofile-sample-use=${profPath}`,
      "-Wno-backend-plugin",
      "-x",
      "ir",
      llPath,
      "-o",
      optLlPath,
    ]);
    assert(
      optRun.status === 0,
      `clang -fprofile-sample-use failed: ${text(optRun.stderr)}`,
    );

    // Compile to a native binary and verify execution produces the expected exit code (9 * 2 = 18).
    const binRun = spawnSync("clang", [
      "-O2",
      `-fprofile-sample-use=${profPath}`,
      "-Wno-backend-plugin",
      "-x",
      "ir",
      llPath,
      "-o",
      binPath,
    ]);
    assert(
      binRun.status === 0,
      `clang native build failed: ${text(binRun.stderr)}`,
    );
    const execRun = spawnSync(binPath, [], { cwd: dir });
    assert(
      execRun.status === 18,
      `expected exit 18 from native binary, got ${execRun.status ?? -1}`,
    );
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  } finally {
    removed(dir);
  }
});

test("canonicalizeSymbol sanitizes colons/generic punctuation and avoids runtime symbol collisions in clang", () => {
  const dir = scratch("fish-spgo-colon-");
  try {
    const genericHeader = withSampleProfileAttr(
      `define i64 @"fsh.box<{ a: i64 }>:1"(i64 %n) unnamed_addr uwtable !dbg !5 {`,
    );
    const clashHeader = withSampleProfileAttr(
      `define i64 @"fsh.rt.foo"(i64 %n) unnamed_addr uwtable !dbg !8 {`,
    );
    const ir = [
      `declare void @fsh_rt_foo()`,
      genericHeader,
      `entry:`,
      `  %cmp = icmp eq i64 %n, 0, !dbg !6`,
      `  br i1 %cmp, label %then, label %else, !dbg !6`,
      `then:`,
      `  ret i64 42, !dbg !7`,
      `else:`,
      `  %r = add i64 %n, 1, !dbg !7`,
      `  ret i64 %r, !dbg !7`,
      `}`,
      clashHeader,
      `entry:`,
      `  ret i64 %n, !dbg !9`,
      `}`,
      `define i32 @main() {`,
      `entry:`,
      `  %a = call i64 @"fsh.box<{ a: i64 }>:1"(i64 5)`,
      `  %b = call i64 @"fsh.rt.foo"(i64 %a)`,
      `  %c = trunc i64 %b to i32`,
      `  ret i32 %c`,
      `}`,
      `!llvm.dbg.cu = !{!0}`,
      `!llvm.module.flags = !{!1, !2}`,
      `!0 = distinct !DICompileUnit(language: DW_LANG_C, file: !4, producer: "fishc", isOptimized: true, runtimeVersion: 0, emissionKind: LineTablesOnly)`,
      `!1 = !{i32 7, !"Dwarf Version", i32 4}`,
      `!2 = !{i32 2, !"Debug Info Version", i32 3}`,
      `!3 = !DISubroutineType(types: !{})`,
      `!4 = !DIFile(filename: "generic.fsh", directory: ".")`,
      `!5 = distinct !DISubprogram(name: "box<{ a: i64 }>:1", scope: !4, file: !4, line: 1, type: !3, scopeLine: 1, spFlags: DISPFlagDefinition | DISPFlagOptimized, unit: !0)`,
      `!6 = !DILocation(line: 2, column: 3, scope: !5)`,
      `!7 = !DILocation(line: 3, column: 3, scope: !5)`,
      `!8 = distinct !DISubprogram(name: "rt.foo", scope: !4, file: !4, line: 10, type: !3, scopeLine: 10, spFlags: DISPFlagDefinition | DISPFlagOptimized, unit: !0)`,
      `!9 = !DILocation(line: 11, column: 3, scope: !8)`,
    ].join("\n");

    const rewritten = rewriteIrForSamplePgo(ir);
    const genericFn = rewritten.functions.find((f) =>
      f.rawSymbol.includes("box<"),
    );
    assert(genericFn !== undefined, "expected generic function metadata");
    assert(
      /^[A-Za-z0-9_]+$/.test(genericFn!.canonicalSymbol),
      `canonical symbol must be identifier-safe, got: ${genericFn!.canonicalSymbol}`,
    );
    const clashFn = rewritten.functions.find(
      (f) => f.rawSymbol === "fsh.rt.foo",
    );
    assert(clashFn !== undefined, "expected fsh.rt.foo metadata");
    assert(
      clashFn!.canonicalSymbol !== "fsh_rt_foo",
      `fsh.rt.foo must not collide with existing @fsh_rt_foo, got: ${clashFn!.canonicalSymbol}`,
    );

    const pprofBytes = makePprofBytes("samples", [
      {
        fnName: "fsh.box<{ a: i64 }>:1",
        filename: "generic.fsh",
        line: 2,
        weight: 8000,
      },
      {
        fnName: "fsh.box<{ a: i64 }>:1",
        filename: "generic.fsh",
        line: 3,
        weight: 2000,
      },
      { fnName: "rt.foo", filename: "generic.fsh", line: 11, weight: 500 },
    ]);
    const sampleRes = buildSampleProfile(
      decodePprof(pprofBytes),
      rewritten.functions,
    );
    assert(
      sampleRes.matchedSamples === 10500,
      `expected all 10500 samples matched, got ${sampleRes.matchedSamples}`,
    );

    const profPath = join(dir, "generic.prof");
    const llPath = join(dir, "generic.ll");
    const binPath = join(dir, "generic");
    writeFileSync(profPath, sampleRes.profileText);
    writeFileSync(llPath, rewritten.ir);

    const clangRun = spawnSync("clang", [
      "-O2",
      `-fprofile-sample-use=${profPath}`,
      "-Wno-backend-plugin",
      "-x",
      "ir",
      llPath,
      "-o",
      binPath,
    ]);
    assert(
      clangRun.status === 0,
      `clang failed on sanitized generic/colon profile: ${text(clangRun.stderr)}`,
    );
    const execRun = spawnSync(binPath, [], { cwd: dir });
    assert(
      execRun.status === 6,
      `expected exit 6 from binary, got ${execRun.status ?? -1}`,
    );
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  } finally {
    removed(dir);
  }
});

test(
  "CLI --pgo-from end-to-end emits profiled IR, builds a working binary, and rejects invalid flags",
  () => {
    const dir = scratch("fish-pgo-from-cli-");
    try {
      const help = fishc(dir, ["help", "build"]);
      if (!help.out.includes("--pgo-from")) return;

      const prog = `function score(n: i64): i64 {
  if (n % 3 === 0) {
    return n * 2;
  }
  return n + 1;
}

function main() {
  let total = 0;
  for (let i = 0; i < 10000; i++) total += score(i);
  console.log(total);
}
`;
      const mainFile = join(dir, "main.fsh");
      const pprofFile = join(dir, "prod.pprof");
      const badFile = join(dir, "bad.pprof");
      writeFileSync(mainFile, prog);
      const pprofBytes = makePprofBytes("samples", [
        { fnName: "score", filename: "main.fsh", line: 2, weight: 50000 },
        { fnName: "score", filename: "main.fsh", line: 3, weight: 45000 },
        { fnName: "score", filename: "main.fsh", line: 5, weight: 5000 },
      ]);
      writeFileSync(pprofFile, gzipSync(pprofBytes));
      writeFileSync(badFile, "not a pprof");

      // Invalid flag combinations must be rejected cleanly.
      const noRelease = fishc(dir, ["build", "main.fsh", "--pgo-from", "prod.pprof"]);
      assert(
        noRelease.code === 2 &&
          noRelease.err.includes("'--pgo-from' optimizes a release build"),
        `expected --release error, got code=${noRelease.code}: ${noRelease.err}`,
      );

      const withPgo = fishc(dir, [
        "build",
        "main.fsh",
        "--release",
        "--pgo-from",
        "prod.pprof",
        "--pgo",
        "other.profraw",
      ]);
      assert(
        withPgo.code === 2 && withPgo.err.includes("'--pgo-from'"),
        `expected conflict error, got code=${withPgo.code}: ${withPgo.err}`,
      );

      const badPprof = fishc(dir, [
        "build",
        "main.fsh",
        "--release",
        "--pgo-from",
        "bad.pprof",
      ]);
      assert(
        badPprof.code === 2 && badPprof.err.includes("invalid pprof profile"),
        `expected malformed pprof error, got code=${badPprof.code}: ${badPprof.err}`,
      );

      // --emit-llvm must emit LineTablesOnly + use-sample-profile + dot-free fsh_score.
      const emitted = fishc(dir, [
        "build",
        "main.fsh",
        "--release",
        "--pgo-from",
        "prod.pprof",
        "--emit-llvm",
      ]);
      assert(
        emitted.code === 0,
        `--emit-llvm failed (${emitted.code}): ${emitted.err}`,
      );
      assert(
        emitted.out.includes("emissionKind: LineTablesOnly"),
        "emitted IR missing LineTablesOnly",
      );
      assert(
        emitted.out.includes('"use-sample-profile"'),
        "emitted IR missing use-sample-profile",
      );
      assert(
        emitted.out.includes('@"fsh_score"'),
        "emitted IR missing dot-free fsh_score symbol",
      );
      assert(
        emitted.err.includes("matched 100000/100000 samples (100%"),
        `expected coverage report on stderr, got: ${emitted.err}`,
      );

      // Native release build with --pgo-from must match plain --release output.
      const plainBuild = fishc(dir, [
        "build",
        "main.fsh",
        "--release",
        "-o",
        "plain",
      ]);
      assert(plainBuild.code === 0, `plain build failed: ${plainBuild.err}`);

      const spgoBuild = fishc(dir, [
        "build",
        "main.fsh",
        "--release",
        "--pgo-from",
        "prod.pprof",
        "-o",
        "spgo",
      ]);
      assert(spgoBuild.code === 0, `spgo build failed: ${spgoBuild.err}`);

      const plainOut = spawnSync(join(dir, "plain"), [], { cwd: dir });
      const spgoOut = spawnSync(join(dir, "spgo"), [], { cwd: dir });
      assert(
        plainOut.status === 0 &&
          spgoOut.status === 0 &&
          text(plainOut.stdout) === text(spgoOut.stdout),
        "sample-PGO binary output differed from plain release binary",
      );
    } catch (e) {
      assert(false, `CLI test error: ${e.message}`);
    } finally {
      removed(dir);
    }
  },
  { timeout: 300_000 },
);
