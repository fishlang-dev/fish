// Unit tests for the deterministic simulation test result cache (`src/simtestcache.fsh`,
// `src/tests.fsh`, `src/commands.fsh`).
import { chmodSync, existsSync, mkdirSync } from "std:fs";
import { join } from "std:path";
import { flagsOf, helpOf } from "../../src/commands.fsh";
import {
  canonicalEnv,
  emptySimCacheStats,
  hashBinary,
  hashBytes,
  hashSnapshotDir,
  isSimCacheDisabled,
  isSimCacheEligibleSource,
  readSimTestResult,
  SIM_TEST_CACHE_VERSION,
  simTestCachePath,
  simTestKey,
  writeSimTestResult,
  type SimTestKeyInput,
  type SimTestResult,
} from "../../src/simtestcache.fsh";
import {
  runDefaults,
  runTestsWithStats,
  snapshotsOf,
  type Outcome,
  type Test,
} from "../../src/tests.fsh";
import { read, removed, same, scratch, write } from "./support.fsh";

function baseKeyInput(): SimTestKeyInput {
  return {
    binaryHash: "aaaa1111",
    testId: "tests/a.fsh\x00adds numbers\x000",
    simSeed: "1",
    propSeed: "",
    leaks: true,
    allocs: false,
    budgetReport: true,
    args: ["0"],
    stdinHash: "",
    env: [
      ["B_VAR", "2"],
      ["A_VAR", "1"],
    ],
    snapshotHash: "",
    os: "darwin",
    arch: "arm64",
  };
}

function writeCounterBinary(binPath: string, counterPath: string, exitCode: i64, marker: string): void {
  const script = `#!/bin/sh
# marker: ${marker}
count=0
if [ -f "${counterPath}" ]; then
  count=$(cat "${counterPath}")
fi
count=$((count + 1))
printf '%s' "$count" > "${counterPath}"
echo "seed=\${FISH_SIM_SEED:-unset} run=$count"
exit ${exitCode}
`;
  write(binPath, script);
  try {
    chmodSync(binPath, 0o755);
  } catch (e) {
    assert(false, `chmodSync failed: ${e.message}`);
  }
}

function readCount(counterPath: string): i64 {
  if (!existsSync(counterPath)) return 0;
  return parseInt(read(counterPath).trim()) ?? 0;
}

test("fishc test exposes --no-cache in flags and help", () => {
  assert(
    flagsOf("test").includes("--no-cache"),
    "test flags should include --no-cache",
  );
  const help = helpOf("test") ?? "";
  assert(
    help.includes("[--no-cache]"),
    `test help should mention [--no-cache]:\n${help}`,
  );
});

test("simTestKey hashes every sound input and canonicalizes allowlisted env order", () => {
  const base = baseKeyInput();
  const baseKey = simTestKey(base);
  assert(baseKey.length === 64, `expected 64-char sha256 hex, got ${baseKey}`);

  // Reordered env pairs must hash identically.
  const reordered: SimTestKeyInput = {
    ...base.clone(),
    env: [
      ["A_VAR", "1"],
      ["B_VAR", "2"],
    ],
  };
  same(simTestKey(reordered), baseKey, "env order must be canonical");
  const canon = canonicalEnv(base.env);
  same(canon[0]![0], "A_VAR", "first sorted key");
  same(canon[1]![0], "B_VAR", "second sorted key");

  // Mutating any single input must invalidate the key.
  assert(
    simTestKey({ ...base.clone(), binaryHash: "bbbb2222" }) !== baseKey,
    "binaryHash change must change key",
  );
  assert(
    simTestKey({ ...base.clone(), testId: "tests/a.fsh\x00other\x000" }) !== baseKey,
    "testId change must change key",
  );
  assert(
    simTestKey({ ...base.clone(), simSeed: "2" }) !== baseKey,
    "FISH_SIM_SEED change must change key",
  );
  assert(
    simTestKey({ ...base.clone(), propSeed: "99" }) !== baseKey,
    "FISH_PROP_SEED change must change key",
  );
  assert(
    simTestKey({ ...base.clone(), leaks: false }) !== baseKey,
    "leaks flag change must change key",
  );
  assert(
    simTestKey({ ...base.clone(), allocs: true }) !== baseKey,
    "allocs flag change must change key",
  );
  assert(
    simTestKey({ ...base.clone(), budgetReport: false }) !== baseKey,
    "budgetReport flag change must change key",
  );
  assert(
    simTestKey({ ...base.clone(), args: ["0", "--flag"] }) !== baseKey,
    "args change must change key",
  );
  const stdinA = hashBytes(new TextEncoder().encode("hello"));
  const stdinB = hashBytes(new TextEncoder().encode("world"));
  assert(stdinA !== stdinB && stdinA !== "", "hashBytes must hash stdin");
  assert(
    simTestKey({ ...base.clone(), stdinHash: stdinA }) !== baseKey,
    "stdin change must change key",
  );
  const envChanged: [string, string][] = [
    ["A_VAR", "1"],
    ["B_VAR", "3"],
  ];
  assert(
    simTestKey({ ...base.clone(), env: envChanged }) !== baseKey,
    "allowlisted env change must change key",
  );
  assert(
    simTestKey({ ...base.clone(), snapshotHash: "snap123" }) !== baseKey,
    "snapshotHash change must change key",
  );
  assert(
    simTestKey({ ...base.clone(), os: "linux" }) !== baseKey,
    "os change must change key",
  );
  assert(
    simTestKey({ ...base.clone(), arch: "x64" }) !== baseKey,
    "arch change must change key",
  );
});

test("simTestKey and hashSnapshotDir are collision-resistant against delimiter injection", () => {
  const base = baseKeyInput();
  const envA: [string, string][] = [["A", "B=C"]];
  const envB: [string, string][] = [["A=B", "C"]];
  assert(
    simTestKey({ ...base.clone(), env: envA }) !==
      simTestKey({ ...base.clone(), env: envB }),
    "env key/value split around '=' must not collide",
  );
  assert(
    simTestKey({ ...base.clone(), args: ["a\x00b", "c"] }) !==
      simTestKey({ ...base.clone(), args: ["a", "b\x00c"] }),
    "args containing null bytes must not collide across boundaries",
  );
  const dir = scratch("fish-simcache-snap-collision-");
  try {
    const dirA = join(dir, "a");
    const dirB = join(dir, "b");
    try {
      mkdirSync(dirA, { recursive: true });
      mkdirSync(dirB, { recursive: true });
    } catch (e) {
      assert(false, `mkdirSync failed: ${e.message}`);
    }
    write(join(dirA, "1.snap"), "ab");
    write(join(dirA, "2.snap"), "c");
    write(join(dirB, "1.snap"), "a");
    write(join(dirB, "2.snap"), "bc");
    assert(
      hashSnapshotDir(dirA) !== hashSnapshotDir(dirB),
      "distinct snapshot file contents must not collide",
    );
  } finally {
    removed(dir);
  }
});

test("isSimCacheEligibleSource excludes host-subprocess, ffi, sqlite, and opted-out tests", () => {
  assert(
    isSimCacheEligibleSource('test("pure", () => { assert(1 + 1 === 2); });'),
    "pure test should be eligible",
  );
  assert(
    !isSimCacheEligibleSource('import { spawnSync } from "std:child_process";'),
    "std:child_process must be excluded",
  );
  assert(
    !isSimCacheEligibleSource("import { spawn } from 'node:child_process';"),
    "node:child_process must be excluded",
  );
  assert(
    !isSimCacheEligibleSource('import { open } from "std:sqlite";'),
    "std:sqlite must be excluded",
  );
  assert(
    !isSimCacheEligibleSource('import { dlopen } from "std:ffi";'),
    "std:ffi must be excluded",
  );
  assert(
    !isSimCacheEligibleSource("declare function puts(s: string): i32;"),
    "declare function must be excluded",
  );
  assert(
    !isSimCacheEligibleSource("// mode: native\nfunction main(): void {}"),
    "// mode: native must be excluded",
  );
  assert(
    !isSimCacheEligibleSource("// sim-cache: off\nfunction main(): void {}"),
    "// sim-cache: off must be excluded",
  );
  assert(isSimCacheDisabled(true), "noCache=true must disable sim cache");
});

test("writeSimTestResult refuses failures, writes passing entries atomically, and ignores corrupt cache files", () => {
  const dir = scratch("fish-simcache-io-");
  try {
    const cacheRoot = join(dir, "sim-tests");
    const key = simTestKey(baseKeyInput());

    // Failing result must never be written.
    const failing: SimTestResult = {
      version: SIM_TEST_CACHE_VERSION,
      key: key.clone(),
      passed: false,
      stdout: "",
      stderr: "boom",
      exitCode: 1,
      output: "boom\n",
    };
    assert(
      !writeSimTestResult(failing, cacheRoot),
      "failing result must not be cached",
    );
    assert(
      !existsSync(simTestCachePath(key, cacheRoot)),
      "no cache file should exist for failed result",
    );

    // Passing result round-trips cleanly.
    const passing: SimTestResult = {
      version: SIM_TEST_CACHE_VERSION,
      key: key.clone(),
      passed: true,
      stdout: "ok\n",
      stderr: "",
      exitCode: 0,
      output: "ok\n",
      budgets: ["budget f: 128 B"],
    };
    assert(
      writeSimTestResult(passing, cacheRoot),
      "passing result should write cleanly",
    );
    const loaded = readSimTestResult(key, cacheRoot);
    assert(loaded !== undefined, "cached passing result should load");
    same(loaded!.stdout, "ok\n", "cached stdout");
    same(loaded!.output, "ok\n", "cached output");
    assert(
      loaded!.budgets !== undefined && loaded!.budgets!.length === 1,
      "cached budgets preserved",
    );

    // Truncated / corrupt JSON is ignored safely.
    const entryPath = simTestCachePath(key, cacheRoot);
    write(entryPath, '{"version":1,"key":');
    assert(
      readSimTestResult(key, cacheRoot) === undefined,
      "truncated JSON must return undefined",
    );

    // Mismatched key or wrong version is ignored safely.
    write(
      entryPath,
      JSON.stringify({
        version: SIM_TEST_CACHE_VERSION,
        key: "deadbeef",
        passed: true,
        stdout: "",
        stderr: "",
        exitCode: 0,
        output: "",
      }),
    );
    assert(
      readSimTestResult(key, cacheRoot) === undefined,
      "mismatched key must return undefined",
    );
  } finally {
    removed(dir);
  }
});

test(
  "runTestsWithStats caches passing sim runs, skips re-execution on hit, and invalidates on binary/seed/snapshot/noCache/failure/corrupt",
  async () => {
    const dir = scratch("fish-simcache-run-");
    try {
      const cacheRoot = join(dir, "sim-tests");
      const bin = join(dir, "fake-sim-tests");
      const counter = join(dir, "exec-count.txt");
      const srcFile = join(dir, "pure.fsh");
      write(srcFile, 'test("deterministic", () => { assert(true); });\n');
      writeCounterBinary(bin, counter, 0, "v1");

      const tests: Test[] = [
        {
          name: "deterministic",
          module: { file: "pure.fsh", path: srcFile },
          index: 0,
          async: false,
          timeout: undefined,
          leaks: false,
        },
      ];

      // 1. First sim run executes binary and populates cache (hits === 0, misses === 1).
      let opts = runDefaults();
      opts.sim = true;
      opts.seed = 1 as u64;
      opts.seeds = 1;
      opts.quiet = true;
      opts.simCacheDir = cacheRoot;

      let running = new Set<i32>();
      let known = new Map<usize, Outcome>();
      let times = new Map<string, f64>();
      let failing = new Set<usize>();
      let savedSeeds = new Map<usize, u64>();
      let failingSeeds = new Map<usize, u64>();
      const order: usize[] = [0];
      let stats1 = emptySimCacheStats();
      const code1 = await runTestsWithStats(
        running,
        bin,
        tests,
        order,
        dir,
        opts,
        known,
        times,
        failing,
        savedSeeds,
        failingSeeds,
        stats1,
      );
      assert(code1 === 0, `first sim run should pass, got ${code1}`);
      assert(stats1.hits === 0, `expected 0 hits, got ${stats1.hits}`);
      assert(stats1.misses === 1, `expected 1 miss, got ${stats1.misses}`);
      assert(stats1.writes === 1, `expected 1 write, got ${stats1.writes}`);
      assert(
        readCount(counter) === 1,
        `binary should execute once, got ${readCount(counter)}`,
      );

      // 2. Second sim run with identical binary + seed + inputs hits cache and skips execution.
      let stats2 = emptySimCacheStats();
      const code2 = await runTestsWithStats(
        running,
        bin,
        tests,
        order,
        dir,
        opts,
        known,
        times,
        failing,
        savedSeeds,
        failingSeeds,
        stats2,
      );
      assert(code2 === 0, `second sim run should pass, got ${code2}`);
      assert(stats2.hits === 1, `expected 1 hit, got ${stats2.hits}`);
      assert(stats2.misses === 0, `expected 0 misses, got ${stats2.misses}`);
      assert(
        readCount(counter) === 1,
        `cached hit must skip binary execution, got ${readCount(counter)}`,
      );

      // 3. Changing FISH_SIM_SEED invalidates cache and re-runs.
      let seed2Opts = opts.clone();
      seed2Opts.seed = 2 as u64;
      let stats3 = emptySimCacheStats();
      const code3 = await runTestsWithStats(
        running,
        bin,
        tests,
        order,
        dir,
        seed2Opts,
        known,
        times,
        failing,
        savedSeeds,
        failingSeeds,
        stats3,
      );
      assert(code3 === 0, `seed=2 run should pass, got ${code3}`);
      assert(stats3.hits === 0 && stats3.misses === 1, "seed change must miss");
      assert(
        readCount(counter) === 2,
        `seed change must re-run binary, got ${readCount(counter)}`,
      );

      // 4. --no-cache forces fresh execution even when seed=1 is cached.
      let noCacheOpts = opts.clone();
      noCacheOpts.noCache = true;
      let stats4 = emptySimCacheStats();
      const code4 = await runTestsWithStats(
        running,
        bin,
        tests,
        order,
        dir,
        noCacheOpts,
        known,
        times,
        failing,
        savedSeeds,
        failingSeeds,
        stats4,
      );
      assert(code4 === 0, `noCache run should pass, got ${code4}`);
      assert(
        stats4.hits === 0 && stats4.misses === 0 && stats4.writes === 0,
        "noCache must bypass sim cache completely",
      );
      assert(
        readCount(counter) === 3,
        `noCache must re-run binary, got ${readCount(counter)}`,
      );

      // 5. Changing the binary invalidates cache and re-runs.
      writeCounterBinary(bin, counter, 0, "v2");
      let stats5 = emptySimCacheStats();
      const code5 = await runTestsWithStats(
        running,
        bin,
        tests,
        order,
        dir,
        opts,
        known,
        times,
        failing,
        savedSeeds,
        failingSeeds,
        stats5,
      );
      assert(code5 === 0, `rebuilt binary run should pass, got ${code5}`);
      assert(
        stats5.hits === 0 && stats5.misses === 1 && stats5.writes === 1,
        "binary change must miss and write",
      );
      assert(
        readCount(counter) === 4,
        `binary change must re-run, got ${readCount(counter)}`,
      );

      // 6. Corrupting the cache entry on disk causes safe ignore + recompute.
      const binHash = hashBinary(bin) ?? "";
      const snapDir = join(snapshotsOf(bin), "0");
      const entryKey = simTestKey({
        binaryHash: binHash,
        testId: "pure.fsh\x00deterministic\x000",
        simSeed: "1",
        propSeed: "",
        leaks: false,
        allocs: false,
        budgetReport: true,
        args: ["0"],
        stdinHash: "",
        env: [],
        snapshotHash: hashSnapshotDir(snapDir),
        os: process.platform,
        arch: process.arch,
      });
      const entryFile = simTestCachePath(entryKey, cacheRoot);
      assert(existsSync(entryFile), "expected cache entry file on disk");
      write(entryFile, "{corrupt");
      let stats6 = emptySimCacheStats();
      const code6 = await runTestsWithStats(
        running,
        bin,
        tests,
        order,
        dir,
        opts,
        known,
        times,
        failing,
        savedSeeds,
        failingSeeds,
        stats6,
      );
      assert(code6 === 0, `corrupt entry recovery should pass, got ${code6}`);
      assert(
        stats6.hits === 0 && stats6.misses === 1 && stats6.writes === 1,
        "corrupt entry must miss and be rewritten",
      );
      assert(
        readCount(counter) === 5,
        `corrupt entry must re-run, got ${readCount(counter)}`,
      );

      // 7. Changing a staged snapshot file invalidates the cache.
      try {
        mkdirSync(snapDir, { recursive: true });
      } catch (e) {
        assert(false, `mkdirSync failed: ${e.message}`);
      }
      write(join(snapDir, "1.snap"), "snapshot-v1");
      let stats7 = emptySimCacheStats();
      const code7 = await runTestsWithStats(
        running,
        bin,
        tests,
        order,
        dir,
        opts,
        known,
        times,
        failing,
        savedSeeds,
        failingSeeds,
        stats7,
      );
      assert(code7 === 0, `snapshot change run should pass, got ${code7}`);
      assert(
        stats7.hits === 0 && stats7.misses === 1,
        "snapshot change must invalidate cache",
      );
      assert(
        readCount(counter) === 6,
        `snapshot change must re-run, got ${readCount(counter)}`,
      );

      // 8. Failing test runs are NOT cached.
      const failBin = join(dir, "fake-fail-tests");
      const failCounter = join(dir, "fail-count.txt");
      writeCounterBinary(failBin, failCounter, 1, "fail-v1");
      let failStats1 = emptySimCacheStats();
      let failSet1 = new Set<usize>();
      const failCode1 = await runTestsWithStats(
        running,
        failBin,
        tests,
        order,
        dir,
        opts,
        known,
        times,
        failSet1,
        savedSeeds,
        failingSeeds,
        failStats1,
      );
      assert(failCode1 === 1, "failing binary should return exit 1");
      assert(
        failStats1.hits === 0 && failStats1.misses === 1 && failStats1.writes === 0,
        "failing run must never write to sim cache",
      );
      let failStats2 = emptySimCacheStats();
      let failSet2 = new Set<usize>();
      const failCode2 = await runTestsWithStats(
        running,
        failBin,
        tests,
        order,
        dir,
        opts,
        known,
        times,
        failSet2,
        savedSeeds,
        failingSeeds,
        failStats2,
      );
      assert(failCode2 === 1, "second failing run should still fail");
      assert(
        failStats2.hits === 0 && failStats2.misses === 1,
        "failing run must not hit cache",
      );
      assert(
        readCount(failCounter) === 2,
        `failing run must execute every time, got ${readCount(failCounter)}`,
      );

      // 9. Non-sim runs never read or write the sim cache.
      let nativeOpts = opts.clone();
      nativeOpts.sim = false;
      let nativeStats = emptySimCacheStats();
      const nativeCode = await runTestsWithStats(
        running,
        bin,
        tests,
        order,
        dir,
        nativeOpts,
        known,
        times,
        failing,
        savedSeeds,
        failingSeeds,
        nativeStats,
      );
      assert(nativeCode === 0, "native run should pass");
      assert(
        nativeStats.hits === 0 &&
          nativeStats.misses === 0 &&
          nativeStats.writes === 0,
        "non-sim run must not touch sim cache",
      );

      // 10. Host-subprocess test files are excluded from sim result caching.
      const subFile = join(dir, "subprocess.fsh");
      write(
        subFile,
        'import { spawnSync } from "std:child_process";\ntest("spawns", () => {});\n',
      );
      const subTests: Test[] = [
        {
          name: "spawns",
          module: { file: "subprocess.fsh", path: subFile },
          index: 0,
          async: false,
          timeout: undefined,
          leaks: false,
        },
      ];
      let subStats = emptySimCacheStats();
      const subCode = await runTestsWithStats(
        running,
        bin,
        subTests,
        order,
        dir,
        opts,
        known,
        times,
        failing,
        savedSeeds,
        failingSeeds,
        subStats,
      );
      assert(subCode === 0, "excluded test should still run and pass");
      assert(
        subStats.hits === 0 && subStats.misses === 0 && subStats.writes === 0,
        "host-subprocess test must be excluded from sim cache",
      );

      // 11. Doc example `test.expect` is still checked on cache hit; changing it fails cleanly.
      const docBin = join(dir, "fake-doc-tests");
      const docCounter = join(dir, "doc-count.txt");
      writeCounterBinary(docBin, docCounter, 0, "doc-v1");
      const docMatchTests: Test[] = [
        {
          name: "doc example",
          module: { file: "pure.fsh", path: srcFile },
          index: 0,
          async: false,
          timeout: undefined,
          leaks: false,
          expect: ["seed=1 run=1"],
        },
      ];
      let docStats1 = emptySimCacheStats();
      const docCode1 = await runTestsWithStats(
        running,
        docBin,
        docMatchTests,
        order,
        dir,
        opts,
        known,
        times,
        failing,
        savedSeeds,
        failingSeeds,
        docStats1,
      );
      assert(docCode1 === 0, `matching doc expect should pass, got ${docCode1}`);
      assert(
        docStats1.hits === 0 && docStats1.misses === 1 && docStats1.writes === 1,
        "first doc example run should populate sim cache",
      );

      const docMismatchTests: Test[] = [
        {
          name: "doc example",
          module: { file: "pure.fsh", path: srcFile },
          index: 0,
          async: false,
          timeout: undefined,
          leaks: false,
          expect: ["something else"],
        },
      ];
      let docStats2 = emptySimCacheStats();
      let docFailing = new Set<usize>();
      const docCode2 = await runTestsWithStats(
        running,
        docBin,
        docMismatchTests,
        order,
        dir,
        opts,
        known,
        times,
        docFailing,
        savedSeeds,
        failingSeeds,
        docStats2,
      );
      assert(
        docCode2 === 1,
        `changed test.expect on cached entry must fail, got ${docCode2}`,
      );
      assert(
        docFailing.has(0),
        "changed test.expect failure must be recorded in failing set",
      );
      assert(
        readCount(docCounter) === 1,
        `cached stdout should be checked without re-running binary, got ${readCount(docCounter)}`,
      );
    } finally {
      removed(dir);
    }
  },
);
