// Unit tests for saving simulation seeds in the test cache and replaying them under --failed.
import { chmodSync, mkdirSync, rmSync } from "std:fs";
import { dirname, join } from "std:path";
import {
  cachePath,
  keepFailed,
  parseSimSeed,
  readFailed,
  type TestKey,
} from "../../src/testcache.fsh";
import {
  runDefaults,
  runTests,
  simReproduceCommand,
  type Outcome,
  type Test,
} from "../../src/tests.fsh";
import { read, removed, same, scratch, write } from "./support.fsh";

test("parseSimSeed accepts full u64 range and rejects invalid or overflowing strings", () => {
  assert(parseSimSeed("0") === (0 as u64), "0");
  assert(parseSimSeed("42") === (42 as u64), "42");
  const maxU64: u64 = (1844674407370955161 as u64) * (10 as u64) + (5 as u64);
  assert(parseSimSeed("18446744073709551615") === maxU64, "u64 max");
  assert(parseSimSeed("18446744073709551616") === undefined, "u64 max + 1");
  assert(parseSimSeed("") === undefined, "empty");
  assert(parseSimSeed("-1") === undefined, "negative");
  assert(parseSimSeed("12a") === undefined, "non-digit");
  assert(
    parseSimSeed("999999999999999999999") === undefined,
    "too many digits",
  );
});

test("test cache reads legacy failed entries without seeds and round-trips saved seeds", () => {
  const dir = scratch("fish-testcache-sim-");
  let path = "";
  try {
    path = cachePath(dir);
    mkdirSync(dirname(path), { recursive: true });
    // Legacy cache entry written before simulation seeds were stored.
    write(
      path,
      '{"times":[{"file":"src/main.fsh","ms":12.5}],"failed":[{"file":"src/main.fsh","name":"legacy fail"}]}',
    );
    const legacy = readFailed(dir);
    assert(
      legacy.length === 1,
      `expected 1 legacy entry, got ${legacy.length}`,
    );
    same(legacy[0]!.file, "src/main.fsh", "legacy file");
    same(legacy[0]!.name, "legacy fail", "legacy name");
    assert(legacy[0]!.seed === undefined, "legacy entry has no seed");

    // Save both a seeded simulation failure (with u64 max) and a plain failure.
    const entries: TestKey[] = [
      {
        file: "src/race.fsh",
        name: "concurrent race",
        seed: "18446744073709551615",
      },
      { file: "src/plain.fsh", name: "plain fail" },
    ];
    keepFailed(dir, entries);
    const loaded = readFailed(dir);
    assert(loaded.length === 2, `expected 2 entries, got ${loaded.length}`);
    same(loaded[0]!.file, "src/race.fsh", "seeded file");
    same(loaded[0]!.name, "concurrent race", "seeded name");
    same(loaded[0]!.seed ?? "", "18446744073709551615", "seeded u64 max");
    same(loaded[1]!.file, "src/plain.fsh", "plain file");
    same(loaded[1]!.name, "plain fail", "plain name");
    assert(loaded[1]!.seed === undefined, "plain entry has no seed");

    // Raw JSON preserves full 64-bit seed as a string.
    const raw = read(path);
    assert(
      raw.includes('"seed":"18446744073709551615"'),
      `expected 64-bit seed string in cache JSON: ${raw}`,
    );

    // Clearing failures removes saved seeds too.
    const none: TestKey[] = [];
    keepFailed(dir, none);
    assert(readFailed(dir).length === 0, "cleared cache is empty");
  } catch (e) {
    assert(false, `cache test threw: ${e.message}`);
  } finally {
    if (path !== "") {
      try {
        rmSync(path, { force: true });
      } catch (_e) {}
    }
    removed(dir);
  }
});

test("simReproduceCommand formats exact fishc test --sim --seed command with safe shell quoting", () => {
  same(
    simReproduceCommand(7 as u64, "concurrent order race"),
    "fishc test --sim --seed 7 'concurrent order race'",
    "basic reproduce command",
  );
  const maxU64: u64 = (1844674407370955161 as u64) * (10 as u64) + (5 as u64);
  same(
    simReproduceCommand(
      maxU64,
      "handles $HOME, `id`, $(uname) and 'quotes'",
    ),
    "fishc test --sim --seed 18446744073709551615 'handles $HOME, `id`, $(uname) and '\\''quotes'\\'''",
    "shell metacharacters and single quotes",
  );
});

test(
  "runTests records failing sim seeds, replays them via savedSeeds, and clears once fixed",
  async () => {
    const dir = scratch("fish-runtests-sim-");
    const bin = join(dir, "fake-tests");
    const seenFile = join(dir, "seen-seeds.txt");
    const fixedFile = join(dir, "fixed");
    try {
      // Fake test harness binary: records FISH_SIM_SEED and fails on seed 7 unless `fixed` exists.
      write(
        bin,
        [
          "#!/bin/sh",
          `echo "$1:$FISH_SIM_SEED" >> ${JSON.stringify(seenFile)}`,
          `if [ "$FISH_SIM_SEED" = "7" ] && [ ! -f ${JSON.stringify(fixedFile)} ]; then`,
          '  echo "race failed on seed 7"',
          "  exit 1",
          "fi",
          "exit 0",
          "",
        ].join("\n"),
      );
      chmodSync(bin, 0o755);

      const tests: Test[] = [
        {
          name: "concurrent race",
          module: { file: "src/race.fsh", path: join(dir, "src/race.fsh") },
          index: 0,
          async: false,
          timeout: undefined,
          leaks: false,
        },
      ];
      const first: usize[] = [0];
      const known = new Map<usize, Outcome>();

      // 1. Run under --sim --seed 6 --seeds 3: seed 6 passes, seed 7 fails, seed 8 passes.
      let simOpts = runDefaults();
      simOpts.sim = true;
      simOpts.seed = 6 as u64;
      simOpts.seeds = 3;
      simOpts.jobs = 1;
      simOpts.quiet = true;
      let running = new Set<i32>();
      let times = new Map<string, f64>();
      let failing = new Set<usize>();
      let savedSeeds = new Map<usize, u64>();
      let failingSeeds = new Map<usize, u64>();
      const simCode = await runTests(
        running,
        bin,
        tests,
        first,
        dir,
        simOpts,
        known,
        times,
        failing,
        savedSeeds,
        failingSeeds,
      );
      assert(simCode === 1, `expected sim run to fail, got ${simCode}`);
      assert(failing.has(0), "test 0 recorded as failing");
      assert(
        failingSeeds.get(0) === (7 as u64),
        `expected failing seed 7, got ${failingSeeds.get(0) ?? (0 as u64)}`,
      );

      // 2. Replay under --failed (without --sim) using savedSeeds: runs with FISH_SIM_SEED=7 and fails.
      write(seenFile, "");
      let replayOpts = runDefaults();
      replayOpts.failed = true;
      replayOpts.jobs = 1;
      replayOpts.quiet = true;
      let replaySaved = new Map<usize, u64>();
      replaySaved.set(0, failingSeeds.get(0)!);
      let replayFailing = new Set<usize>();
      let replayFailingSeeds = new Map<usize, u64>();
      const replayCode = await runTests(
        running,
        bin,
        tests,
        first,
        dir,
        replayOpts,
        known,
        times,
        replayFailing,
        replaySaved,
        replayFailingSeeds,
      );
      assert(replayCode === 1, `expected replay to fail, got ${replayCode}`);
      same(read(seenFile).trim(), "0:7", "replay ran with FISH_SIM_SEED=7");
      assert(
        replayFailingSeeds.get(0) === (7 as u64),
        "replay kept failing seed 7",
      );

      // 3. Fix the test and replay again: runs with FISH_SIM_SEED=7, passes, and leaves no failing seed.
      write(fixedFile, "ok\n");
      write(seenFile, "");
      let fixedFailing = new Set<usize>();
      let fixedFailingSeeds = new Map<usize, u64>();
      const fixedCode = await runTests(
        running,
        bin,
        tests,
        first,
        dir,
        replayOpts,
        known,
        times,
        fixedFailing,
        replaySaved,
        fixedFailingSeeds,
      );
      assert(
        fixedCode === 0,
        `expected fixed replay to pass, got ${fixedCode}`,
      );
      same(
        read(seenFile).trim(),
        "0:7",
        "fixed replay still ran with FISH_SIM_SEED=7",
      );
      assert(fixedFailing.size === 0, "no failing tests after fix");
      assert(fixedFailingSeeds.size === 0, "no failing seeds after fix");
    } catch (e) {
      assert(false, `runTests sim replay threw: ${e.message}`);
    } finally {
      removed(dir);
    }
  },
  { timeout: 30_000 },
);
