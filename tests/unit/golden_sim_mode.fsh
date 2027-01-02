// Unit tests for `--sim` in `fishc build` (including `--sim --release` defining
// `-DFSH_SIM_ENABLED` for the runtime unit) and `// mode: sim` in `tests/run.fsh`.
import { spawnSync } from "std:child_process";
import { join } from "std:path";
import { flagsOf, helpOf } from "../../src/commands.fsh";
import {
  build,
  handleWorkerRequest,
  newWorkerCache,
  runtimeUnits,
} from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { hostTarget } from "../../src/target.fsh";
import type { WorkerRequest } from "../../src/worker.fsh";
import { runInputsOf } from "../goldencache.fsh";
import { workerRequestFromCliArgs } from "../goldenworker.fsh";
import type { Program } from "../harness.fsh";
import {
  fishcPath,
  removed,
  root,
  scratch,
  text,
  write,
} from "./support.fsh";

function envWith(extra: [string, string][]): { [name: string]: string } {
  let env: { [name: string]: string } = {};
  for (const [k, v] of Object.entries(process.env)) {
    if (k !== "FISH_SIM_SEED" && k !== "FISH_LEAKS") env[k] = v;
  }
  for (const [k, v] of extra) env[k] = v;
  return env;
}

test("fishc build exposes --sim and runtimeUnits defines -DFSH_SIM_ENABLED with -sim cache tag", () => {
  assert(flagsOf("build").includes("--sim"), "build flags should include --sim");
  const help = helpOf("build") ?? "";
  assert(help.includes("[--sim]"), `build help should mention [--sim]:\n${help}`);

  try {
    const releaseNoSim = runtimeUnits(
      [],
      true,
      false,
      hostTarget(),
      false,
      false,
      [],
      false,
    );
    assert(releaseNoSim.length > 0, "expected runtime unit for release build");
    assert(
      !releaseNoSim[0]!.name.includes("-sim"),
      `release runtime unit without sim should not be tagged -sim: ${releaseNoSim[0]!.name}`,
    );
    assert(
      !releaseNoSim[0]!.args.includes("-DFSH_SIM_ENABLED"),
      "release runtime unit without sim must not define -DFSH_SIM_ENABLED",
    );

    const releaseSim = runtimeUnits(
      [],
      true,
      false,
      hostTarget(),
      false,
      false,
      [],
      true,
    );
    assert(releaseSim.length > 0, "expected runtime unit for release+sim build");
    assert(
      releaseSim[0]!.name.includes("-sim"),
      `release runtime unit with sim should be tagged -sim: ${releaseSim[0]!.name}`,
    );
    assert(
      releaseSim[0]!.args.includes("-DFSH_SIM_ENABLED"),
      "release runtime unit with sim must define -DFSH_SIM_ENABLED",
    );
  } catch (e) {
    assert(false, `runtimeUnits threw: ${e.message}`);
  }
});

test("workerRequestFromCliArgs and runInputsOf handle --sim and // mode: sim", () => {
  const req = workerRequestFromCliArgs(
    "r1",
    ["fishc", "build", "case.fsh", "-o", "/tmp/out", "--release", "--sim"],
    "/tmp",
  );
  assert(req !== undefined, "workerRequestFromCliArgs should accept --sim");
  assert(req!.release === true, "release should be true");
  assert(req!.sim === true, "sim should be true");

  const plainReq = workerRequestFromCliArgs(
    "r2",
    ["fishc", "build", "case.fsh", "-o", "/tmp/out"],
    "/tmp",
  );
  assert(plainReq !== undefined, "plain build should map cleanly");
  assert(plainReq!.sim === undefined, "sim should be omitted when absent");

  const base: Program = {
    name: "timers.fsh > one",
    label: "one.fsh",
    file: "/tmp/one.fsh",
    src: "// expect: ok\nfunction main(): void {}\n",
    problem: "",
  };
  const simProg: Program = {
    ...base,
    src: "// mode: sim\n// expect: ok\nfunction main(): void {}\n",
  };
  assert(
    runInputsOf(base) !== runInputsOf(simProg),
    "runInputsOf must distinguish // mode: sim from plain runs",
  );
});

test(
  "release build with --sim defines -DFSH_SIM_ENABLED and advances sleep(5000) instantly under FISH_SIM_SEED=1",
  () => {
    const dir = scratch("fish-build-sim-release-");
    try {
      const file = join(dir, "sim_sleep.fsh");
      write(
        file,
        `import { enabled, now, seed } from "std:sim";
async function main(): Promise<void> {
  const before = now();
  await sleep(5000);
  const after = now();
  console.log("enabled", enabled(), "seed", seed(), "delta", after - before);
}
`,
      );
      const simBin = join(dir, "sim_sleep_release_sim");
      try {
        build(
          cachedSession(),
          file,
          simBin,
          true,
          "unwind",
          [],
          hostTarget(),
          false,
          false,
          false,
          true,
        );
      } catch (e) {
        assert(false, `release --sim build failed: ${e.message}`);
      }

      // Warm macOS dyld/AMFI on first execution, then time a warm execution.
      const warm = spawnSync(simBin, [], {
        cwd: dir,
        env: envWith([["FISH_SIM_SEED", "1"]]),
      });
      assert(
        warm.error === null && (warm.status ?? -1) === 0,
        `sim release warm run failed (code ${warm.status ?? -1}): ${text(warm.stderr)}`,
      );

      const started = performance.now();
      const timed = spawnSync(simBin, [], {
        cwd: dir,
        env: envWith([["FISH_SIM_SEED", "1"]]),
      });
      const elapsedMs = performance.now() - started;
      assert(
        timed.error === null && (timed.status ?? -1) === 0,
        `sim release timed run failed (code ${timed.status ?? -1}): ${text(timed.stderr)}`,
      );
      const out = text(timed.stdout).trim();
      assert(
        out === "enabled true seed 1 delta 5000",
        `unexpected output from release --sim binary: '${out}'`,
      );
      assert(
        elapsedMs < 100,
        `expected simulated sleep(5000) to finish in <100 ms, took ${elapsedMs.toFixed(1)} ms`,
      );

      // Verify worker path also honors release + sim.
      const workerBin = join(dir, "sim_sleep_worker");
      let workerCache = newWorkerCache();
      const workerReq: WorkerRequest = {
        id: "sim-rel-worker",
        command: "build",
        file,
        cwd: dir,
        out: workerBin,
        release: true,
        sim: true,
        colour: false,
      };
      const workerResp = handleWorkerRequest(workerReq, workerCache);
      assert(
        workerResp.exitCode === 0,
        `worker release+sim build failed: ${workerResp.stderr}`,
      );
      const workerRun = spawnSync(workerBin, [], {
        cwd: dir,
        env: envWith([["FISH_SIM_SEED", "1"]]),
      });
      assert(
        workerRun.error === null && (workerRun.status ?? -1) === 0,
        `worker release+sim run failed: ${text(workerRun.stderr)}`,
      );
      assert(
        text(workerRun.stdout).trim() === "enabled true seed 1 delta 5000",
        `unexpected worker binary output: '${text(workerRun.stdout).trim()}'`,
      );

      // Without --sim, a release build ignores FISH_SIM_SEED (opt-in guard).
      const probeFile = join(dir, "sim_probe.fsh");
      write(
        probeFile,
        `import { enabled, seed } from "std:sim";
function main(): void {
  console.log("enabled", enabled(), "seed", seed());
}
`,
      );
      const plainReleaseBin = join(dir, "sim_probe_plain_release");
      try {
        build(
          cachedSession(),
          probeFile,
          plainReleaseBin,
          true,
          "unwind",
          [],
          hostTarget(),
          false,
          false,
          false,
          false,
        );
      } catch (e) {
        assert(false, `plain release build failed: ${e.message}`);
      }
      const plainRun = spawnSync(plainReleaseBin, [], {
        cwd: dir,
        env: envWith([["FISH_SIM_SEED", "1"]]),
      });
      assert(
        plainRun.error === null && (plainRun.status ?? -1) === 0,
        `plain release run failed: ${text(plainRun.stderr)}`,
      );
      assert(
        text(plainRun.stdout).trim() === "enabled false seed 0",
        `plain release build should ignore FISH_SIM_SEED, got: '${text(plainRun.stdout).trim()}'`,
      );
    } finally {
      removed(dir);
    }
  },
  { timeout: 120_000 },
);

test(
  "tests/run.fsh honors // mode: sim on annotated timer golden programs",
  () => {
    const repo = root();
    const runner = join(repo, "tests", "run.fsh");
    const fc = fishcPath();
    const started = performance.now();
    const run = spawnSync(
      fc,
      [
        "run",
        runner,
        "--",
        "--fishc",
        fc,
        "--no-cache",
        "runs_past_the_default_limit",
      ],
      { cwd: repo },
    );
    const elapsedMs = performance.now() - started;
    assert(
      run.error === null,
      `failed to invoke tests/run.fsh: ${run.error?.message ?? ""}`,
    );
    const out = text(run.stdout);
    const err = text(run.stderr);
    assert(
      (run.status ?? -1) === 0,
      `tests/run.fsh failed on runs_past_the_default_limit (code ${run.status ?? -1}):\nstdout:\n${out}\nstderr:\n${err}`,
    );
    assert(
      out.includes("1 pass") && out.includes("1 sim"),
      `expected summary with '1 pass' and '1 sim', got:\n${out}`,
    );
    // runs_past_the_default_limit sleeps 11,000 ms natively; under // mode: sim it must finish well under 11s
    // (including compiling run.fsh + building the case).
    assert(
      elapsedMs < 10_000,
      `expected runs_past_the_default_limit under // mode: sim to avoid 11s sleep, took ${elapsedMs.toFixed(0)} ms`,
    );
  },
  { timeout: 120_000 },
);
