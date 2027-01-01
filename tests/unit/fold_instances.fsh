// Unit and end-to-end tests for identical instance folding, unnamed_addr emission,
// function-identity preservation, and safe linker ICF flag selection.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { foldIdenticalFunctions, hasDebugInfo } from "../../src/fold.fsh";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build, compile } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import {
  icfFlags,
  instrumented,
  type Target,
} from "../../src/target.fsh";
import { removed, same, scratch, text } from "./support.fsh";

function makeTarget(
  triple: string,
  link: string[] = [],
  sanitize?: string,
): Target {
  return {
    triple,
    compile: [],
    link,
    ar: "ar",
    sanitize,
  };
}

function runReleaseProgram(name: string, src: string): string {
  const dir = scratch(`fish-fold-${name}-`);
  const file = join(dir, `${name}.fsh`);
  const out = join(dir, name);
  try {
    writeFileSync(file, src);
  } catch (e) {
    removed(dir);
    assert(false, `can't write ${file}: ${e.message}`);
  }
  let warnings: string[] = [];
  try {
    for (const w of build(cachedSession(), file, out, true))
      warnings.push(formatError(w, file, src, "warning"));
  } catch (e) {
    removed(dir);
    if (e instanceof CompileError) assert(false, formatError(e, file, src));
    else assert(false, e.message);
  }
  if (warnings.length > 0) {
    removed(dir);
    same(warnings.join("\n"), "", `${name} build warnings`);
  }
  const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
  const stdout = text(ran.stdout);
  const stderr = text(ran.stderr);
  const code = ran.status ?? -1;
  removed(dir);
  assert(
    code === 0 && stderr === "",
    `${name} failed (exit ${code}):\nstdout:\n${stdout}\nstderr:\n${stderr}`,
  );
  return stdout;
}

test("foldIdenticalFunctions merges identical generic monomorphizations and transitive callers", () => {
  const ir = [
    'define internal i64 @"fsh.id#111111"(i64 %"x.arg") uwtable {',
    "entry:",
    '  ret i64 %"x.arg"',
    "}",
    'define internal i64 @"fsh.id#222222"(i64 %"y.arg") uwtable {',
    "entry:",
    '  ret i64 %"y.arg"',
    "}",
    'define internal i64 @"fsh.wrap#111111"(i64 %"v.arg") uwtable {',
    "entry:",
    '  %t0 = call i64 @"fsh.id#111111"(i64 %"v.arg")',
    "  ret i64 %t0",
    "}",
    'define internal i64 @"fsh.wrap#222222"(i64 %"v.arg") uwtable {',
    "entry:",
    '  %t0 = call i64 @"fsh.id#222222"(i64 %"v.arg")',
    "  ret i64 %t0",
    "}",
    'define internal void @"fsh.main"() uwtable {',
    "entry:",
    '  %a = call i64 @"fsh.wrap#111111"(i64 1)',
    '  %b = call i64 @"fsh.wrap#222222"(i64 2)',
    "  ret void",
    "}",
  ].join("\n");

  const res = foldIdenticalFunctions(ir);
  same(String(res.folded), "2", "folded count (id + transitive wrap)");
  same(String(res.groups), "2", "equivalence groups");
  assert(
    res.ir.includes('define internal i64 @"fsh.id#111111"(i64 %"x.arg") unnamed_addr uwtable {'),
    "canonical id keeps definition with unnamed_addr",
  );
  assert(
    !res.ir.includes('define internal i64 @"fsh.id#222222"'),
    "duplicate id definition removed",
  );
  assert(
    !res.ir.includes('define internal i64 @"fsh.wrap#222222"'),
    "duplicate wrap definition removed on second pass",
  );
  assert(
    !res.ir.includes('@"fsh.wrap#222222"'),
    "all call sites rewritten to canonical wrap",
  );
});

test("foldIdenticalFunctions does not falsely fold distinct functions", () => {
  const ir = [
    'define internal i64 @"fsh.add1"(i64 %x) uwtable {',
    "entry:",
    "  %r = add i64 %x, 1",
    "  ret i64 %r",
    "}",
    'define internal i64 @"fsh.add2"(i64 %x) uwtable {',
    "entry:",
    "  %r = add i64 %x, 2",
    "  ret i64 %r",
    "}",
    'define internal i32 @"fsh.id32"(i32 %x) uwtable {',
    "entry:",
    "  ret i32 %x",
    "}",
    'define internal i64 @"fsh.id64"(i64 %x) uwtable {',
    "entry:",
    "  ret i64 %x",
    "}",
    'define internal i64 @"fsh.id64_cold"(i64 %x) cold uwtable {',
    "entry:",
    "  ret i64 %x",
    "}",
    'define internal void @"fsh.callA"() uwtable {',
    "entry:",
    '  call void @"fsh.extA"()',
    "  ret void",
    "}",
    'define internal void @"fsh.callB"() uwtable {',
    "entry:",
    '  call void @"fsh.extB"()',
    "  ret void",
    "}",
    'define internal i64 @"fsh.loadA"(ptr %p) uwtable {',
    "entry:",
    '  %g = getelementptr %"<BoxA>", ptr %p, i32 0, i32 0',
    "  %v = load i64, ptr %g",
    "  ret i64 %v",
    "}",
    'define internal i64 @"fsh.loadB"(ptr %p) uwtable {',
    "entry:",
    '  %g = getelementptr %"<BoxB>", ptr %p, i32 0, i32 0',
    "  %v = load i64, ptr %g",
    "  ret i64 %v",
    "}",
  ].join("\n");

  const res = foldIdenticalFunctions(ir);
  same(String(res.folded), "0", "no distinct functions folded");
  same(res.ir, ir, "IR returned unchanged");
});

test("foldIdenticalFunctions folds self-recursive duplicates and respects string literals and pinned symbols", () => {
  const ir = [
    '@.str = private unnamed_addr constant [12 x i8] c"@fsh.rec2\\00\\00\\00"',
    '@llvm.global_ctors = appending global [1 x { i32, ptr, ptr }] [{ i32, ptr, ptr } { i32 65535, ptr @fsh.ctor, ptr null }]',
    "define internal void @fsh.ctor() uwtable {",
    "entry:",
    "  ret void",
    "}",
    "define internal void @fsh.other_empty() uwtable {",
    "entry:",
    "  ret void",
    "}",
    "define internal i64 @fsh.rec1(i64 %n) uwtable {",
    "entry:",
    "  %c = icmp eq i64 %n, 0",
    "  br i1 %c, label %done, label %step",
    "step:",
    "  %m = sub i64 %n, 1",
    "  %r = call i64 @fsh.rec1(i64 %m)",
    "  ret i64 %r",
    "done:",
    "  ret i64 0",
    "}",
    "define internal i64 @fsh.rec2(i64 %k) uwtable {",
    "entry:",
    "  %z = icmp eq i64 %k, 0",
    "  br i1 %z, label %end, label %next",
    "next:",
    "  %p = sub i64 %k, 1",
    "  %q = call i64 @fsh.rec2(i64 %p)",
    "  ret i64 %q",
    "end:",
    "  ret i64 0",
    "}",
    'define internal void @"fsh.main"() uwtable {',
    "entry:",
    "  %a = call i64 @fsh.rec2(i64 5)",
    "  %b = call i64 @fsh.rec20(i64 5)",
    "  ret void",
    "}",
  ].join("\n");

  const res = foldIdenticalFunctions(ir);
  same(String(res.folded), "1", "only rec2 folds into rec1");
  assert(
    res.ir.includes('c"@fsh.rec2\\00\\00\\00"'),
    "string literal containing @fsh.rec2 is preserved verbatim",
  );
  assert(
    res.ir.includes("define internal void @fsh.ctor()"),
    "pinned ctor is never folded",
  );
  assert(
    res.ir.includes("call i64 @fsh.rec1(i64 5)"),
    "call to @fsh.rec2 rewritten to @fsh.rec1",
  );
  assert(
    res.ir.includes("call i64 @fsh.rec20(i64 5)"),
    "prefix-sharing @fsh.rec20 is not corrupted",
  );
});

test("foldIdenticalFunctions skips IR with DWARF debug metadata", () => {
  const ir = [
    'define internal i64 @"fsh.a"(i64 %x) uwtable !dbg !1 {',
    "entry:",
    "  ret i64 %x, !dbg !2",
    "}",
    'define internal i64 @"fsh.b"(i64 %x) uwtable !dbg !3 {',
    "entry:",
    "  ret i64 %x, !dbg !4",
    "}",
    "!0 = distinct !DICompileUnit(language: DW_LANG_C99)",
  ].join("\n");
  assert(hasDebugInfo(ir), "detects DWARF debug info");
  const res = foldIdenticalFunctions(ir);
  same(String(res.folded), "0", "debug IR is not folded");
  same(res.ir, ir, "debug IR unchanged");
});

test("foldIdenticalFunctions preserves inline-asm templates, comments, strings, percent-quoted names, and mixed @foo/@\"foo\" quoting", () => {
  // Distinct inline-asm templates (%0 vs %1 inside quotes) must not fold.
  const asmIr = [
    "define internal i64 @fsh.asm0(i64 %a, i64 %b) uwtable {",
    "entry:",
    '  %r = call i64 asm "mov %0, $0", "=r,r,r"(i64 %a, i64 %b)',
    "  ret i64 %r",
    "}",
    "define internal i64 @fsh.asm1(i64 %a, i64 %b) uwtable {",
    "entry:",
    '  %r = call i64 asm "mov %1, $0", "=r,r,r"(i64 %a, i64 %b)',
    "  ret i64 %r",
    "}",
  ].join("\n");
  const asmRes = foldIdenticalFunctions(asmIr);
  same(String(asmRes.folded), "0", "distinct inline-asm templates must not fold");

  // Mixed @foo / @"foo" rewriting & pinning, plus untouched comments/strings/%"..." names.
  const mixedIr = [
    'source_filename = "@fsh.dup.fn"',
    '!0 = !{!"@fsh.dup.fn"}',
    '@llvm.global_ctors = appending global [1 x { i32, ptr, ptr }] [{ i32, ptr, ptr } { i32 65535, ptr @"fsh.pinned_ctor", ptr null }]',
    "define internal void @fsh.pinned_ctor() uwtable {",
    "entry:",
    "  ret void",
    "}",
    "define internal void @fsh.empty_other() uwtable {",
    "entry:",
    "  ret void",
    "}",
    'define internal i64 @"fsh.canon.fn"(i64 %x) uwtable {',
    "entry:",
    "  ret i64 %x",
    "}",
    "define internal i64 @fsh.dup.fn(i64 %y) uwtable {",
    "entry:",
    "  ret i64 %y",
    "}",
    'define internal i64 @"fsh.main"() uwtable {',
    "entry:",
    '  %"@fsh.dup.fn" = call i64 @"fsh.dup.fn"(i64 1) ; keep @fsh.dup.fn in comment',
    '  %b = call i64 @fsh.dup.fn(i64 %"@fsh.dup.fn")',
    "  ret i64 %b",
    "}",
  ].join("\n");
  const mixedRes = foldIdenticalFunctions(mixedIr);
  same(String(mixedRes.folded), "1", "only fsh.dup.fn folds; quoted-pinned ctor stays unmerged");
  assert(
    mixedRes.ir.includes('source_filename = "@fsh.dup.fn"'),
    "plain quoted source_filename untouched",
  );
  assert(
    mixedRes.ir.includes('!0 = !{!"@fsh.dup.fn"}'),
    "metadata string untouched",
  );
  assert(
    mixedRes.ir.includes("; keep @fsh.dup.fn in comment"),
    "inline comment untouched",
  );
  assert(
    mixedRes.ir.includes('%"@fsh.dup.fn" = call i64 @"fsh.canon.fn"(i64 1)'),
    'quoted @"fsh.dup.fn" call rewritten while %"@fsh.dup.fn" local stays intact',
  );
  assert(
    mixedRes.ir.includes('%b = call i64 @"fsh.canon.fn"(i64 %"@fsh.dup.fn")'),
    "unquoted @fsh.dup.fn call rewritten to canonical symbol",
  );
  assert(
    mixedRes.ir.includes("define internal void @fsh.pinned_ctor()"),
    'pinned ctor matched across @"fsh.pinned_ctor" and @fsh.pinned_ctor',
  );
});

test("icfFlags selects safe ICF only on supported linkers and release builds", () => {
  const linux = makeTarget("x86_64-unknown-linux-gnu");
  const mac = makeTarget("aarch64-apple-darwin");
  const wasm = makeTarget("wasm32-wasip1");
  const win = makeTarget("x86_64-pc-windows-gnu");
  const mcu = makeTarget("thumbv7em-none-eabihf");

  same(
    icfFlags(linux, ["-fuse-ld=lld"], true).join(","),
    "-Wl,--icf=safe",
    "linux + lld release enables --icf=safe",
  );
  same(
    icfFlags(linux, ["-fuse-ld=mold"], true).join(","),
    "-Wl,--icf=safe",
    "linux + mold release enables --icf=safe",
  );
  same(
    icfFlags(linux, [], true).join(","),
    "",
    "linux + GNU ld.bfd omits --icf=safe",
  );
  same(
    icfFlags(mac, [], true).join(","),
    "",
    "macOS + Apple ld omits --icf=safe (deduplicates by default)",
  );
  same(
    icfFlags(mac, ["-fuse-ld=lld"], true).join(","),
    "-Wl,--icf=safe",
    "macOS + ld64.lld release enables --icf=safe",
  );
  same(
    icfFlags(linux, ["-fuse-ld=lld"], false).join(","),
    "",
    "dev build omits --icf=safe",
  );
  same(
    icfFlags(wasm, ["-fuse-ld=lld"], true).join(","),
    "",
    "wasm target omits --icf=safe",
  );
  same(
    icfFlags(win, ["-fuse-ld=lld"], true).join(","),
    "",
    "windows target omits --icf=safe",
  );
  same(
    icfFlags(mcu, ["-fuse-ld=lld"], true).join(","),
    "",
    "bare metal target omits --icf=safe",
  );
  same(
    icfFlags(
      makeTarget("x86_64-unknown-linux-gnu", ["-Wl,--icf=none"]),
      ["-fuse-ld=lld"],
      true,
    ).join(","),
    "",
    "explicit --icf flag in target.link is respected",
  );
});

test("instrumented preserves unnamed_addr on internal functions", () => {
  const ir =
    'define internal i64 @"fsh.id#1"(i64 %x) unnamed_addr uwtable {\nentry:\n  ret i64 %x\n}';
  const out = instrumented(ir, makeTarget("", [], "address"));
  same(
    out,
    'define internal i64 @"fsh.id#1"(i64 %x) unnamed_addr sanitize_address noinline uwtable {\nentry:\n  ret i64 %x\n}',
    "sanitizer attributes placed after unnamed_addr",
  );
});

test("release build folds identical generic instances and preserves EventEmitter function identity", () => {
  const src = `import { EventEmitter } from "std:events";

type Events = { ping: i64 };

function id<T>(x: T): T {
  return x;
}

class Box<T> {
  value: T;
  constructor(v: T) {
    this.value = v;
  }
}

function unbox<T>(b: Box<T>): T {
  return b.value;
}

function identicalA(_x: i64): void {}
function identicalB(_x: i64): void {}

function main(): void {
  const a: i64 = id<i64>(40);
  const b: usize = id<usize>(2 as usize);
  const ba = new Box<i64>(10);
  const bb = new Box<usize>(20 as usize);

  const em = new EventEmitter<Events>();
  em.on("ping", identicalA);
  em.on("ping", identicalB);
  em.off("ping", identicalA);
  const rem = em.listenerCount("ping");
  em.off("ping", identicalB);
  const remAfter = em.listenerCount("ping");

  console.log(
    String(a + (b as i64) + unbox<i64>(ba) + (unbox<usize>(bb) as i64)) +
      "," +
      String(rem) +
      "," +
      String(remAfter),
  );
}
`;

  // Verify IR-level folding on the compiled release IR.
  let rawIr = "";
  try {
    rawIr = compile(cachedSession(), src, "prog.fsh", true);
  } catch (e) {
    if (e instanceof CompileError) assert(false, formatError(e, "prog.fsh", src));
    else assert(false, e.message);
  }
  assert(
    rawIr.includes("unnamed_addr"),
    "release IR marks internal functions with unnamed_addr",
  );
  const folded = foldIdenticalFunctions(rawIr);
  assert(
    folded.folded > 0,
    `expected at least 1 folded identical instance, got ${folded.folded}`,
  );
  // Distinct @fsh.fnid.* globals for identicalA and identicalB must remain distinct.
  const fnidMatches =
    folded.ir.match(
      /@fsh\.fnid\.[0-9a-zA-Z_]+ = internal constant i8 0, align 2/g,
    ) ?? [];
  assert(
    fnidMatches.length >= 2,
    `expected >= 2 distinct @fsh.fnid globals preserved, got ${fnidMatches.length}`,
  );

  // Verify release binary executes identically and preserves function identity.
  const out = runReleaseProgram("e2e", src);
  same(out.trim(), "72,1,0", "release folded binary output and function identity");
});
