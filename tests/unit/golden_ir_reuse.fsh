// IR + runtime-hash keyed reuse in the golden build cache and runner.
import { spawnSync } from "std:child_process";
import {
  chmodSync,
  copyFileSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { tmpdir } from "std:os";
import { dirname, join } from "std:path";
import {
  compilerRuntimeHash,
  contentHash,
  irKey,
  keepIr,
  keptIr,
  runInputsOf,
  runtimeHash,
} from "../goldencache.fsh";
import type { Outcome, Program } from "../harness.fsh";
import { fishcPath } from "./support.fsh";

const RUN_OK: Outcome = {
  failed: false,
  printed: "",
  warnings: [],
  notes: [],
  stdout: "42\n",
  stderr: "",
  exitCode: 0,
  signal: "",
  timedOut: false,
};

function sampleProgram(src: string): Program {
  return {
    name: "sample.fsh",
    label: "sample.fsh",
    file: "/tmp/sample.fsh",
    src,
    problem: "",
  };
}

test("irKey changes with IR, runtime hash, build flags, target and run inputs", () => {
  const ir = "define i32 @main() { ret i32 0 }\n";
  const rt = "rt-hash-v1";
  const flags = ["build", "sample.fsh"];
  const target = "darwin-arm64\0clang 17";
  const runIn = runInputsOf(sampleProgram("function main(): void {}"));
  const base = irKey(ir, rt, flags, target, runIn);

  assert(
    irKey(ir, rt, flags, target, runIn) === base,
    "identical inputs produce the same key",
  );
  assert(
    irKey(ir + "; changed\n", rt, flags, target, runIn) !== base,
    "different IR misses",
  );
  assert(
    irKey(ir, "rt-hash-v2", flags, target, runIn) !== base,
    "different runtime hash misses",
  );
  assert(
    irKey(ir, rt, ["build", "sample.fsh", "--release"], target, runIn) !== base,
    "different build flags miss",
  );
  assert(
    irKey(ir, rt, flags, "linux-x64\0clang 17", runIn) !== base,
    "different target misses",
  );
  const withArg = runInputsOf(
    sampleProgram('// args: "hello"\nfunction main(): void {}'),
  );
  assert(
    irKey(ir, rt, flags, target, withArg) !== base,
    "different run inputs miss",
  );
});

test("keepIr and keptIr round-trip atomically and reject mismatched metadata", () => {
  try {
    const dir = mkdtempSync(join(tmpdir(), "fishc-ir-cache-"));
    const bin = join(dir, "sample");
    writeFileSync(bin, "fake-binary");
    const p = sampleProgram("function main(): void {}");
    const ir = "define i32 @main() { ret i32 0 }\n";
    const irHash = contentHash(ir);
    const rtHash = "rt-hash-v1";
    const flags = ["build", "sample.fsh"];
    const target = "darwin-arm64\0clang 17";
    const runIn = runInputsOf(p);
    const entry = join(dir, irKey(ir, rtHash, flags, target, runIn));

    assert(
      keptIr(entry, irHash, rtHash, flags, target, runIn) === undefined,
      "empty entry misses",
    );

    const stored = keepIr(
      entry,
      irHash,
      rtHash,
      flags,
      target,
      runIn,
      "warn: example\n",
      RUN_OK,
      bin,
      p,
    );
    assert(stored, "keepIr stores the entry");

    const hit = keptIr(entry, irHash, rtHash, flags, target, runIn);
    assert(hit !== undefined, "exact match hits");
    assert(hit!.stdout === "42\n", "stdout round-trips");
    assert(hit!.stderr === "", "stderr round-trips");
    assert(hit!.exitCode === 0, "exitCode round-trips");
    assert(hit!.irHash === irHash, "irHash round-trips");
    assert(hit!.runtimeHash === rtHash, "runtimeHash round-trips");
    assert(hit!.binaryPath !== "" && existsSync(hit!.binaryPath), "binary kept");
    assert(
      readFileSync(hit!.binaryPath, "utf8") === "fake-binary",
      "kept binary bytes match",
    );

    assert(
      keptIr(entry, contentHash(ir + "\n"), rtHash, flags, target, runIn) ===
        undefined,
      "mismatched irHash misses",
    );
    assert(
      keptIr(entry, irHash, "rt-hash-v2", flags, target, runIn) === undefined,
      "mismatched runtimeHash misses",
    );
    assert(
      keptIr(
        entry,
        irHash,
        rtHash,
        ["build", "sample.fsh", "--release"],
        target,
        runIn,
      ) === undefined,
      "mismatched buildFlags miss",
    );
    assert(
      keptIr(entry, irHash, rtHash, flags, "other-target", runIn) === undefined,
      "mismatched target misses",
    );
    assert(
      keptIr(entry, irHash, rtHash, flags, target, "other-inputs") ===
        undefined,
      "mismatched runInputs miss",
    );

    // A second concurrent writer to the same entry does not corrupt the first winner.
    const dup = keepIr(
      entry,
      irHash,
      rtHash,
      flags,
      target,
      runIn,
      "",
      { ...RUN_OK, stdout: "99\n" },
      bin,
      p,
    );
    assert(!dup, "duplicate writer loses cleanly");
    const afterDup = keptIr(entry, irHash, rtHash, flags, target, runIn);
    assert(
      afterDup !== undefined && afterDup!.stdout === "42\n",
      "first winner stays intact",
    );

    // Timed-out runs are never kept.
    const slowEntry = join(dir, "slow");
    const keptSlow = keepIr(
      slowEntry,
      irHash,
      rtHash,
      flags,
      target,
      runIn,
      "",
      { ...RUN_OK, timedOut: true },
      bin,
      p,
    );
    assert(!keptSlow, "timed-out run is not kept");
    assert(
      keptIr(slowEntry, irHash, rtHash, flags, target, runIn) === undefined,
      "timed-out entry is absent",
    );

    rmSync(dir, { recursive: true, force: true });
  } catch (e) {
    assert(false, e.message);
  }
});

test("runtimeHash changes when runtime sources change and is empty when absent", () => {
  try {
    const dir = mkdtempSync(join(tmpdir(), "fishc-rthash-"));
    assert(runtimeHash(dir) === "", "absent src/runtime yields empty hash");
    mkdirSync(join(dir, "src", "runtime"), { recursive: true });
    writeFileSync(join(dir, "src", "runtime", "prelude.c"), "int x = 1;\n");
    writeFileSync(join(dir, "src", "native.fsh"), "export const NATIVE = '';\n");
    const h1 = runtimeHash(dir);
    assert(h1 !== "", "present src/runtime yields non-empty hash");

    writeFileSync(join(dir, "src", "runtime", "prelude.c"), "int x = 2;\n");
    const h2 = runtimeHash(dir);
    assert(h2 !== h1, "editing a C runtime file changes runtimeHash");

    writeFileSync(
      join(dir, "src", "native.fsh"),
      "export const NATIVE = 'v2';\n",
    );
    const h3 = runtimeHash(dir);
    assert(h3 !== h2, "editing src/native.fsh changes runtimeHash");

    rmSync(dir, { recursive: true, force: true });
  } catch (e) {
    assert(false, e.message);
  }
});

test("changing fish.toml invalidates runInputsOf and irKey for directory programs", () => {
  try {
    const dir = mkdtempSync(join(tmpdir(), "fishc-ir-manifest-"));
    const progDir = join(dir, "manifest_links");
    mkdirSync(progDir, { recursive: true });
    const mainFile = join(progDir, "main.fsh");
    const manifest = join(progDir, "fish.toml");
    writeFileSync(mainFile, "function main(): void {}\n");
    writeFileSync(manifest, 'name = "manifest_links"\nlinks = ["m"]\n');

    const p: Program = {
      name: "manifest_links",
      label: "manifest_links",
      file: mainFile,
      src: "function main(): void {}\n",
      problem: "",
    };
    const ir = "define i32 @main() { ret i32 0 }\n";
    const rt = "rt-v1";
    const flags = ["build", "main.fsh"];
    const target = "darwin-arm64\0clang 17";

    const in1 = runInputsOf(p);
    const key1 = irKey(ir, rt, flags, target, in1);

    writeFileSync(manifest, 'name = "manifest_links"\nlinks = ["m", "z"]\n');
    const in2 = runInputsOf(p);
    const key2 = irKey(ir, rt, flags, target, in2);

    rmSync(dir, { recursive: true, force: true });
    assert(in1 !== in2, "fish.toml edit changes runInputsOf");
    assert(key1 !== key2, "fish.toml edit invalidates irKey");
  } catch (e) {
    assert(false, e.message);
  }
});

test("compilerRuntimeHash uses --runtime-hash when supported and falls back to binary hash", () => {
  try {
    const dir = mkdtempSync(join(tmpdir(), "fishc-rthash-cli-"));
    const digest =
      "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
    const modern = join(dir, "fishc-modern");
    writeFileSync(modern, `#!/bin/sh\necho "${digest}"\n`);
    chmodSync(modern, 0o755);

    const hModern = compilerRuntimeHash(modern);
    assert(
      hModern === digest,
      `expected --runtime-hash digest, got: ${hModern}`,
    );

    const legacy1 = join(dir, "fishc-legacy-1");
    writeFileSync(legacy1, "#!/bin/sh\nexit 1\n# v1\n");
    chmodSync(legacy1, 0o755);

    const legacy2 = join(dir, "fishc-legacy-2");
    writeFileSync(legacy2, "#!/bin/sh\nexit 1\n# v2\n");
    chmodSync(legacy2, 0o755);

    const hLegacy1 = compilerRuntimeHash(legacy1);
    const hLegacy2 = compilerRuntimeHash(legacy2);
    rmSync(dir, { recursive: true, force: true });

    assert(
      hLegacy1.startsWith("bin:") && hLegacy1.length === 68,
      `expected bin:<sha256> fallback, got: ${hLegacy1}`,
    );
    assert(
      hLegacy1 !== hLegacy2,
      "different legacy binaries produce distinct fallback hashes",
    );
  } catch (e) {
    assert(false, e.message);
  }
});

test("end-to-end golden runner reuses IR across different fishc binaries and respects --no-cache", () => {
  try {
    const repo = dirname(dirname(import.meta.dir));
    const compiler = fishcPath();
    const dir = mkdtempSync(join(tmpdir(), "fishc-ir-e2e-"));
    const cacheDir = join(dir, "cache");
    const runnerBin = join(dir, "runner");
    const fishcA = join(dir, "fishc-a");
    const fishcB = join(dir, "fishc-b");
    copyFileSync(compiler, fishcA);
    copyFileSync(compiler, fishcB);

    const buildRunner = spawnSync(
      compiler,
      ["build", join(repo, "tests", "run.fsh"), "-o", runnerBin],
      { cwd: repo },
    );
    assert(
      (buildRunner.status ?? -1) === 0,
      `failed to build tests/run.fsh: ${new TextDecoder().decode(buildRunner.stderr)}`,
    );

    let env: { [name: string]: string } = {};
    for (const [k, v] of Object.entries(process.env)) env[k] = v;
    env["FISH_CACHE_DIR"] = cacheDir;

    const decoder = new TextDecoder();

    // Run 1: cold cache with fishc-a -> built.
    const r1 = spawnSync(runnerBin, ["--fishc", fishcA, "arithmetic.fsh"], {
      cwd: repo,
      env: env.clone(),
    });
    const out1 = decoder.decode(r1.stdout);
    assert((r1.status ?? -1) === 0, `run 1 failed: ${out1}`);
    assert(
      out1.includes("(0 cached, 0 ir-reused, 1 built)"),
      `run 1 expected cold build, got: ${out1}`,
    );

    // Run 2: warm primary cache with same fishc-a -> primary cache hit.
    const r2 = spawnSync(runnerBin, ["--fishc", fishcA, "arithmetic.fsh"], {
      cwd: repo,
      env: env.clone(),
    });
    const out2 = decoder.decode(r2.stdout);
    assert((r2.status ?? -1) === 0, `run 2 failed: ${out2}`);
    assert(
      out2.includes("(1 cached, 0 ir-reused, 0 built)"),
      `run 2 expected primary cache hit, got: ${out2}`,
    );

    // Run 3: different fishc path (fishc-b) -> primary miss, IR-reuse hit.
    const r3 = spawnSync(runnerBin, ["--fishc", fishcB, "arithmetic.fsh"], {
      cwd: repo,
      env: env.clone(),
    });
    const out3 = decoder.decode(r3.stdout);
    assert((r3.status ?? -1) === 0, `run 3 failed: ${out3}`);
    assert(
      out3.includes("(0 cached, 1 ir-reused, 0 built)"),
      `run 3 expected IR-reuse hit, got: ${out3}`,
    );

    // Run 4: --no-cache bypasses both primary and IR-reuse caches.
    const r4 = spawnSync(
      runnerBin,
      ["--no-cache", "--fishc", fishcB, "arithmetic.fsh"],
      { cwd: repo, env: env.clone() },
    );
    const out4 = decoder.decode(r4.stdout);
    assert((r4.status ?? -1) === 0, `run 4 failed: ${out4}`);
    assert(
      !out4.includes("cached") && !out4.includes("ir-reused"),
      `run 4 expected --no-cache bypass, got: ${out4}`,
    );

    rmSync(dir, { recursive: true, force: true });
  } catch (e) {
    assert(false, e.message);
  }
});

test("failing runs do not poison the IR cache and --runtime-hash drives cross-binary reuse", () => {
  try {
    const repo = dirname(dirname(import.meta.dir));
    const compiler = fishcPath();
    const dir = mkdtempSync(join(tmpdir(), "fishc-ir-fail-"));
    const cacheDir = join(dir, "cache");
    const runnerBin = join(dir, "runner");
    const rtA =
      "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
    const rtB =
      "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";

    const buildRunner = spawnSync(
      compiler,
      ["build", join(repo, "tests", "run.fsh"), "-o", runnerBin],
      { cwd: repo },
    );
    assert(
      (buildRunner.status ?? -1) === 0,
      `failed to build tests/run.fsh: ${new TextDecoder().decode(buildRunner.stderr)}`,
    );

    // Wrapper that emits real IR and reports rtA, but produces a binary printing wrong output.
    const failingFishc = join(dir, "fishc-fail");
    writeFileSync(
      failingFishc,
      [
        "#!/bin/sh",
        `if [ "$1" = "--runtime-hash" ]; then echo "${rtA}"; exit 0; fi`,
        'for arg in "$@"; do',
        '  if [ "$arg" = "--emit-llvm" ]; then',
        `    exec "${compiler}" "$@"`,
        "  fi",
        "done",
        'out=""',
        'prev=""',
        'for arg in "$@"; do',
        '  if [ "$prev" = "-o" ]; then out="$arg"; fi',
        '  prev="$arg"',
        "done",
        'printf "#!/bin/sh\\necho WRONG_OUTPUT\\n" > "$out"',
        'chmod +x "$out"',
        "exit 0",
        "",
      ].join("\n"),
    );
    chmodSync(failingFishc, 0o755);

    // Wrapper 1: real compiler reporting rtA.
    const passFishcA = join(dir, "fishc-pass-a");
    writeFileSync(
      passFishcA,
      `#!/bin/sh\nif [ "$1" = "--runtime-hash" ]; then echo "${rtA}"; exit 0; fi\nexec "${compiler}" "$@"\n# copy a\n`,
    );
    chmodSync(passFishcA, 0o755);

    // Wrapper 2: different binary bytes/path reporting the same rtA -> should IR-reuse hit.
    const passFishcA2 = join(dir, "fishc-pass-a2");
    writeFileSync(
      passFishcA2,
      `#!/bin/sh\nif [ "$1" = "--runtime-hash" ]; then echo "${rtA}"; exit 0; fi\nexec "${compiler}" "$@"\n# copy a2\n`,
    );
    chmodSync(passFishcA2, 0o755);

    // Wrapper 3: different --runtime-hash (rtB) -> must miss IR cache and rebuild.
    const passFishcB = join(dir, "fishc-pass-b");
    writeFileSync(
      passFishcB,
      `#!/bin/sh\nif [ "$1" = "--runtime-hash" ]; then echo "${rtB}"; exit 0; fi\nexec "${compiler}" "$@"\n# copy b\n`,
    );
    chmodSync(passFishcB, 0o755);

    let env: { [name: string]: string } = {};
    for (const [k, v] of Object.entries(process.env)) env[k] = v;
    env["FISH_CACHE_DIR"] = cacheDir;
    const decoder = new TextDecoder();

    // Step 1: failing run must NOT populate the IR cache.
    const rFail = spawnSync(
      runnerBin,
      ["--no-retry", "--fishc", failingFishc, "arithmetic.fsh"],
      { cwd: repo, env: env.clone() },
    );
    assert((rFail.status ?? 0) !== 0, "failing wrapper must fail the run");
    const irDir = join(cacheDir, "goldens", "ir");
    assert(
      !existsSync(irDir) || readdirSync(irDir).length === 0,
      "failing run must not write any entry to the IR cache",
    );

    // Step 2: passing run with rtA builds and populates the IR cache.
    const rPass1 = spawnSync(
      runnerBin,
      ["--fishc", passFishcA, "arithmetic.fsh"],
      { cwd: repo, env: env.clone() },
    );
    const out1 = decoder.decode(rPass1.stdout);
    assert((rPass1.status ?? -1) === 0, `pass 1 failed: ${out1}`);
    assert(
      out1.includes("(0 cached, 0 ir-reused, 1 built)"),
      `pass 1 expected build, got: ${out1}`,
    );

    // Step 3: different binary with same rtA hits the IR cache.
    const rPass2 = spawnSync(
      runnerBin,
      ["--fishc", passFishcA2, "arithmetic.fsh"],
      { cwd: repo, env: env.clone() },
    );
    const out2 = decoder.decode(rPass2.stdout);
    assert((rPass2.status ?? -1) === 0, `pass 2 failed: ${out2}`);
    assert(
      out2.includes("(0 cached, 1 ir-reused, 0 built)"),
      `pass 2 expected IR-reuse hit, got: ${out2}`,
    );

    // Step 4: different --runtime-hash (rtB) misses the IR cache and rebuilds.
    const rPass3 = spawnSync(
      runnerBin,
      ["--fishc", passFishcB, "arithmetic.fsh"],
      { cwd: repo, env: env.clone() },
    );
    const out3 = decoder.decode(rPass3.stdout);
    assert((rPass3.status ?? -1) === 0, `pass 3 failed: ${out3}`);
    assert(
      out3.includes("(0 cached, 0 ir-reused, 1 built)"),
      `pass 3 expected IR-reuse miss for changed runtime hash, got: ${out3}`,
    );

    rmSync(dir, { recursive: true, force: true });
  } catch (e) {
    assert(false, e.message);
  }
});
