import { readFileSync } from "std:fs";
import { join } from "std:path";
import { flagsOf } from "../../src/commands.fsh";
import type { HotPatchSnapshot } from "../../src/hotpatch.fsh";
import { liveEligible, LiveTestProcess } from "../../src/livetest.fsh";
import {
  buildLiveTestImage,
  compileLiveTestPatch,
  type LiveTestImageBuild,
  type LiveTestPatchResult,
} from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { runDefaults, type Test } from "../../src/tests.fsh";
import { removed, scratch, write } from "./support.fsh";

function buildOrFail(
  dir: string,
  files: Ref<string[]>,
  out: string,
): LiveTestImageBuild throws Error {
  try {
    return buildLiveTestImage(cachedSession(), dir, files, out, false);
  } catch (e) {
    throw new Error(
      `buildLiveTestImage failed: ${(e as { message: string }).message}`,
    );
  }
}

function patchOrFail(
  dir: string,
  files: Ref<string[]>,
  prevTests: Ref<Test[]>,
  prevSnapshot: Ref<HotPatchSnapshot>,
  patchDir: string,
  patchSeq: usize,
): LiveTestPatchResult throws Error {
  try {
    return compileLiveTestPatch(
      cachedSession(),
      dir,
      files,
      prevTests,
      prevSnapshot,
      patchDir,
      patchSeq,
      false,
    );
  } catch (e) {
    throw new Error(
      `compileLiveTestPatch failed: ${(e as { message: string }).message}`,
    );
  }
}

async function startOrFail(
  binFile: string,
  dir: string,
): Promise<LiveTestProcess> throws Error {
  try {
    return await LiveTestProcess.start(binFile, dir);
  } catch (e) {
    throw new Error(
      `LiveTestProcess.start failed: ${(e as { message: string }).message}`,
    );
  }
}

test("live test flag is registered and eligibility gates async and release suites", () => {
  const testFlags = flagsOf("test");
  assert(testFlags.includes("--live"), "fishc test should expose --live flag");

  const defaults = runDefaults();
  const syncTest: Test = {
    name: "sync one",
    module: { file: "a.fsh", path: "/tmp/a.fsh" },
    index: 0,
    async: false,
    timeout: undefined,
    leaks: true,
  };
  const asyncTest: Test = {
    name: "async one",
    module: { file: "a.fsh", path: "/tmp/a.fsh" },
    index: 1,
    async: true,
    timeout: undefined,
    leaks: true,
  };
  if (process.platform !== "win32") {
    assert(
      liveEligible([syncTest.clone()], false, defaults),
      "sync dev suite should be live-eligible on POSIX",
    );
  }
  assert(
    !liveEligible([syncTest.clone()], true, defaults),
    "release suite should not be live-eligible",
  );
  assert(
    !liveEligible([syncTest.clone(), asyncTest], false, defaults),
    "suite with async test should not be live-eligible",
  );

  let withBail = runDefaults();
  withBail.bail = true;
  assert(
    !liveEligible([syncTest.clone()], false, withBail),
    "--bail should disable live image",
  );

  let withRepeat = runDefaults();
  withRepeat.repeat = 3;
  assert(
    !liveEligible([syncTest.clone()], false, withRepeat),
    "--repeat > 1 should disable live image",
  );

  let withShuffle = runDefaults();
  withShuffle.shuffle = 42 as u64;
  assert(
    !liveEligible([syncTest.clone()], false, withShuffle),
    "--shuffle should disable live image",
  );

  let withSeed = runDefaults();
  withSeed.propSeed = 7 as u64;
  assert(
    !liveEligible([syncTest], false, withSeed),
    "--seed should disable live image",
  );
});

test("live harness source uses _exit, redirects child stdin to /dev/null, and rejects patched <= 0", () => {
  let src = "";
  try {
    src = readFileSync(
      join(process.cwd(), "..", "..", "src", "livetest.fsh"),
      "utf8",
    );
  } catch (e) {
    throw new Error(`readFileSync failed: ${(e as { message: string }).message}`);
  }
  assert(src.includes("_exit(exitCode)"), "forked child should exit via _exit");
  assert(
    src.includes('open(cString("/dev/null")') && src.includes("dup2(devNull, 0"),
    "forked child should redirect stdin fd 0 to /dev/null",
  );
  assert(
    src.includes("if (patched <= 0)"),
    "patch handler should reject patched <= 0",
  );
});

test(
  "callback function-value edit triggers conservative test selection without skipping caller",
  () => {
    if (process.platform === "win32") return;
    const dir = scratch("fish-livetest-cb-");
    const cbFile = join(dir, "cb.fsh");
    const suiteFile = join(dir, "suite.fsh");
    const binFile = join(dir, "tests-bin");
    try {
      write(
        join(dir, "fish.toml"),
        '[package]\nname = "live-cb"\nversion = "0.1.0"\n',
      );
      write(
        cbFile,
        [
          "export function transform(x: i64): i64 { return x + 1; }",
          "export function apply(f: (n: i64) => i64, v: i64): i64 { return f(v); }",
        ].join("\n"),
      );
      write(
        suiteFile,
        [
          'import { apply, transform } from "./cb.fsh";',
          'test("uses callback", () => { assert(apply(transform, 5) === 6, "cb"); });',
          'test("independent", () => { assert(1 + 1 === 2, "indep"); });',
        ].join("\n"),
      );

      const built = buildOrFail(dir, [suiteFile], binFile);
      assert(built.live && built.snapshot !== undefined, "expected live build");

      write(
        cbFile,
        [
          "export function transform(x: i64): i64 { return x + 2; }",
          "export function apply(f: (n: i64) => i64, v: i64): i64 { return f(v); }",
        ].join("\n"),
      );
      const patched = patchOrFail(
        dir,
        [suiteFile],
        built.tests,
        built.snapshot!,
        dir,
        1,
      );
      assert(
        patched.kind === "patched",
        `expected patched decision, got ${patched.kind}`,
      );
      if (patched.kind === "patched") {
        assert(
          patched.affected.all,
          "callback/function-value edit should fall back conservatively to all tests",
        );
        assert(
          patched.affected.indices.includes(0),
          "calling test must not be skipped",
        );
      }
    } finally {
      removed(dir);
    }
  },
  { timeout: 180_000 },
);

test(
  "affected-test selection picks only tests reaching changed helper and falls back on signature change",
  () => {
    if (process.platform === "win32") return;
    const dir = scratch("fish-livetest-select-");
    const helpersFile = join(dir, "helpers.fsh");
    const suiteFile = join(dir, "suite.fsh");
    const binFile = join(dir, "tests-bin");
    try {
      write(join(dir, "fish.toml"), '[package]\nname = "live-select"\nversion = "0.1.0"\n');
      write(
        helpersFile,
        [
          "export function helperA(x: i64): i64 { return x + 10; }",
          "export function helperB(x: i64): i64 { return x * 3; }",
        ].join("\n"),
      );
      write(
        suiteFile,
        [
          'import { helperA, helperB } from "./helpers.fsh";',
          'test("testA", () => { assert(helperA(5) === 15, "helperA"); });',
          'test("testB", () => { assert(helperB(5) === 15, "helperB"); });',
        ].join("\n"),
      );

      const built = buildOrFail(dir, [suiteFile], binFile);
      assert(built.live, "expected live test image to be built");
      assert(
        built.tests.length === 2,
        `expected 2 tests, got ${built.tests.length}`,
      );
      assert(built.snapshot !== undefined, "expected hot-patch snapshot");

      // Body-only edit to helperA should affect only testA, not testB.
      write(
        helpersFile,
        [
          "export function helperA(x: i64): i64 { return x + 20; }",
          "export function helperB(x: i64): i64 { return x * 3; }",
        ].join("\n"),
      );
      const patched = patchOrFail(
        dir,
        [suiteFile],
        built.tests,
        built.snapshot!,
        dir,
        1,
      );
      assert(
        patched.kind === "patched",
        `expected patch decision, got ${patched.kind}`,
      );
      if (patched.kind === "patched") {
        assert(
          patched.names.includes("helperA"),
          `expected helperA in changed names, got ${JSON.stringify(patched.names)}`,
        );
        assert(
          !patched.affected.all,
          "expected localized affected-test selection",
        );
        assert(
          patched.affected.indices.length === 1,
          `expected 1 affected test, got ${patched.affected.indices.length}`,
        );
        const picked: Ref<Test> = built.tests[patched.affected.indices[0]!]!;
        assert(
          picked.name === "testA",
          `expected testA to be selected, got ${picked.name}`,
        );
      }

      // Signature change on helperA should trigger full rebuild fallback.
      write(
        helpersFile,
        [
          "export function helperA(x: i64, y: i64): i64 { return x + y; }",
          "export function helperB(x: i64): i64 { return x * 3; }",
        ].join("\n"),
      );
      write(
        suiteFile,
        [
          'import { helperA, helperB } from "./helpers.fsh";',
          'test("testA", () => { assert(helperA(5, 10) === 15, "helperA"); });',
          'test("testB", () => { assert(helperB(5) === 15, "helperB"); });',
        ].join("\n"),
      );
      const sigRes = patchOrFail(
        dir,
        [suiteFile],
        built.tests,
        built.snapshot!,
        dir,
        2,
      );
      assert(
        sigRes.kind === "restart",
        `expected restart on signature change, got ${sigRes.kind}`,
      );
      if (sigRes.kind === "restart") {
        assert(
          sigRes.reason.includes("signature"),
          `expected signature restart reason, got ${sigRes.reason}`,
        );
      }
    } finally {
      removed(dir);
    }
  },
  { timeout: 180_000 },
);

test(
  "live test image applies hot patches in-process with same PID and isolates forked runs",
  async () => {
    if (process.platform === "win32") return;
    const dir = scratch("fish-livetest-e2e-");
    const mathFile = join(dir, "math.fsh");
    const suiteFile = join(dir, "suite.fsh");
    const binFile = join(dir, "tests-bin");
    try {
      write(join(dir, "fish.toml"), '[package]\nname = "live-e2e"\nversion = "0.1.0"\n');
      write(
        mathFile,
        [
          "export const counter = new Atomic(0);",
          "export function computeA(x: i64): i64 { return x * 2 + 1; }",
          "export function computeB(x: i64): i64 { return x * 3; }",
        ].join("\n"),
      );
      write(
        suiteFile,
        [
          'import { computeA, computeB, counter } from "./math.fsh";',
          'test("testA", () => {',
          '  assert(computeA(10) === 21, "computeA(10) must be 21");',
          "});",
          'test("testB", () => {',
          "  const prev = counter.add(1);",
          '  assert(prev === 0, "forked child must see clean global state");',
          '  assert(computeB(10) === 30, "computeB(10) must be 30");',
          "});",
        ].join("\n"),
      );

      const built = buildOrFail(dir, [suiteFile], binFile);
      assert(built.live, "expected live test image");
      assert(built.tests.length === 2, "expected 2 tests");
      assert(built.snapshot !== undefined, "expected snapshot");

      let proc = await startOrFail(binFile, dir);
      try {
        const initialPid = proc.pid();

        // 1. Run both tests initially: both should pass.
        const bothIdx: usize[] = [0, 1];
        const run1 = await proc.run(bothIdx, 30_000, "", false);
        assert(run1.ok, `initial run failed: ${run1.error ?? ""}`);
        assert(run1.pid === initialPid, `expected pid ${initialPid}, got ${run1.pid}`);
        assert(
          run1.results !== undefined && run1.results!.length === 2,
          "expected 2 test results",
        );
        assert(
          run1.results![0]!.code === 0 && run1.results![1]!.code === 0,
          `expected both tests to pass, got codes ${run1.results![0]!.code}, ${run1.results![1]!.code}`,
        );

        // 2. Edit computeA to break testA, compile patch dylib, and apply in the SAME live process.
        write(
          mathFile,
          [
            "export const counter = new Atomic(0);",
            "export function computeA(x: i64): i64 { return x * 2 + 99; }",
            "export function computeB(x: i64): i64 { return x * 3; }",
          ].join("\n"),
        );
        const patch1 = patchOrFail(
          dir,
          [suiteFile],
          built.tests,
          built.snapshot!,
          dir,
          1,
        );
        assert(
          patch1.kind === "patched",
          `expected patch1 to be patched, got ${patch1.kind}`,
        );
        if (patch1.kind === "patched") {
          assert(
            patch1.affected.indices.length === 1 &&
              patch1.affected.indices[0]! === 0,
            `expected only testA (0) affected, got ${JSON.stringify(patch1.affected.indices)}`,
          );
          const run2 = await proc.patch(
            patch1.library,
            patch1.affected.indices,
            30_000,
            "",
            false,
          );
          assert(run2.ok, `patch1 apply failed: ${run2.error ?? ""}`);
          assert(
            run2.pid === initialPid,
            `expected same PID ${initialPid} after patch1, got ${run2.pid}`,
          );
          assert(
            (run2.patched ?? 0) >= 1,
            `expected >=1 patched slot, got ${run2.patched ?? 0}`,
          );
          assert(
            run2.results !== undefined && run2.results!.length === 1,
            "expected 1 affected test result",
          );
          assert(
            run2.results![0]!.index === 0 && run2.results![0]!.code !== 0,
            `expected testA to fail after breaking edit, got code ${run2.results![0]!.code}`,
          );

          // 3. Edit computeA back to pass, compile second patch, apply in the SAME live process.
          write(
            mathFile,
            [
              "export const counter = new Atomic(0);",
              "export function computeA(x: i64): i64 { return x * 2 + 1; }",
              "export function computeB(x: i64): i64 { return x * 3; }",
            ].join("\n"),
          );
          const patch2 = patchOrFail(
            dir,
            [suiteFile],
            built.tests,
            patch1.snapshot,
            dir,
            2,
          );
          assert(
            patch2.kind === "patched",
            `expected patch2 to be patched, got ${patch2.kind}`,
          );
          if (patch2.kind === "patched") {
            const run3 = await proc.patch(
              patch2.library,
              patch2.affected.indices,
              30_000,
              "",
              false,
            );
            assert(run3.ok, `patch2 apply failed: ${run3.error ?? ""}`);
            assert(
              run3.pid === initialPid,
              `expected same PID ${initialPid} after patch2, got ${run3.pid}`,
            );
            assert(
              run3.results !== undefined &&
                run3.results!.length === 1 &&
                run3.results![0]!.code === 0,
              `expected testA to pass after fixing edit, got code ${run3.results !== undefined && run3.results!.length > 0 ? run3.results![0]!.code : -1}`,
            );
          }
        }

        // 4. Re-running testB in the same live process still observes clean Atomic(0) via fork().
        const bIdx: usize[] = [1];
        const run4 = await proc.run(bIdx, 30_000, "", false);
        assert(run4.ok, `run4 failed: ${run4.error ?? ""}`);
        assert(run4.pid === initialPid, "expected same PID on run4");
        assert(
          run4.results !== undefined &&
            run4.results!.length === 1 &&
            run4.results![0]!.code === 0,
          `expected testB to see clean global state via fork, got code ${run4.results !== undefined && run4.results!.length > 0 ? run4.results![0]!.code : -1}`,
        );
      } finally {
        await proc.quit();
      }
    } finally {
      removed(dir);
    }
  },
  { timeout: 240_000 },
);
