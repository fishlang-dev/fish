// `fishc fuzz`: top-level `fuzz()` blocks stripped from normal builds, compiled with libFuzzer,
// and run to find panics and uncaught errors with reproducing inputs.
import { spawnSync } from "std:child_process";
import {
  chmodSync,
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  writeFileSync,
} from "std:fs";
import { join } from "std:path";
import { findFuzzerClang } from "../../src/target.fsh";
import {
  checkAllInvariants,
  checkErrorContract,
  checkIrDeterminismInvariant,
  checkPrintParseInvariant,
  checkRewriteIdempotencyInvariant,
  checkUniqueNodeIdsInvariant,
  classifyCheckRun,
  classifyCodegenRun,
  defaultEnv,
  firstIrDiff,
  loadCorpus,
  mutateProgram,
  reduceContractFailure,
  reduceFailure,
  Rng,
  validateDiagnosticsJson,
  type SeedProgram,
} from "../../scripts/robustness.fsh";
import { fishc, fishcPath, removed, root, scratch, text } from "./support.fsh";

function write(path: string, contents: string): void {
  try {
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

// Homebrew has no prebuilt LLVM for Intel Macs, and Apple's clang has no libFuzzer, so a test that
// fuzzes is skipped on one without it. Anywhere else a missing libFuzzer fails the test.
function needsLibFuzzer(): void {
  if (process.platform !== "darwin" || process.arch !== "x64") return;
  let found = true;
  try {
    findFuzzerClang();
  } catch (_e) {
    found = false;
  }
  if (!found) skip("no clang with libFuzzer on this Intel Mac");
}

function makeDir(path: string): void {
  try {
    mkdirSync(path, { recursive: true });
  } catch (e) {
    assert(false, `can't mkdir ${path}: ${e.message}`);
  }
}

function listDir(path: string): string[] {
  try {
    return readdirSync(path);
  } catch (e) {
    assert(false, `can't readdir ${path}: ${e.message}`);
    return [];
  }
}

function readBytes(path: string): u8[] {
  try {
    return readFileSync(path);
  } catch (e) {
    assert(false, `can't read ${path}: ${e.message}`);
    return [];
  }
}

test(
  "fishc fuzz finds a planted panic bug, reports the reproducing input, and replays it",
  () => {
    needsLibFuzzer();
    const dir = scratch("fish-fuzz-panic-");
    try {
      const file = join(dir, "target.fsh");
      const artifacts = join(dir, "artifacts");
      write(
        file,
        `function checkMagic(data: Ref<u8[]>) {
  if (data.length >= 4 && data[0] === 70 && data[1] === 73 && data[2] === 83 && data[3] === 72) {
    assert(false, "found FISH magic");
  }
}

fuzz("magic", (data) => {
  checkMagic(data);
});

function main() {
  console.log("normal build works");
}
`,
      );
      // Normal build strips fuzz() blocks and runs cleanly.
      const bin = join(dir, "app");
      const built = fishc(dir, ["build", file, "-o", bin]);
      assert(built.code === 0, `normal build failed: ${built.err}`);
      const ran = spawnSync(bin, [], { cwd: dir });
      assert(ran.status === 0, "normal binary exited non-zero");
      assert(
        text(ran.stdout).includes("normal build works"),
        "normal binary output mismatch",
      );

      // --list discovers the fuzz target without running clang.
      const listed = fishc(dir, ["fuzz", file, "--list"]);
      assert(listed.code === 0, `fuzz --list failed: ${listed.err}`);
      assert(
        listed.out.includes("target.fsh > magic"),
        `unexpected --list output: ${listed.out}`,
      );

      // Coverage-guided fuzzing finds the 4-byte FISH magic and reports the reproducer.
      const fuzzed = fishc(dir, [
        "fuzz",
        file,
        "--artifacts",
        artifacts,
        "--max-time",
        "30",
      ]);
      assert(
        fuzzed.code === 1,
        `expected crash exit 1, got ${fuzzed.code}: ${fuzzed.out}\n${fuzzed.err}`,
      );
      assert(
        fuzzed.err.includes("found FISH magic"),
        `missing panic message: ${fuzzed.err}`,
      );
      assert(
        fuzzed.err.includes("FAIL "),
        `missing FAIL summary: ${fuzzed.err}`,
      );
      assert(
        fuzzed.err.includes("reproducing input:"),
        `missing reproducer path: ${fuzzed.err}`,
      );
      assert(
        fuzzed.err.includes("46 49 53 48"),
        `missing hex magic in reproducer: ${fuzzed.err}`,
      );

      // Find the saved crash artifact and replay it directly.
      const files = listDir(artifacts).filter((f) => f.startsWith("crash-"));
      assert(files.length > 0, `no crash artifact saved in ${artifacts}`);
      const crashPath = join(artifacts, files[0]!);
      const bytes = readBytes(crashPath);
      assert(
        bytes.length >= 4 &&
          bytes[0] === 70 &&
          bytes[1] === 73 &&
          bytes[2] === 83 &&
          bytes[3] === 72,
        "saved artifact did not contain FISH magic",
      );

      const replayed = fishc(dir, ["fuzz", file, "--replay", crashPath]);
      assert(
        replayed.code === 1,
        `expected replay crash exit 1, got ${replayed.code}`,
      );
      assert(
        replayed.err.includes("found FISH magic"),
        `replay did not reproduce panic: ${replayed.err}`,
      );
      // Replaying must not pollute cwd with duplicate crash-* files.
      const cwdCrashes = listDir(dir).filter((f) => f.startsWith("crash-"));
      assert(
        cwdCrashes.length === 0,
        `replay polluted cwd with crash files: ${cwdCrashes.join(", ")}`,
      );

      // --replay on a directory must be refused with exit 2.
      const badReplay = fishc(dir, ["fuzz", file, "--replay", artifacts]);
      assert(
        badReplay.code === 2,
        `expected exit 2 for --replay on a directory, got ${badReplay.code}`,
      );
    } finally {
      removed(dir);
    }
  },
  { timeout: 60_000 },
);

test(
  "fishc fuzz passes a clean target under --runs and supports Ref<u8[]> and --no-asan",
  () => {
    needsLibFuzzer();
    const dir = scratch("fish-fuzz-clean-");
    try {
      const file = join(dir, "clean.fsh");
      const corpus = join(dir, "corpus");
      write(
        file,
        `fuzz("sum", (data: Ref<u8[]>) => {
  let acc: usize = 0;
  for (let i: usize = 0; i < data.length; i++) {
    acc = (acc + (data[i]! as usize)) & 0xffff;
  }
  assert(acc <= 0xffff);
});
`,
      );
      const res = fishc(dir, [
        "fuzz",
        file,
        "--runs",
        "300",
        "--corpus",
        corpus,
        "--no-asan",
      ]);
      assert(res.code === 0, `clean fuzz failed: ${res.out}\n${res.err}`);
      assert(
        res.out.includes("ok ") && res.out.includes("> sum"),
        `missing ok line: ${res.out}`,
      );
      assert(existsSync(corpus), "corpus directory should be created");
    } finally {
      removed(dir);
    }
  },
  { timeout: 60_000 },
);

test(
  "fishc fuzz catches uncaught Error throws and discovers targets in a package",
  () => {
    needsLibFuzzer();
    const dir = scratch("fish-fuzz-pkg-");
    try {
      makeDir(join(dir, "src"));
      write(
        join(dir, "fish.toml"),
        `[package]\nname = "fuzzpkg"\nversion = "0.1.0"\n`,
      );
      write(
        join(dir, "src", "main.fsh"),
        `function parseTag(data: u8[]): void throws Error {
  if (data.length >= 2 && data[0] === 0xde && data[1] === 0xad) {
    throw new Error("bad tag");
  }
}

fuzz("tag", (data) => {
  parseTag(data);
});

fuzz("safe", (data: Uint8Array) => {
  if (data.length > 0 && data[0] === 0) return;
});

function main() {}
`,
      );
      const listed = fishc(dir, ["fuzz", "--list"]);
      assert(listed.code === 0, `pkg --list failed: ${listed.err}`);
      assert(
        listed.out.includes("> tag") && listed.out.includes("> safe"),
        `missing targets in list: ${listed.out}`,
      );

      // Ambiguous multiple targets without --runs/--max-time fails with exit 2.
      const amb = fishc(dir, ["fuzz"]);
      assert(
        amb.code === 2,
        `expected exit 2 for multiple targets without limit, got ${amb.code}`,
      );

      // A non-.fsh file in cwd with the same name as a filter must not hijack package filtering.
      write(join(dir, "tag"), "not a fish file");

      // Filtering to "tag" catches the thrown Error and saves a reproducer with a valid replay hint.
      const artifacts = join(dir, "art");
      const hit = fishc(dir, [
        "fuzz",
        "tag",
        "--artifacts",
        artifacts,
        "--max-time",
        "20",
      ]);
      assert(
        hit.code === 1,
        `expected crash on thrown Error, got ${hit.code}: ${hit.err}`,
      );
      assert(
        hit.err.includes("Error: bad tag"),
        `missing thrown Error text: ${hit.err}`,
      );
      assert(hit.err.includes("de ad"), `missing hex bytes de ad: ${hit.err}`);
      assert(
        hit.err.includes("replay: fishc fuzz tag --replay "),
        `unexpected replay hint: ${hit.err}`,
      );
    } finally {
      removed(dir);
    }
  },
  { timeout: 60_000 },
);

test(
  "fishc fuzz keeps a target's declared throws: that throw rejects an input, and a panic is still a crash",
  () => {
    needsLibFuzzer();
    const dir = scratch("fish-fuzz-throws-");
    try {
      const file = join(dir, "declared.fsh");
      write(
        file,
        `class Oops {
  constructor(public why: string) {}
}

function parseTag(data: Ref<u8[]>): void throws Oops {
  if (data.length >= 1 && data[0] === 0x78) throw new Oops("bad tag");
}

fuzz("rejects", (data) throws Oops => {
  parseTag(data);
});

fuzz("panics", (data) throws Oops => {
  parseTag(data);
  if (data.length >= 1 && data[0] === 0x46) assert(false, "found F");
});
`,
      );
      const clean = fishc(dir, [
        "fuzz",
        file,
        "rejects",
        "--runs",
        "2000",
        "--no-asan",
      ]);
      assert(
        clean.code === 0,
        `a declared throw counted as a crash: ${clean.out}\n${clean.err}`,
      );
      assert(
        clean.out.includes("ok ") && clean.out.includes("> rejects"),
        `missing ok line: ${clean.out}`,
      );
      const rejected = join(dir, "x.bin");
      write(rejected, "x");
      const replayed = fishc(dir, [
        "fuzz",
        file,
        "rejects",
        "--replay",
        rejected,
        "--no-asan",
      ]);
      assert(
        replayed.code === 0,
        `replaying a rejected input crashed: ${replayed.out}\n${replayed.err}`,
      );

      const hit = fishc(dir, [
        "fuzz",
        file,
        "panics",
        "--artifacts",
        join(dir, "art"),
        "--max-time",
        "20",
        "--no-asan",
      ]);
      assert(
        hit.code === 1,
        `expected the panic found, got ${hit.code}: ${hit.out}\n${hit.err}`,
      );
      assert(hit.err.includes("found F"), `missing panic message: ${hit.err}`);
    } finally {
      removed(dir);
    }
  },
  { timeout: 60_000 },
);

test(
  "fishc fuzz handles dotfiles, flag isolation, empty files, and multi-target runs",
  () => {
    needsLibFuzzer();
    const dir = scratch("fish-fuzz-edge-");
    try {
      // Dotfile target imports cleanly.
      const dotfile = join(dir, ".hidden.fsh");
      write(
        dotfile,
        `fuzz("dot", (d: Ref<Uint8Array>) => { assert(d.length >= 0); });\n`,
      );
      const dotListed = fishc(dir, ["fuzz", dotfile, "--list"]);
      assert(
        dotListed.code === 0 && dotListed.out.includes("> dot"),
        `dotfile --list failed: ${dotListed.out}\n${dotListed.err}`,
      );

      // File with no fuzz targets exits 0 cleanly.
      const empty = join(dir, "empty.fsh");
      write(empty, `function main() {}\n`);
      const none = fishc(dir, ["fuzz", empty]);
      assert(
        none.code === 0 && none.out.includes("no fuzz targets found"),
        `expected no targets: ${none.out}\n${none.err}`,
      );

      // Flag isolation across subcommands and invalid flag values.
      assert(
        fishc(dir, ["build", empty, "--runs", "10"]).code === 2,
        "build must reject --runs",
      );
      assert(
        fishc(dir, ["check", empty, "--list"]).code === 2,
        "check must reject --list",
      );
      assert(
        fishc(dir, ["fuzz", dotfile, "--runs", "0"]).code === 2,
        "fuzz must reject --runs 0",
      );
      assert(
        fishc(dir, ["fuzz", dotfile, "--release"]).code === 2,
        "fuzz must reject --release",
      );
      assert(
        fishc(dir, ["fuzz", dotfile, "missing", "--list"]).code === 1,
        "unmatched filter must exit 1",
      );

      // Multi-target file with --runs runs every target in sequence.
      const multi = join(dir, "multi.fsh");
      write(
        multi,
        `fuzz("one", (d) => { assert(d.length >= 0); });\nfuzz("two", function(d) { assert(d.length >= 0); });\n`,
      );
      const both = fishc(dir, ["fuzz", multi, "--runs", "50", "--no-asan"]);
      assert(
        both.code === 0,
        `multi-target --runs failed: ${both.out}\n${both.err}`,
      );
      assert(
        both.out.includes("> one") && both.out.includes("> two"),
        `missing multi-target ok lines: ${both.out}`,
      );
    } finally {
      removed(dir);
    }
  },
  { timeout: 60_000 },
);

test("fishc fuzz rejects async targets, wrong parameter types, and malformed fuzz() blocks", () => {
  const dir = scratch("fish-fuzz-bad-");
  try {
    const asyncFile = join(dir, "async.fsh");
    write(asyncFile, `fuzz("a", async (data) => {});\n`);
    const r1 = fishc(dir, ["fuzz", asyncFile, "--list"]);
    assert(
      r1.code === 1 && r1.err.includes("can't be async"),
      `expected async refusal: ${r1.err}`,
    );

    const wrongType = join(dir, "wrong.fsh");
    write(wrongType, `fuzz("w", (s: string) => {});\n`);
    const r2 = fishc(dir, ["fuzz", wrongType, "--list"]);
    assert(
      r2.code === 1 && r2.err.includes("must be 'u8[]'"),
      `expected param type refusal: ${r2.err}`,
    );

    const dup = join(dir, "dup.fsh");
    write(dup, `fuzz("d", (a) => {});\nfuzz("d", (b) => {});\n`);
    const r3 = fishc(dir, ["fuzz", dup, "--list"]);
    assert(
      r3.code === 1 && r3.err.includes("already a fuzz target named 'd'"),
      `expected duplicate refusal: ${r3.err}`,
    );
  } finally {
    removed(dir);
  }
});

test("robustness fuzzer mutations are deterministic per seed and distinct across seeds", () => {
  const sample = `function add(a: i64, b: i64): i64 {
  let total: i64 = a + b;
  if (total > 10) {
    return total - 1;
  }
  return total;
}
function main() {
  console.log(add(4, 9));
}
`;
  const donor = `function helper(x: string): boolean {
  return x.length > 0;
}
`;
  let r1 = new Rng(42);
  let r2 = new Rng(42);
  const m1 = mutateProgram(sample, r1, donor, 3);
  const m2 = mutateProgram(sample, r2, donor, 3);
  assert(m1.src === m2.src, "same seed must produce identical mutated source");
  assert(
    m1.mutations.join(",") === m2.mutations.join(","),
    "same seed must apply identical mutation sequence",
  );
  assert(m1.mutations.length > 0, "expected at least one mutation applied");
  assert(m1.src !== sample, "mutated source should differ from input");

  let r3 = new Rng(99);
  const m3 = mutateProgram(sample, r3, donor, 3);
  assert(m3.src !== m1.src, "different seeds should produce different outputs");

  // Negative and zero seeds stay in valid range.
  let rNeg = new Rng(-123456);
  let rZero = new Rng(0);
  for (let i = 0; i < 50; i++) {
    const a = rNeg.below(10);
    const b = rZero.below(10);
    assert(a >= 0 && a < 10 && b >= 0 && b < 10, "Rng.below out of range");
  }
});

test("robustness fuzzer validates error-contract spans and classifies ICEs, signals, and hangs", () => {
  const file = "/virtual/test.fsh";
  const src = "function main() {\n  const x: i64 = \"bad\";\n}\n";
  let files = new Map<string, string>();
  files.set(file, src);

  // Valid compile error with in-bounds span and note passes contract.
  const validJson = JSON.stringify({
    version: 1,
    diagnostics: [
      {
        severity: "error",
        code: "E0101",
        message: "expected 'i64', got 'string'",
        file,
        line: 2,
        column: 18,
        endLine: 2,
        endColumn: 23,
        start: 35,
        end: 40,
        notes: [
          {
            message: "expected because of annotation",
            file,
            line: 2,
            column: 12,
            endLine: 2,
            endColumn: 15,
            start: 29,
            end: 32,
          },
        ],
      },
    ],
  });
  const okCheck = classifyCheckRun(1, "", false, validJson, "", files, file);
  assert(
    okCheck.ok && okCheck.kind === "compile-error" && okCheck.diagnostics === 1,
    `expected valid compile-error, got ${okCheck.kind}: ${okCheck.detail}`,
  );

  // Span past end of file fails contract.
  const oobJson = JSON.stringify({
    version: 1,
    diagnostics: [
      {
        severity: "error",
        code: "E0101",
        message: "bad",
        file,
        line: 2,
        column: 1,
        endLine: 2,
        endColumn: 5,
        start: 10,
        end: 9999,
      },
    ],
  });
  const oob = classifyCheckRun(1, "", false, oobJson, "", files, file);
  assert(
    !oob.ok && oob.kind === "span",
    `expected span failure for OOB span, got ${oob.kind}`,
  );

  // Inverted span (start > end) fails contract.
  const invJson = JSON.stringify({
    version: 1,
    diagnostics: [
      {
        severity: "error",
        code: "E0101",
        message: "bad",
        file,
        line: 2,
        column: 5,
        endLine: 2,
        endColumn: 2,
        start: 20,
        end: 10,
      },
    ],
  });
  const inv = validateDiagnosticsJson(invJson, files, file);
  assert(inv.problems.length > 0, "expected inverted span to be rejected");

  // Non-existent file named in diagnostic fails contract.
  const missingFileJson = JSON.stringify({
    version: 1,
    diagnostics: [
      {
        severity: "error",
        code: "E0001",
        message: "bad",
        file: "/nonexistent/does_not_exist_12345.fsh",
        line: 1,
        column: 1,
        endLine: 1,
        endColumn: 2,
        start: 0,
        end: 1,
      },
    ],
  });
  const missing = classifyCheckRun(
    1,
    "",
    false,
    missingFileJson,
    "",
    files,
    file,
  );
  assert(
    !missing.ok && missing.kind === "span",
    `expected span failure for missing file, got ${missing.kind}`,
  );

  // Panic, internal error, signal, and timeout fail contract.
  const ice1 = classifyCheckRun(
    101,
    "",
    false,
    "",
    "panicked at src/check.fsh:10:1:\nboom\n",
    files,
    file,
  );
  assert(!ice1.ok && ice1.kind === "ice", "expected panic to be ICE");

  const ice2 = classifyCheckRun(
    1,
    "",
    false,
    "",
    "internal error: unexpected node",
    files,
    file,
  );
  assert(!ice2.ok && ice2.kind === "ice", "expected internal error to be ICE");

  const sig = classifyCheckRun(-1, "SIGSEGV", false, "", "", files, file);
  assert(!sig.ok && sig.kind === "signal", "expected signal failure");

  const hung = classifyCheckRun(-1, "", true, "", "", files, file);
  assert(!hung.ok && hung.kind === "timeout", "expected timeout failure");

  // Clean compilation passes contract.
  const clean = classifyCheckRun(0, "", false, "", "", files, file);
  assert(clean.ok && clean.kind === "compiled", "expected clean compile ok");
});

test(
  "pipeline invariants hold on real Fish programs (print-parse, rewrite idempotency, unique node IDs, IR determinism)",
  async () => {
    const dir = scratch("fish-invariants-");
    try {
      const program = `@derive(Eq)
class Point {
  constructor(public x: i64, public y: i64) {}
}

function sum(xs: Ref<i64[]>): i64 {
  let acc: i64 = 0;
  for (let i: usize = 0; i < xs.length; i++) {
    acc = acc + xs[i]!;
  }
  return acc;
}

function main() {
  const a = new Point(1, 2);
  const b = new Point(1, 2);
  console.log(a === b, sum([1, 2, 3, 4]));
}
`;
      const file = join(dir, "inv.fsh");
      write(file, program);

      const c1 = checkPrintParseInvariant(program);
      assert(c1.ok && !c1.skipped, `print-parse failed: ${c1.detail}`);

      const c2 = checkRewriteIdempotencyInvariant(program, file);
      assert(c2.ok && !c2.skipped, `rewrite-idempotent failed: ${c2.detail}`);

      const c3 = checkUniqueNodeIdsInvariant(program, file);
      assert(c3.ok && !c3.skipped, `unique-node-ids failed: ${c3.detail}`);

      const env = defaultEnv();
      try {
        const c4 = await checkIrDeterminismInvariant(
          fishcPath(),
          file,
          30_000,
          env,
        );
        assert(c4.ok && !c4.skipped, `ir-determinism failed: ${c4.detail}`);

        // Full checkAllInvariants also runs `fishc expand` to verify macro-expanded node IDs.
        const report = await checkAllInvariants(
          fishcPath(),
          file,
          program,
          30_000,
          env,
        );
        assert(report.ok, "checkAllInvariants failed on valid program");
        assert(report.checks.length === 4, "expected 4 invariant checks");
      } catch (e) {
        assert(false, `invariant check threw IoError: ${e.message}`);
      }

      // firstIrDiff detects a divergence between two LLVM IR strings.
      const irA = "define void @f() {\n  ret void\n}\n";
      const irB = "define void @f() {\n  unreachable\n}\n";
      assert(firstIrDiff(irA, irA) === "", "identical IR should have no diff");
      assert(
        firstIrDiff(irA, irB).includes("@f"),
        "expected diff to name @f",
      );
    } finally {
      removed(dir);
    }
  },
  { timeout: 60_000, leaks: false },
);

test("robustness fuzzer reducer shrinks a synthetic failing program", () => {
  const src = `function keepMe() {
  const unused = 1;
  triggerBug(42);
}
function unrelated() {
  console.log("drop me");
}
`;
  const reduced = reduceFailure(src, (t) => t.includes("triggerBug("));
  assert(
    reduced.length < src.length && reduced.includes("triggerBug("),
    `expected reduced program to shrink while keeping triggerBug: ${reduced}`,
  );
});

test("reduceContractFailure shrinks check ICEs, codegen ICEs, and respects timeouts", () => {
  const dir = scratch("fish-reduce-contract-");
  try {
    // Fake compiler shell script that simulates:
    // - check ICE on CHECK_BOOM
    // - clean check + codegen ICE on CODEGEN_BOOM
    // - hang (timeout) on HANG_BOOM
    const fakeFishc = join(dir, "fake_fishc.sh");
    write(
      fakeFishc,
      `#!/bin/sh
cmd="$1"
file="$2"
if [ "$cmd" = "check" ]; then
  if grep -q "HANG_BOOM" "$file"; then
    sleep 5
    exit 0
  fi
  if grep -q "CHECK_BOOM" "$file"; then
    echo "panicked at src/check.fsh:1:1:" >&2
    echo "internal error: synthetic check panic" >&2
    exit 101
  fi
  exit 0
fi
if [ "$cmd" = "build" ]; then
  if grep -q "CODEGEN_BOOM" "$file"; then
    echo "panicked at src/codegen.fsh:1:1:" >&2
    echo "internal error: synthetic codegen panic" >&2
    exit 101
  fi
  echo "; empty ir"
  exit 0
fi
exit 0
`,
    );
    try {
      chmodSync(fakeFishc, 0o755);
    } catch (e) {
      assert(false, `can't chmod ${fakeFishc}: ${e.message}`);
    }

    const env = defaultEnv();

    // 1. Reduces a check-phase ICE.
    const checkSrc = `function a() {\n  const x = 1;\n}\nfunction b() {\n  CHECK_BOOM();\n}\n`;
    const reducedCheck = reduceContractFailure(
      fakeFishc,
      dir,
      checkSrc,
      "ice",
      2000,
      env,
    );
    assert(
      reducedCheck.length < checkSrc.length &&
        reducedCheck.includes("CHECK_BOOM"),
      `expected reduced check ICE, got:\n${reducedCheck}`,
    );

    // 2. Reduces a codegen-phase ICE (check succeeds, build --emit-llvm panics).
    const codegenSrc = `function a() {\n  const x = 1;\n}\nfunction b() {\n  CODEGEN_BOOM();\n}\n`;
    const reducedCodegen = reduceContractFailure(
      fakeFishc,
      dir,
      codegenSrc,
      "ice",
      2000,
      env,
    );
    assert(
      reducedCodegen.length < codegenSrc.length &&
        reducedCodegen.includes("CODEGEN_BOOM"),
      `expected reduced codegen ICE, got:\n${reducedCodegen}`,
    );

    // 3. Respects timeoutMs without hanging indefinitely on a stalling candidate.
    const hangSrc = `const pad = 1;\nHANG_BOOM();\n`;
    const reducedHang = reduceContractFailure(
      fakeFishc,
      dir,
      hangSrc,
      "timeout",
      300,
      env,
    );
    assert(
      reducedHang.includes("HANG_BOOM"),
      `expected reduced timeout reproducer, got:\n${reducedHang}`,
    );

    // Direct classifyCodegenRun coverage.
    const cgIce = classifyCodegenRun(101, "", false, "", "internal error: bad ir", 0);
    assert(!cgIce.ok && cgIce.kind === "ice", "expected codegen ICE");
    const cgTo = classifyCodegenRun(-1, "", true, "", "", 0);
    assert(!cgTo.ok && cgTo.kind === "timeout", "expected codegen timeout");
  } finally {
    removed(dir);
  }
});

test(
  "robustness fuzzer runs a small seeded fuzz budget on real corpus programs with 0 failures",
  async () => {
    const dir = scratch("fish-robustness-budget-");
    try {
      const corpusDir = join(root(), "tests", "programs");
      try {
        const corpus = loadCorpus(corpusDir, join(dir, "corpus"));
        assert(corpus.length > 0, "expected non-empty corpus in tests/programs");

        let rng = new Rng(7);
        const env = defaultEnv();
        const workDir = join(dir, "cases");
        makeDir(workDir);

        let checked: i64 = 0;
        for (let i: i64 = 0; i < 5; i++) {
          const base: Ref<SeedProgram> =
            corpus[rng.below(corpus.length as i64) as usize]!;
          const donor: Ref<SeedProgram> =
            corpus[rng.below(corpus.length as i64) as usize]!;
          const mutated = mutateProgram(base.src, rng, donor.src);
          const file = join(workDir, `case_${i}.fsh`);
          write(file, mutated.src);
          const verdict = await checkErrorContract(
            fishcPath(),
            file,
            mutated.src,
            20_000,
            env,
          );
          assert(
            verdict.ok,
            `case #${i} (${base.name}) violated error contract (${verdict.kind}): ${verdict.detail}`,
          );
          checked++;
        }
        assert(checked === 5, "expected 5 fuzz cases checked");
      } catch (e) {
        assert(false, `fuzz budget threw IoError: ${e.message}`);
      }
    } finally {
      removed(dir);
    }
  },
  { timeout: 120_000, leaks: false },
);
