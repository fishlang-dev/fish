// Unit tests for `--fn-reach` function-entry reachability instrumentation and
// `tests/goldencov.fsh` coverage-map recording and diff-based golden program selection.
import { spawnSync } from "std:child_process";
import { existsSync } from "std:fs";
import { join } from "std:path";
import { built } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { hostTriple, resolveTarget } from "../../src/target.fsh";
import {
  fnReachEntryStore,
  fnReachLabel,
  fnReachModuleIr,
} from "../../src/fnreach.fsh";
import {
  buildCoverageMap,
  extractFunctionSpans,
  loadCoverageMap,
  parseUnifiedDiff,
  saveCoverageMap,
  selectAffectedPrograms,
  type ChangedFile,
  type ProgramCoverageRecord,
} from "../goldencov.fsh";
import { environment } from "../harness.fsh";
import { read, removed, same, scratch, write } from "./support.fsh";

test("fnReachLabel normalizes src paths and fnReachModuleIr emits valid table globals", () => {
  same(
    fnReachLabel("/Users/dev/fish/src/codegen.fsh", "emitFunction"),
    "src/codegen.fsh:emitFunction",
    "normalizes absolute repo src path",
  );
  same(
    fnReachLabel("./src/regex.fsh", "compileRegex"),
    "src/regex.fsh:compileRegex",
    "strips leading ./",
  );
  same(
    fnReachLabel("main.fsh", "fnA"),
    "main.fsh:fnA",
    "keeps standalone file path",
  );
  same(
    fnReachEntryStore(7),
    '  store i8 1, ptr getelementptr (i8, ptr @"fsh.fnreach.hits", i64 7), align 1',
    "entry store instruction",
  );

  const ir = fnReachModuleIr(["src/a.fsh:fnA", "src/b.fsh:fnB"]);
  const globalsText = ir.globals.join("\n");
  assert(
    globalsText.includes('@"fsh.fnreach.hits" = global [2 x i8] zeroinitializer'),
    "emits hits table global",
  );
  assert(
    globalsText.includes('@"fsh.fnreach.count" = constant i64 2'),
    "emits count constant",
  );
  assert(
    globalsText.includes('@"fsh.fnreach.names" = constant'),
    "emits packed names table",
  );
  const fnText = ir.functions.join("\n");
  assert(fnText.includes('define void @"fsh.fnreach.reset"()'), "emits reset");
  assert(fnText.includes('define ptr @"fsh.fnreach.take"()'), "emits take");
  assert(
    fnText.includes('define void @"fsh.fnreach.atexit"()'),
    "emits atexit dump",
  );
  assert(
    fnText.includes('define void @"fsh.fnreach.register"()'),
    "emits register",
  );
});

test("fn-reach instruments multi-file split build, dumps via FISH_FN_REACH_OUT, and resets between requests", () => {
  const dir = scratch("fishc-fnreach-");
  try {
    write(
      join(dir, "helper.fsh"),
      [
        "export function helperA(x: i64): i64 {",
        "  return x + 10;",
        "}",
        "export function helperB(x: i64): i64 {",
        "  return x + 20;",
        "}",
        "",
      ].join("\n"),
    );
    const mainFile = join(dir, "main.fsh");
    write(
      mainFile,
      [
        'import { helperA, helperB } from "./helper.fsh";',
        "",
        "function __fish_fnreach_reset(): void {}",
        'function __fish_fnreach_take(): string { return ""; }',
        "function __fish_fnreach_enabled(): boolean { return false; }",
        "",
        "function fnA(v: i64): i64 {",
        "  return helperA(v);",
        "}",
        "function fnB(v: i64): i64 {",
        "  return helperB(v);",
        "}",
        "function fnNever(v: i64): i64 {",
        "  return v * 3;",
        "}",
        "",
        "function main(): void {",
        '  const mode = process.argv.length > 2 ? process.argv[2]! : "single";',
        '  if (mode === "single") {',
        "    console.log(fnA(5));",
        "    return;",
        "  }",
        '  if (mode === "multi") {',
        '    console.log(`enabled=${__fish_fnreach_enabled()}`);',
        "    __fish_fnreach_reset();",
        "    const r1 = fnA(1);",
        "    const hit1 = __fish_fnreach_take();",
        "    __fish_fnreach_reset();",
        "    const r2 = fnB(2);",
        "    const hit2 = __fish_fnreach_take();",
        '    console.log(`r1=${r1} r2=${r2}`);',
        '    console.log("REQ1_START");',
        "    console.log(hit1.trim());",
        '    console.log("REQ1_END");',
        '    console.log("REQ2_START");',
        "    console.log(hit2.trim());",
        '    console.log("REQ2_END");',
        "    return;",
        "  }",
        "  console.log(fnNever(1));",
        "}",
        "",
      ].join("\n"),
    );

    const outBin = join(dir, "app");
    let looked: string[] = [];
    const target = resolveTarget(hostTriple(), undefined);
    try {
      built(
        cachedSession(),
        mainFile,
        outBin,
        false,
        "unwind",
        [],
        target,
        false,
        false,
        looked,
        false,
        false,
        undefined,
        true,
      );
    } catch (e) {
      assert(
        false,
        `built(--fn-reach) failed: ${(e as { message: string }).message}`,
      );
    }
    assert(existsSync(outBin), "instrumented binary should be built");

    // 1. Verify FISH_FN_REACH_OUT atexit dump records exact reached functions.
    const reachOut = join(dir, "reach.txt");
    let env1 = environment("NO_COLOR");
    env1["FISH_FN_REACH_OUT"] = reachOut;
    const run1 = spawnSync(outBin, ["single"], {
      cwd: dir,
      env: env1,
      timeout: 15000,
    });
    assert((run1.status ?? -1) === 0, "single mode exit code");
    same(
      new TextDecoder().decode(run1.stdout).trim(),
      "15",
      "single mode output",
    );
    assert(existsSync(reachOut), "FISH_FN_REACH_OUT file should be written");
    const dumped = read(reachOut);
    assert(dumped.includes(":main"), `expected main in dump, got:\n${dumped}`);
    assert(dumped.includes(":fnA"), `expected fnA in dump, got:\n${dumped}`);
    assert(
      dumped.includes(":helperA"),
      `expected helperA in dump, got:\n${dumped}`,
    );
    assert(
      !dumped.includes(":fnB"),
      `fnB was not called and must not appear:\n${dumped}`,
    );
    assert(
      !dumped.includes(":helperB"),
      `helperB was not called and must not appear:\n${dumped}`,
    );
    assert(
      !dumped.includes(":fnNever"),
      `fnNever was not called and must not appear:\n${dumped}`,
    );

    // 2. Verify in-process take + reset isolates sequential requests cleanly.
    const run2 = spawnSync(outBin, ["multi"], {
      cwd: dir,
      env: environment("NO_COLOR"),
      timeout: 15000,
    });
    assert((run2.status ?? -1) === 0, "multi mode exit code");
    const stdout2 = new TextDecoder().decode(run2.stdout);
    assert(
      stdout2.includes("enabled=true"),
      `expected enabled=true, got:\n${stdout2}`,
    );
    assert(
      stdout2.includes("r1=11 r2=22"),
      `expected r1=11 r2=22, got:\n${stdout2}`,
    );
    const req1Start = stdout2.indexOf("REQ1_START\n") + 11;
    const req1End = stdout2.indexOf("\nREQ1_END");
    const req1Body = stdout2.slice(req1Start, req1End);
    const req2Start = stdout2.indexOf("REQ2_START\n") + 11;
    const req2End = stdout2.indexOf("\nREQ2_END");
    const req2Body = stdout2.slice(req2Start, req2End);

    assert(req1Body.includes(":fnA"), `req1 must record fnA:\n${req1Body}`);
    assert(
      req1Body.includes(":helperA"),
      `req1 must record helperA:\n${req1Body}`,
    );
    assert(
      !req1Body.includes(":fnB"),
      `req1 must not record fnB:\n${req1Body}`,
    );
    assert(
      !req1Body.includes(":main"),
      `req1 must not record main after reset:\n${req1Body}`,
    );

    assert(req2Body.includes(":fnB"), `req2 must record fnB:\n${req2Body}`);
    assert(
      req2Body.includes(":helperB"),
      `req2 must record helperB:\n${req2Body}`,
    );
    assert(
      !req2Body.includes(":fnA"),
      `req2 must not leak fnA after reset:\n${req2Body}`,
    );
    assert(
      !req2Body.includes(":helperA"),
      `req2 must not leak helperA after reset:\n${req2Body}`,
    );
  } finally {
    removed(dir);
  }
});

test("goldencov builds, saves, loads maps and selects only programs covering changed functions", () => {
  const dir = scratch("fishc-goldencov-");
  try {
    const records: ProgramCoverageRecord[] = [
      {
        program: "progA.fsh",
        reached: [
          "src/alpha.fsh:fnA",
          "src/shared.fsh:common",
          "src/parser.fsh:Parser.parseExpr",
        ],
      },
      {
        program: "progB.fsh",
        reached: ["src/alpha.fsh:fnB", "src/shared.fsh:common"],
      },
      {
        program: "progC.fsh",
        reached: ["src/shared.fsh:common"],
      },
    ];
    const builtMap = buildCoverageMap(records);
    const mapPath = join(dir, "cov", "golden-coverage.json");
    try {
      saveCoverageMap(mapPath, builtMap);
    } catch (e) {
      assert(
        false,
        `saveCoverageMap failed: ${(e as { message: string }).message}`,
      );
    }
    const loaded = loadCoverageMap(mapPath);
    assert(loaded !== undefined, "saved coverage map should load back");
    same(loaded!.programs.join(","), "progA.fsh,progB.fsh,progC.fsh", "programs sorted");

    const alphaSrc = [
      "const TOP_LEVEL = 1;",
      "",
      "export function fnA(x: i64): i64 {",
      '  const s = "{ not a brace }";',
      "  return x + TOP_LEVEL;",
      "}",
      "",
      "export function fnB(x: i64): i64 {",
      "  /* block comment { */",
      "  return x * 2;",
      "}",
      "",
      "export function fnUnmapped(): i64 {",
      "  return 99;",
      "}",
      "",
    ].join("\n");

    const parserSrc = [
      "export class Parser {",
      "  pos: i64;",
      "  constructor() {",
      "    this.pos = 0;",
      "  }",
      "  parseExpr(): i64 {",
      "    return this.pos + 1;",
      "  }",
      "}",
      "",
    ].join("\n");

    const alphaSpans = extractFunctionSpans(alphaSrc);
    assert((alphaSpans.length as i64) === 3, "three functions in alpha.fsh");
    same(alphaSpans[0]!.name, "fnA", "first fn name");
    assert(alphaSpans[0]!.startLine === 3, "fnA start");
    assert(alphaSpans[0]!.endLine === 6, "fnA end");
    same(alphaSpans[1]!.name, "fnB", "second fn name");
    assert(alphaSpans[1]!.startLine === 8, "fnB start");
    assert(alphaSpans[1]!.endLine === 11, "fnB end");

    const parserSpans = extractFunctionSpans(parserSrc);
    assert((parserSpans.length as i64) === 2, "two methods in Parser");
    same(parserSpans[1]!.name, "Parser.parseExpr", "method qualified name");

    let sources = new Map<string, string>();
    sources.set("src/alpha.fsh", alphaSrc);
    sources.set("src/parser.fsh", parserSrc);
    const allProgs = ["progA.fsh", "progB.fsh", "progC.fsh"];

    // 1. Editing fnA selects ONLY progA, not progB or progC.
    const diffFnA = [
      "diff --git a/src/alpha.fsh b/src/alpha.fsh",
      "--- a/src/alpha.fsh",
      "+++ b/src/alpha.fsh",
      "@@ -5,1 +5,1 @@",
      "-  return x + 1;",
      "+  return x + TOP_LEVEL;",
    ].join("\n");
    const changedA = parseUnifiedDiff(diffFnA);
    const selA = selectAffectedPrograms(loaded!, changedA, sources, allProgs);
    assert(!selA.fallbackAll, `editing fnA should not fallback: ${selA.reason}`);
    same(selA.selected.join(","), "progA.fsh", "editing fnA selects only progA");
    same(
      selA.changedFunctions.join(","),
      "src/alpha.fsh:fnA",
      "changedFunctions lists fnA",
    );

    // 2. Editing fnB selects ONLY progB.
    const changedB: ChangedFile[] = [
      { path: "src/alpha.fsh", deleted: false, lines: [10] },
    ];
    const selB = selectAffectedPrograms(loaded!, changedB, sources, allProgs);
    assert(!selB.fallbackAll, "editing fnB should not fallback");
    same(selB.selected.join(","), "progB.fsh", "editing fnB selects only progB");

    // 3. Editing class method Parser.parseExpr selects ONLY progA.
    const changedMethod: ChangedFile[] = [
      { path: "src/parser.fsh", deleted: false, lines: [7] },
    ];
    const selMethod = selectAffectedPrograms(
      loaded!,
      changedMethod,
      sources,
      allProgs,
    );
    assert(!selMethod.fallbackAll, "editing Parser.parseExpr should not fallback");
    same(
      selMethod.selected.join(","),
      "progA.fsh",
      "editing Parser.parseExpr selects only progA",
    );

    // 4. Editing top-level constant (outside function bodies) falls back conservatively.
    const changedTop: ChangedFile[] = [
      { path: "src/alpha.fsh", deleted: false, lines: [1] },
    ];
    const selTop = selectAffectedPrograms(
      loaded!,
      changedTop,
      sources,
      allProgs,
    );
    assert(selTop.fallbackAll, "top-level edit must fallback to all programs");
    assert((selTop.selected.length as i64) === 3, "fallback selects all programs");

    // 5. Editing an unmapped compiler file falls back conservatively.
    const changedUnmappedFile: ChangedFile[] = [
      { path: "src/brand_new.fsh", deleted: false, lines: [4] },
    ];
    const selUnmappedFile = selectAffectedPrograms(
      loaded!,
      changedUnmappedFile,
      sources,
      allProgs,
    );
    assert(
      selUnmappedFile.fallbackAll,
      "unmapped compiler file must fallback to all programs",
    );

    // 6. Editing an unmapped function in a mapped file falls back conservatively.
    const changedUnmappedFn: ChangedFile[] = [
      { path: "src/alpha.fsh", deleted: false, lines: [14] },
    ];
    const selUnmappedFn = selectAffectedPrograms(
      loaded!,
      changedUnmappedFn,
      sources,
      allProgs,
    );
    assert(
      selUnmappedFn.fallbackAll,
      "unmapped function must fallback to all programs",
    );

    // 7. Editing src/runtime/* falls back conservatively.
    const changedRuntime: ChangedFile[] = [
      { path: "src/runtime/str.c", deleted: false, lines: [10] },
    ];
    const selRuntime = selectAffectedPrograms(
      loaded!,
      changedRuntime,
      sources,
      allProgs,
    );
    assert(
      selRuntime.fallbackAll,
      "src/runtime/ edit must fallback to all programs",
    );

    // 8. Editing only a golden test file selects that program without fallback.
    const changedGolden: ChangedFile[] = [
      { path: "tests/programs/progC.fsh", deleted: false, lines: [2] },
    ];
    const selGolden = selectAffectedPrograms(
      loaded!,
      changedGolden,
      sources,
      allProgs,
    );
    assert(!selGolden.fallbackAll, "golden test edit should not fallback");
    same(
      selGolden.selected.join(","),
      "progC.fsh",
      "golden test edit selects only progC",
    );

    // 9. Editing docs only selects nothing without fallback.
    const changedDocs: ChangedFile[] = [
      { path: "docs/guide.md", deleted: false, lines: [5] },
    ];
    const selDocs = selectAffectedPrograms(
      loaded!,
      changedDocs,
      sources,
      allProgs,
    );
    assert(!selDocs.fallbackAll, "docs edit should not fallback");
    assert((selDocs.selected.length as i64) === 0, "docs edit selects 0 programs");
  } finally {
    removed(dir);
  }
});
