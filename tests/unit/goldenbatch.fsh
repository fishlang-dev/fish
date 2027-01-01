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
  isBatchEligible,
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
});

test("caseFileName and caseLocalName split multi-case names cleanly", () => {
  const c = makeCase("abort.fsh", "abort_clone", PLAIN_SYNC);
  assert(caseFileName(c) === "abort.fsh", "extracts parent filename");
  assert(caseLocalName(c) === "abort_clone", "extracts local case name");
  const s = makeSingle("arith.fsh", PLAIN_SYNC);
  assert(caseFileName(s) === "", "single file has empty caseFileName");
  assert(caseLocalName(s) === "", "single file has empty caseLocalName");
});

test("planFileBatches groups 2+ eligible cases per file and leaves others as singles", () => {
  const programs: Program[] = [
    makeCase("alpha.fsh", "c1", PLAIN_SYNC),
    makeCase("alpha.fsh", "c2", PLAIN_ASYNC),
    makeCase("alpha.fsh", "c_err", `// error: oops\n${PLAIN_SYNC}`),
    makeCase("beta.fsh", "only_one", PLAIN_SYNC),
    makeSingle("gamma.fsh", PLAIN_SYNC),
    makeCase("alpha.fsh", "c3", PLAIN_THROWS),
  ];
  const plan = planFileBatches(programs);
  assert(plan.batches.length === 1, "only alpha.fsh has 2+ eligible cases");
  assert(plan.batches[0]!.fileName === "alpha.fsh", "batch is for alpha.fsh");
  assert(
    plan.batches[0]!.programIndices.length === 3 &&
      plan.batches[0]!.programIndices[0]! === 0 &&
      plan.batches[0]!.programIndices[1]! === 1 &&
      plan.batches[0]!.programIndices[2]! === 5,
    "batch contains indices 0, 1, 5 in order",
  );
  assert(plan.singles.length === 3, "three remaining programs are singles");
  let seen = new Set<usize>();
  for (const b of plan.batches) {
    for (const idx of b.programIndices) seen.add(idx);
  }
  for (const idx of plan.singles) seen.add(idx);
  assert(
    seen.size === programs.length,
    "every program index is accounted for exactly once",
  );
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
