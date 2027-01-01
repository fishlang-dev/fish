// Unit and end-to-end tests for golden file-level batching (tests/goldenbatch.fsh).
import { spawnSync } from "std:child_process";
import {
  existsSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import {
  analyzeCaseMain,
  batchBuildKey,
  caseFileName,
  caseLocalName,
  generateBatchDispatcher,
  hasOnlyPureTopLevel,
  isBatchEligible,
  isValidModuleLabel,
  keepBatchBuild,
  keptBatchBinary,
  planFileBatches,
  rewriteCaseModule,
  writeBatchFiles,
  type BatchCase,
} from "../goldenbatch.fsh";
import type { Outcome, Program } from "../harness.fsh";
import { fishcPath } from "./support.fsh";

function makeCase(file: string, name: string, src: string): Program {
  return {
    name: `${file} > ${name}`,
    label: `${name}.fsh`,
    file: `/tmp/${file}/${name}.fsh`,
    src,
    problem: "",
  };
}

function makeSingle(file: string, src: string): Program {
  return {
    name: file,
    label: file,
    file: `/tmp/${file}`,
    src,
    problem: "",
  };
}

const PLAIN_SYNC = `// expect: ok
function main(): void {
  console.log("ok");
}
`;

const PLAIN_ASYNC = `// expect: async-ok
async function main(): Promise<void> {
  await sleep(1);
  console.log("async-ok");
}
`;

const PLAIN_THROWS = `// expect: throws-ok
function main(): void throws IoError {
  console.log("throws-ok");
}
`;

test("isBatchEligible accepts plain output-only cases and rejects special directives", () => {
  assert(
    isBatchEligible(makeCase("feature.fsh", "sync_ok", PLAIN_SYNC)),
    "plain sync case is eligible",
  );
  assert(
    isBatchEligible(makeCase("feature.fsh", "async_ok", PLAIN_ASYNC)),
    "plain async case is eligible",
  );
  assert(
    isBatchEligible(makeCase("feature.fsh", "throws_ok", PLAIN_THROWS)),
    "plain throws case is eligible",
  );
  assert(
    isBatchEligible(
      makeCase(
        "feature.fsh",
        "with_meta",
        `// spec: 1.2\n// os: darwin\n// timeout: 15\n// exit: 0\n${PLAIN_SYNC}`,
      ),
    ),
    "spec, valid os, valid timeout, and exit 0 remain eligible",
  );

  const disallowed: string[] = [
    "// mode: release",
    "// mode: overflow-checks",
    "// mode: abort",
    "// mode: all-errors",
    "// mode: parse",
    "// mode: llvm",
    "// flag: feature_x",
    "// link: m",
    "// error: type mismatch",
    "// errors: 2",
    "// warning: unused",
    "// note: detail",
    "// panic: boom",
    "// fails: bad",
    "// stderr: errline",
    '// stdin: "hello"',
    '// args: "arg1"',
    "// env: FOO=bar",
    "// exit: 1",
    "// allocs: 0",
    "// ir: define",
    "// ir-not: malloc",
    "// os: freebsd",
    "// timeout: 999",
  ];
  for (const dirLine of disallowed) {
    const p = makeCase("feature.fsh", "bad", `${dirLine}\n${PLAIN_SYNC}`);
    assert(!isBatchEligible(p), `directive '${dirLine}' must be ineligible`);
  }

  assert(
    !isBatchEligible(makeSingle("standalone.fsh", PLAIN_SYNC)),
    "standalone single-case file is ineligible",
  );
  assert(
    !isBatchEligible({
      ...makeCase("feature.fsh", "broken", PLAIN_SYNC),
      problem: "bad case",
    }),
    "case with parse problem is ineligible",
  );
  assert(
    !isBatchEligible(
      makeCase(
        "feature.fsh",
        "rel_import",
        `import { x } from "./helper.fsh";\n${PLAIN_SYNC}`,
      ),
    ),
    "case with relative import is ineligible",
  );
  assert(
    !isBatchEligible(
      makeCase(
        "feature.fsh",
        "meta_dir",
        `function main(): void {\n  console.log(import.meta.dir);\n}\n`,
      ),
    ),
    "case using import.meta is ineligible",
  );
  assert(
    !isBatchEligible(
      makeCase(
        "feature.fsh",
        "reads_argv",
        `function main(): void {\n  console.log(process.argv.length);\n}\n`,
      ),
    ),
    "case inspecting process.argv is ineligible",
  );
  assert(
    !isBatchEligible(
      makeCase(
        "feature.fsh",
        "named_argv_import",
        `import { argv } from "node:process";\nfunction main(): void {\n  console.log(argv.length);\n}\n`,
      ),
    ),
    "case importing argv from node:process is ineligible",
  );
  assert(
    !isBatchEligible(
      makeCase(
        "feature.fsh",
        "std_argv_import",
        `import { argv } from "std:process";\nfunction main(): void {\n  console.log(argv.length);\n}\n`,
      ),
    ),
    "case importing argv from std:process is ineligible",
  );
  assert(
    !isBatchEligible(makeCase("feature.fsh", "batch_main", PLAIN_SYNC)),
    "case named batch_main collides with dispatcher and is ineligible",
  );
  assert(
    !isValidModuleLabel("../escape.fsh") &&
      !isValidModuleLabel("sub/a.fsh") &&
      !isValidModuleLabel("batch_main.fsh") &&
      isValidModuleLabel("ok_case-1.fsh"),
    "isValidModuleLabel enforces safe module filenames",
  );
  assert(
    !isBatchEligible(
      makeCase("feature.fsh", "no_main", `console.log("hi");\n`),
    ),
    "case without top-level main is ineligible",
  );
  assert(
    !isBatchEligible(
      makeCase(
        "feature.fsh",
        "recursive_main",
        `function main(): void {\n  if (false) main();\n}\n`,
      ),
    ),
    "case with recursive main() call is ineligible",
  );
  assert(
    !isBatchEligible(
      makeCase(
        "feature.fsh",
        "exit_code_sync",
        `function main(): i32 {\n  return 3;\n}\n`,
      ),
    ),
    "main returning i32 is ineligible",
  );
  assert(
    !isBatchEligible(
      makeCase(
        "feature.fsh",
        "exit_code_async",
        `async function main(): Promise<i32> {\n  return 3;\n}\n`,
      ),
    ),
    "async main returning Promise<i32> is ineligible",
  );
  assert(
    !isBatchEligible(
      makeCase(
        "feature.fsh",
        "main_with_param",
        `function main(x: i64): void {\n  console.log(x);\n}\n`,
      ),
    ),
    "main taking parameters is ineligible",
  );
});

test("hasOnlyPureTopLevel rejects top-level runtime statements, @init, and impure consts", () => {
  const pureSrc = `// expect: 42
import { add32 } from "std:math";
type Pair =
  | { a: i64 }
  | { b: i64 };
interface Named { name: string; }
enum Color { Red, Blue }
const LIMIT: i64 = 42;
function helper(): i64 {
  return add32(LIMIT, 0);
}
function main(): void {
  console.log(helper());
}
`;
  assert(hasOnlyPureTopLevel(pureSrc), "pure top-level declarations pass");

  const impureCases: string[] = [
    `console.log("startup");\nfunction main(): void {}\n`,
    `async function two(): Promise<i64> { return 2; }\nawait two();\nfunction main(): void {}\n`,
    `let counter = 0;\nfunction main(): void { console.log(counter); }\n`,
    `using h = openThing();\nfunction main(): void {}\n`,
    `@init\nfunction setup(): void {}\nfunction main(): void {}\n`,
    `function init(): i64 { return 1; }\nconst val = init();\nfunction main(): void { console.log(val); }\n`,
    `const envVal = process.env.FOO ?? "x";\nfunction main(): void { console.log(envVal); }\n`,
    `const held = { id: 1 };\nfunction main(): void { console.log(held.id); }\n`,
    `function setup(): void {} setup();\nfunction main(): void {}\n`,
  ];
  for (const src of impureCases) {
    assert(
      !hasOnlyPureTopLevel(src),
      `impure top-level code must be rejected:\n${src}`,
    );
    assert(
      !isBatchEligible(makeCase("startup.fsh", "impure", src)),
      `impure case must not be batch-eligible:\n${src}`,
    );
  }
});

test("caseFileName and caseLocalName split multi-case names cleanly", () => {
  const c = makeCase("abort.fsh", "abort_clone", PLAIN_SYNC);
  assert(caseFileName(c) === "abort.fsh", "extracts parent filename");
  assert(caseLocalName(c) === "abort_clone", "extracts local case name");
  const s = makeSingle("arith.fsh", PLAIN_SYNC);
  assert(caseFileName(s) === "", "single file has empty caseFileName");
  assert(caseLocalName(s) === "", "single file has empty caseLocalName");
});

test("planFileBatches partitions by (file, isAsync) and sorts cases deterministically", () => {
  const programs: Program[] = [
    makeCase("alpha.fsh", "c_sync_b", PLAIN_SYNC),
    makeCase("alpha.fsh", "c_async_b", PLAIN_ASYNC),
    makeCase("alpha.fsh", "c_err", `// error: oops\n${PLAIN_SYNC}`),
    makeCase("beta.fsh", "only_sync", PLAIN_SYNC),
    makeCase("beta.fsh", "only_async", PLAIN_ASYNC),
    makeSingle("gamma.fsh", PLAIN_SYNC),
    makeCase("alpha.fsh", "c_sync_a", PLAIN_THROWS),
    makeCase("alpha.fsh", "c_async_a", PLAIN_ASYNC),
  ];
  const plan = planFileBatches(programs);
  assert(
    plan.batches.length === 2,
    "alpha.fsh splits into 1 sync batch and 1 async batch; beta.fsh stays single",
  );
  const syncBatch = plan.batches.find((b) => !b.isAsync)!;
  const asyncBatch = plan.batches.find((b) => b.isAsync)!;
  assert(syncBatch.fileName === "alpha.fsh", "sync batch is for alpha.fsh");
  assert(asyncBatch.fileName === "alpha.fsh", "async batch is for alpha.fsh");
  assert(
    syncBatch.programIndices.length === 2 &&
      syncBatch.programIndices[0]! === 6 &&
      syncBatch.programIndices[1]! === 0,
    "sync batch indices are sorted by case name",
  );
  assert(
    asyncBatch.programIndices.length === 2 &&
      asyncBatch.programIndices[0]! === 7 &&
      asyncBatch.programIndices[1]! === 1,
    "async batch indices are sorted by case name",
  );
  assert(plan.singles.length === 4, "four remaining programs are singles");
  let seen = new Set<usize>();
  for (const b of plan.batches) {
    for (const idx of b.programIndices) seen.add(idx);
  }
  for (const idx of plan.singles) seen.add(idx);
  assert(
    seen.size === programs.length,
    "every program index is accounted for exactly once",
  );

  // Reordering input programs produces the exact same sorted batch order and cache key.
  const orderA: Program[] = [
    makeCase("alpha.fsh", "c_sync_b", PLAIN_SYNC),
    makeCase("alpha.fsh", "c_sync_a", PLAIN_THROWS),
  ];
  const orderB: Program[] = [
    makeCase("alpha.fsh", "c_sync_a", PLAIN_THROWS),
    makeCase("alpha.fsh", "c_sync_b", PLAIN_SYNC),
  ];
  const planA = planFileBatches(orderA);
  const planB = planFileBatches(orderB);
  const noFlags: string[] = [];
  let progsA: Program[] = [];
  for (const idx of planA.batches[0]!.programIndices)
    progsA.push(orderA[idx]!.clone());
  let progsB: Program[] = [];
  for (const idx of planB.batches[0]!.programIndices)
    progsB.push(orderB[idx]!.clone());
  assert(
    batchBuildKey("alpha.fsh", noFlags, progsA) ===
      batchBuildKey("alpha.fsh", noFlags, progsB),
    "batchBuildKey is invariant to input program ordering",
  );

  // writeBatchFiles rejects duplicate module filenames and invalid module labels.
  try {
    const dir = mkdtempSync(join(tmpdir(), "fishc-batch-dup-"));
    assert(
      writeBatchFiles(dir, [
        makeCase("alpha.fsh", "dup", PLAIN_SYNC),
        makeCase("alpha.fsh", "dup", PLAIN_SYNC),
      ]) === undefined,
      "writeBatchFiles rejects duplicate module filenames",
    );
    assert(
      writeBatchFiles(dir, [
        {
          ...makeCase("alpha.fsh", "bad", PLAIN_SYNC),
          label: "batch_main.fsh",
        },
      ]) === undefined,
      "writeBatchFiles rejects batch_main.fsh label",
    );
    rmSync(dir, { recursive: true, force: true });
  } catch (e) {
    assert(false, e.message);
  }
});

test("rewriteCaseModule preserves line numbers and analyzeCaseMain detects async/throws", () => {
  const src = `// expect: hi
function helper(): i64 {
  return 1;
}
async function main(): Promise<void> throws IoError {
  console.log(helper());
}`;
  const info = analyzeCaseMain(src);
  assert(info !== undefined, "finds main");
  assert(info!.lineIndex === 4, "main is on line index 4");
  assert(info!.isAsync, "detects async");
  assert(info!.throwsClause, "detects throws");

  const rewritten = rewriteCaseModule(src, "case_7_main");
  assert(rewritten !== undefined, "rewrite succeeds");
  assert(
    rewritten!.split("\n").length === src.split("\n").length,
    "line count is preserved exactly",
  );
  assert(
    rewritten!.split("\n")[4]! ===
      "export async function case_7_main(): Promise<void> throws IoError {",
    "rewrote only the main declaration prefix on its exact line",
  );
  assert(
    rewriteCaseModule(src, "helper") === undefined,
    "rejects entryName colliding with existing identifier in source",
  );
});

test("generateBatchDispatcher emits sync, async, throws, imports, and unknown-case handling", () => {
  const syncOnly: BatchCase[] = [
    {
      index: 0,
      caseName: "first",
      moduleFile: "first.fsh",
      entryName: "case_0_main",
      isAsync: false,
      throwsClause: false,
    },
  ];
  const syncCode = generateBatchDispatcher(syncOnly);
  assert(
    syncCode.includes('import { case_0_main } from "./first.fsh";'),
    "imports case module by its own filename",
  );
  assert(
    syncCode.includes("function main(): void {"),
    "sync-only batch emits synchronous main",
  );
  assert(
    syncCode.includes('if (id === "0") {') &&
      syncCode.includes("case_0_main();"),
    "dispatches index 0",
  );
  assert(syncCode.includes("process.exit(2);"), "exits 2 on unknown case id");

  const mixed: BatchCase[] = [
    {
      index: 0,
      caseName: "a",
      moduleFile: "a.fsh",
      entryName: "case_0_main",
      isAsync: false,
      throwsClause: false,
    },
    {
      index: 1,
      caseName: "b",
      moduleFile: "b.fsh",
      entryName: "case_1_main",
      isAsync: true,
      throwsClause: true,
    },
  ];
  const mixedCode = generateBatchDispatcher(mixed);
  assert(
    mixedCode.includes("async function main(): Promise<void> {"),
    "mixed batch emits async main",
  );
  assert(
    mixedCode.includes("await case_1_main();") &&
      mixedCode.includes("catch (e)") &&
      mixedCode.includes("process.exit(1);"),
    "async throwing case is awaited inside try/catch",
  );
});

test("batchBuildKey and batch cache round-trip deterministically", () => {
  const p1 = makeCase("f.fsh", "a", PLAIN_SYNC);
  const p2 = makeCase("f.fsh", "b", PLAIN_ASYNC);
  const noFlags: string[] = [];
  const base = batchBuildKey("f.fsh", noFlags, [p1.clone(), p2.clone()]);
  assert(
    batchBuildKey("f.fsh", noFlags, [p1.clone(), p2.clone()]) === base,
    "identical inputs produce identical key",
  );
  assert(
    batchBuildKey("f.fsh", ["--release"], [p1.clone(), p2.clone()]) !== base,
    "flags change key",
  );
  assert(
    batchBuildKey("g.fsh", noFlags, [p1.clone(), p2.clone()]) !== base,
    "filename changes key",
  );
  assert(
    batchBuildKey("f.fsh", noFlags, [p2.clone(), p1.clone()]) !== base,
    "case order changes key",
  );
  const p2Edited = makeCase("f.fsh", "b", PLAIN_ASYNC + "// comment\n");
  assert(
    batchBuildKey("f.fsh", noFlags, [p1.clone(), p2Edited]) !== base,
    "case source edit changes key",
  );

  try {
    const dir = mkdtempSync(join(tmpdir(), "fishc-batch-cache-"));
    const outBin = join(dir, "batch_bin");
    writeFileSync(outBin, "fake-batch-binary");
    const entry = join(dir, base);
    assert(keptBatchBinary(entry, "f.fsh") === undefined, "empty cache misses");
    const okOutcome: Outcome = {
      failed: false,
      printed: "",
      warnings: [],
      notes: [],
      stdout: "",
      stderr: "",
      exitCode: 0,
      signal: "",
      timedOut: false,
    };
    const stored = keepBatchBuild(entry, okOutcome, outBin, "f.fsh");
    assert(stored !== outBin && existsSync(stored), "stores batch binary");
    const hit = keptBatchBinary(entry, "f.fsh");
    assert(hit !== undefined && hit! === stored, "hits stored batch binary");
    assert(
      readFileSync(hit!, "utf8") === "fake-batch-binary",
      "kept binary bytes match",
    );
    rmSync(dir, { recursive: true, force: true });
  } catch (e) {
    assert(false, e.message);
  }
});

test("end-to-end batch binary compiles 3 cases into 1 binary and isolates a panicking case with its own filename", () => {
  try {
    const compiler = fishcPath();
    const dir = mkdtempSync(join(tmpdir(), "fishc-batch-e2e-"));
    const batchDir = join(dir, "batch");
    const batchBin = join(dir, "batch_bin");

    const cases: Program[] = [
      makeCase(
        "sample.fsh",
        "case_sync",
        `// expect: sync:42
function main(): void {
  console.log("sync:42");
}
`,
      ),
      makeCase(
        "sample.fsh",
        "case_async",
        `// expect: async:99
async function main(): Promise<void> {
  await sleep(1);
  console.log("async:99");
}
`,
      ),
      makeCase(
        "sample.fsh",
        "case_panic",
        `// expect: never
function main(): void {
  const x = 1;
  panic("exploded in case_panic");
}
`,
      ),
    ];

    const materialized = writeBatchFiles(batchDir, cases);
    assert(materialized !== undefined, "writeBatchFiles succeeded");
    assert(existsSync(materialized!.mainFile), "batch_main.fsh written");
    assert(
      existsSync(join(batchDir, "case_sync.fsh")),
      "case_sync.fsh written",
    );
    assert(
      existsSync(join(batchDir, "case_async.fsh")),
      "case_async.fsh written",
    );
    assert(
      existsSync(join(batchDir, "case_panic.fsh")),
      "case_panic.fsh written",
    );

    const decoder = new TextDecoder();
    const built = spawnSync(
      compiler,
      ["build", "batch_main.fsh", "-o", batchBin],
      { cwd: batchDir },
    );
    assert(
      (built.status ?? -1) === 0,
      `batch build failed: ${decoder.decode(built.stderr)}`,
    );

    let env: { [name: string]: string } = {};
    for (const [k, v] of Object.entries(process.env)) env[k] = v;
    env["FISH_LEAKS"] = "1";

    // Case 0: sync case passes with no leaks.
    const r0 = spawnSync(batchBin, ["0"], { env: env.clone() });
    assert(
      (r0.status ?? -1) === 0,
      `case 0 failed: ${decoder.decode(r0.stderr)}`,
    );
    assert(decoder.decode(r0.stdout) === "sync:42\n", "case 0 stdout matches");
    assert(
      !decoder.decode(r0.stderr).includes("fish: leaked"),
      "case 0 has no leaks",
    );

    // Case 2: panicking case exits 101 with its own filename and exact line number (line 4).
    const r2 = spawnSync(batchBin, ["2"], { env: env.clone() });
    const err2 = decoder.decode(r2.stderr);
    assert(
      (r2.status ?? -1) === 101,
      `case 2 expected exit 101, got ${r2.status ?? -1}`,
    );
    assert(
      err2.includes("case_panic.fsh:4:"),
      `panic location should cite case_panic.fsh:4:, got:\n${err2}`,
    );
    assert(
      err2.includes("exploded in case_panic"),
      `panic message should match, got:\n${err2}`,
    );

    // Case 1: async case still passes independently after case 2 panicked.
    const r1 = spawnSync(batchBin, ["1"], { env: env.clone() });
    assert(
      (r1.status ?? -1) === 0,
      `case 1 failed: ${decoder.decode(r1.stderr)}`,
    );
    assert(decoder.decode(r1.stdout) === "async:99\n", "case 1 stdout matches");
    assert(
      !decoder.decode(r1.stderr).includes("fish: leaked"),
      "case 1 has no leaks",
    );

    // Unknown case index exits 2 with a diagnostic.
    const rBad = spawnSync(batchBin, ["99"], { env: env.clone() });
    assert((rBad.status ?? -1) === 2, "unknown case exits 2");
    assert(
      decoder.decode(rBad.stderr).includes("unknown batch case: 99"),
      "unknown case prints diagnostic",
    );

    rmSync(dir, { recursive: true, force: true });
  } catch (e) {
    assert(false, e.message);
  }
});
