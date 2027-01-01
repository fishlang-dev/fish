import { spawn, type ChildProcess } from "std:child_process";
import {
  existsSync,
  readFileSync,
  renameSync,
  writeFileSync,
} from "std:fs";
import { join } from "std:path";
import {
  buildPatchIr,
  classifyHotPatch,
  compilePatchLibrary,
  snapshotProgram,
  type HotPatchSnapshot,
} from "../../src/hotpatch.fsh";
import { built, compiledKept } from "../../src/main.fsh";
import { cachedSession, scriptedSession } from "../../src/mathlib.fsh";
import { hostTarget } from "../../src/target.fsh";
import { removed, scratch, write } from "./support.fsh";

function compileAndSnapshot(file: string): {
  ir: string[];
  snapshot: HotPatchSnapshot;
} {
  let looked: string[] = [];
  try {
    const made = compiledKept(
      scriptedSession(),
      file,
      false,
      "unwind",
      false,
      false,
      looked,
      undefined,
      undefined,
      true,
      false,
      true,
    );
    const snap = snapshotProgram(made.kept.checked, made.kept.loaded, made.ir);
    return { ir: made.ir, snapshot: snap };
  } catch (e) {
    assert(false, `compileAndSnapshot failed: ${(e as { message: string }).message}`);
    return {
      ir: [],
      snapshot: {
        types: new Map<string, string>(),
        globals: new Map<string, string>(),
        functions: new Map(),
        exports: new Set<string>(),
      },
    };
  }
}

function buildHotPatchBinary(srcFile: string, binFile: string): void {
  let looked: string[] = [];
  try {
    built(
      cachedSession(),
      srcFile,
      binFile,
      false,
      "unwind",
      [],
      hostTarget(),
      false,
      false,
      looked,
      false,
      true,
    );
  } catch (e) {
    assert(false, `built failed: ${(e as { message: string }).message}`);
  }
}

function renameOrFail(from: string, to: string): void {
  try {
    renameSync(from, to);
  } catch (e) {
    assert(false, `renameSync failed: ${e.message}`);
  }
}

function compilePatchOrFail(patchIr: string, outPath: string): void {
  try {
    compilePatchLibrary(patchIr, outPath);
  } catch (e) {
    assert(false, `compilePatchLibrary failed: ${e.message}`);
  }
}

function readOrEmpty(path: string): string {
  try {
    return existsSync(path) ? readFileSync(path, "utf8") : "";
  } catch (_e) {
    return "";
  }
}

test(
  "hot-patch classifier accepts body-only edit and lists exact changed functions",
  () => {
    const dir = scratch("fish-hotpatch-cls-");
    const file = join(dir, "app.fsh");
    try {
      write(
        file,
        [
          "function helper(x: i64): i64 { return x * 2; }",
          "function compute(x: i64): i64 { return helper(x) + 1; }",
          "function main() { console.log(compute(10)); }",
        ].join("\n"),
      );
      const before = compileAndSnapshot(file);

      // Identical source is a noop.
      const same = compileAndSnapshot(file);
      const noop = classifyHotPatch(before.snapshot, same.snapshot);
      assert(noop.kind === "noop", `expected noop, got ${noop.kind}`);

      // Change only compute's body.
      write(
        file,
        [
          "function helper(x: i64): i64 { return x * 2; }",
          "function compute(x: i64): i64 { return helper(x) + 99; }",
          "function main() { console.log(compute(10)); }",
        ].join("\n"),
      );
      const after = compileAndSnapshot(file);
      const decision = classifyHotPatch(before.snapshot, after.snapshot);
      assert(
        decision.kind === "patch",
        `expected patch, got ${decision.kind}`,
      );
      if (decision.kind === "patch") {
        assert(
          decision.names.length === 1 && decision.names[0] === "compute",
          `expected ["compute"], got ${JSON.stringify(decision.names)}`,
        );
        assert(
          decision.symbols.length === 1,
          `expected 1 changed symbol, got ${decision.symbols.length}`,
        );
      }
    } finally {
      removed(dir);
    }
  },
  { timeout: 120_000 },
);

test(
  "hot-patch classifier requires restart on signature, type layout, function set, top-level state, and main edits",
  () => {
    const dir = scratch("fish-hotpatch-restart-");
    const file = join(dir, "app.fsh");
    const base = [
      "const FACTOR: i64 = 2;",
      "class Box { value: i64; constructor(v: i64) { this.value = v; } }",
      "function helper(x: i64): i64 { return x * FACTOR; }",
      "function compute(x: i64): i64 { const b = new Box(x); return helper(b.value); }",
      "function main() { console.log(compute(5)); }",
    ].join("\n");
    try {
      write(file, base);
      const before = compileAndSnapshot(file);

      // 1. Signature change
      write(
        file,
        [
          "const FACTOR: i64 = 2;",
          "class Box { value: i64; constructor(v: i64) { this.value = v; } }",
          "function helper(x: i64): i64 { return x * FACTOR; }",
          "function compute(x: i64, extra: i64): i64 { const b = new Box(x); return helper(b.value) + extra; }",
          "function main() { console.log(compute(5, 1)); }",
        ].join("\n"),
      );
      const sigDecision = classifyHotPatch(
        before.snapshot,
        compileAndSnapshot(file).snapshot,
      );
      assert(
        sigDecision.kind === "restart",
        `signature change should restart, got ${sigDecision.kind}`,
      );
      if (sigDecision.kind === "restart") {
        assert(
          sigDecision.reason.includes("signature"),
          `unexpected reason: ${sigDecision.reason}`,
        );
      }

      // 2. Class field layout change
      write(
        file,
        [
          "const FACTOR: i64 = 2;",
          "class Box { value: i64; tag: i64; constructor(v: i64) { this.value = v; this.tag = 0; } }",
          "function helper(x: i64): i64 { return x * FACTOR; }",
          "function compute(x: i64): i64 { const b = new Box(x); return helper(b.value); }",
          "function main() { console.log(compute(5)); }",
        ].join("\n"),
      );
      const layoutDecision = classifyHotPatch(
        before.snapshot,
        compileAndSnapshot(file).snapshot,
      );
      assert(
        layoutDecision.kind === "restart",
        `layout change should restart, got ${layoutDecision.kind}`,
      );
      if (layoutDecision.kind === "restart") {
        assert(
          layoutDecision.reason.includes("type layout"),
          `unexpected reason: ${layoutDecision.reason}`,
        );
      }

      // 3. Added function
      write(
        file,
        [
          "const FACTOR: i64 = 2;",
          "class Box { value: i64; constructor(v: i64) { this.value = v; } }",
          "function helper(x: i64): i64 { return x * FACTOR; }",
          "function extra(x: i64): i64 { return x + 1; }",
          "function compute(x: i64): i64 { const b = new Box(x); return helper(b.value) + extra(x); }",
          "function main() { console.log(compute(5)); }",
        ].join("\n"),
      );
      const addDecision = classifyHotPatch(
        before.snapshot,
        compileAndSnapshot(file).snapshot,
      );
      assert(
        addDecision.kind === "restart",
        `added function should restart, got ${addDecision.kind}`,
      );
      if (addDecision.kind === "restart") {
        assert(
          addDecision.reason.includes("added"),
          `unexpected reason: ${addDecision.reason}`,
        );
      }

      // 4. Removed function
      write(
        file,
        [
          "const FACTOR: i64 = 2;",
          "class Box { value: i64; constructor(v: i64) { this.value = v; } }",
          "function compute(x: i64): i64 { const b = new Box(x); return b.value * FACTOR; }",
          "function main() { console.log(compute(5)); }",
        ].join("\n"),
      );
      const rmDecision = classifyHotPatch(
        before.snapshot,
        compileAndSnapshot(file).snapshot,
      );
      assert(
        rmDecision.kind === "restart",
        `removed function should restart, got ${rmDecision.kind}`,
      );
      if (rmDecision.kind === "restart") {
        assert(
          rmDecision.reason.includes("removed"),
          `unexpected reason: ${rmDecision.reason}`,
        );
      }

      // 5. Top-level const initializer change
      write(
        file,
        [
          "const FACTOR: i64 = 7;",
          "class Box { value: i64; constructor(v: i64) { this.value = v; } }",
          "function helper(x: i64): i64 { return x * FACTOR; }",
          "function compute(x: i64): i64 { const b = new Box(x); return helper(b.value); }",
          "function main() { console.log(compute(5)); }",
        ].join("\n"),
      );
      const constDecision = classifyHotPatch(
        before.snapshot,
        compileAndSnapshot(file).snapshot,
      );
      assert(
        constDecision.kind === "restart",
        `top-level const change should restart, got ${constDecision.kind}`,
      );
      if (constDecision.kind === "restart") {
        assert(
          constDecision.reason.includes("top-level state"),
          `unexpected reason: ${constDecision.reason}`,
        );
      }

      // 6. main() body change
      write(
        file,
        [
          "const FACTOR: i64 = 2;",
          "class Box { value: i64; constructor(v: i64) { this.value = v; } }",
          "function helper(x: i64): i64 { return x * FACTOR; }",
          "function compute(x: i64): i64 { const b = new Box(x); return helper(b.value); }",
          "function main() { console.log(compute(9)); }",
        ].join("\n"),
      );
      const mainDecision = classifyHotPatch(
        before.snapshot,
        compileAndSnapshot(file).snapshot,
      );
      assert(
        mainDecision.kind === "restart",
        `main change should restart, got ${mainDecision.kind}`,
      );
      if (mainDecision.kind === "restart") {
        assert(
          mainDecision.reason.includes("main"),
          `unexpected reason: ${mainDecision.reason}`,
        );
      }
    } finally {
      removed(dir);
    }
  },
  { timeout: 180_000 },
);

test(
  "live binary hot-patches compute(x) in place while preserving live in-memory counter",
  async () => {
    const dir = scratch("fish-hotpatch-live-");
    const srcFile = join(dir, "live.fsh");
    const binFile = join(dir, "live_app");
    const logFile = join(dir, "ticks.log");
    const ctlFile = join(dir, "hotpatch.ctl");
    const stopFile = join(dir, "stop.flag");
    const suffix = process.platform === "darwin" ? "dylib" : "so";
    let child: ChildProcess | undefined = undefined;

    try {
      // Version 1: compute(x) returns x + 1 (so compute(10) === 11).
      write(
        srcFile,
        [
          'import { appendFileSync, existsSync } from "std:fs";',
          "function compute(x: i64): i64 {",
          "  return x + 1;",
          "}",
          "async function main() {",
          `  const logPath = ${JSON.stringify(logFile)};`,
          `  const stopPath = ${JSON.stringify(stopFile)};`,
          "  let counter: i64 = 0;",
          "  while (!existsSync(stopPath) && counter < 400) {",
          "    counter += 1;",
          "    const val = compute(10);",
          '    try { appendFileSync(logPath, `${counter}:${val}\\n`); } catch (_e) {}',
          "    await sleep(30);",
          "  }",
          "}",
        ].join("\n"),
      );

      const snap1 = compileAndSnapshot(srcFile);
      buildHotPatchBinary(srcFile, binFile);

      let env: Record<string, string> = {};
      for (const [k, v] of Object.entries(process.env)) env[k] = v;
      env["FISH_HOTPATCH_FILE"] = ctlFile;
      try {
        child = spawn(binFile, [], {
          stdio: ["ignore", "ignore", "inherit"],
          env,
        });
      } catch (e) {
        assert(false, `spawn failed: ${e.message}`);
      }

      // Wait until at least 2 ticks with compute(10) === 11 have been recorded.
      let counterBefore: i64 = 0;
      const deadline1 = Date.now() + 10_000;
      while (Date.now() < deadline1) {
        const lines = readOrEmpty(logFile)
          .split("\n")
          .filter((l) => l.length > 0);
        if (lines.length >= 2) {
          const last = lines[lines.length - 1]!;
          const parts = last.split(":");
          assert(
            parts.length === 2 && parts[1] === "11",
            `expected initial compute(10) === 11, got line: ${last}`,
          );
          counterBefore = (Number(parts[0]!) ?? 0) as i64;
          break;
        }
        await sleep(30);
      }
      assert(
        counterBefore >= 2,
        `process did not emit initial ticks; log was:\n${readOrEmpty(logFile)}`,
      );
      assert(child !== undefined, "child process was not spawned");
      assert(
        child!.exitCode === null,
        `process exited prematurely with code ${child!.exitCode ?? -1}`,
      );

      // Version 2: change ONLY compute(x) body to x * 10 (so compute(10) === 100).
      write(
        srcFile,
        [
          'import { appendFileSync, existsSync } from "std:fs";',
          "function compute(x: i64): i64 {",
          "  return x * 10;",
          "}",
          "async function main() {",
          `  const logPath = ${JSON.stringify(logFile)};`,
          `  const stopPath = ${JSON.stringify(stopFile)};`,
          "  let counter: i64 = 0;",
          "  while (!existsSync(stopPath) && counter < 400) {",
          "    counter += 1;",
          "    const val = compute(10);",
          '    try { appendFileSync(logPath, `${counter}:${val}\\n`); } catch (_e) {}',
          "    await sleep(30);",
          "  }",
          "}",
        ].join("\n"),
      );

      const snap2 = compileAndSnapshot(srcFile);
      const decision1 = classifyHotPatch(snap1.snapshot, snap2.snapshot);
      assert(
        decision1.kind === "patch",
        `expected patch decision for v2, got ${decision1.kind}`,
      );
      if (decision1.kind === "patch") {
        assert(
          decision1.names.length === 1 && decision1.names[0] === "compute",
          `expected ["compute"], got ${JSON.stringify(decision1.names)}`,
        );
        const patchIr = buildPatchIr(snap2.ir, decision1.symbols);
        assert(patchIr !== undefined, "buildPatchIr returned undefined");
        const patch1Path = join(dir, `patch-1.${suffix}`);
        compilePatchOrFail(patchIr!, patch1Path);

        write(`${ctlFile}.tmp`, `${patch1Path}\n`);
        renameOrFail(`${ctlFile}.tmp`, ctlFile);
        child!.kill("SIGUSR1");
      }

      // Wait until the running process prints a tick with compute(10) === 100.
      let counterAfter1: i64 = 0;
      const deadline2 = Date.now() + 10_000;
      while (Date.now() < deadline2) {
        const lines = readOrEmpty(logFile)
          .split("\n")
          .filter((l) => l.length > 0);
        for (const l of lines) {
          const parts = l.split(":");
          if (parts.length === 2 && parts[1] === "100") {
            counterAfter1 = (Number(parts[0]!) ?? 0) as i64;
            break;
          }
        }
        if (counterAfter1 > 0) break;
        await sleep(30);
      }
      assert(
        counterAfter1 > counterBefore,
        `expected live patched value 100 with counter > ${counterBefore}, got ${counterAfter1}; log:\n${readOrEmpty(logFile)}`,
      );
      assert(
        child!.exitCode === null,
        `process should still be running without restart`,
      );

      // Version 3: apply a second live patch changing compute(x) to x * 100 + 7 (1007).
      write(
        srcFile,
        [
          'import { appendFileSync, existsSync } from "std:fs";',
          "function compute(x: i64): i64 {",
          "  return x * 100 + 7;",
          "}",
          "async function main() {",
          `  const logPath = ${JSON.stringify(logFile)};`,
          `  const stopPath = ${JSON.stringify(stopFile)};`,
          "  let counter: i64 = 0;",
          "  while (!existsSync(stopPath) && counter < 400) {",
          "    counter += 1;",
          "    const val = compute(10);",
          '    try { appendFileSync(logPath, `${counter}:${val}\\n`); } catch (_e) {}',
          "    await sleep(30);",
          "  }",
          "}",
        ].join("\n"),
      );

      const snap3 = compileAndSnapshot(srcFile);
      const decision2 = classifyHotPatch(snap2.snapshot, snap3.snapshot);
      assert(
        decision2.kind === "patch",
        `expected patch decision for v3, got ${decision2.kind}`,
      );
      if (decision2.kind === "patch") {
        const patchIr2 = buildPatchIr(snap3.ir, decision2.symbols);
        assert(patchIr2 !== undefined, "buildPatchIr v3 returned undefined");
        const patch2Path = join(dir, `patch-2.${suffix}`);
        compilePatchOrFail(patchIr2!, patch2Path);

        write(`${ctlFile}.tmp`, `${patch2Path}\n`);
        renameOrFail(`${ctlFile}.tmp`, ctlFile);
        child!.kill("SIGUSR1");
      }

      let counterAfter2: i64 = 0;
      const deadline3 = Date.now() + 10_000;
      while (Date.now() < deadline3) {
        const lines = readOrEmpty(logFile)
          .split("\n")
          .filter((l) => l.length > 0);
        for (const l of lines) {
          const parts = l.split(":");
          if (parts.length === 2 && parts[1] === "1007") {
            counterAfter2 = (Number(parts[0]!) ?? 0) as i64;
            break;
          }
        }
        if (counterAfter2 > 0) break;
        await sleep(30);
      }
      assert(
        counterAfter2 > counterAfter1,
        `expected second live patched value 1007 with counter > ${counterAfter1}, got ${counterAfter2}; log:\n${readOrEmpty(logFile)}`,
      );

      // Signal graceful shutdown and verify clean exit.
      write(stopFile, "done\n");
      const code = await child!.exited;
      assert(code === 0, `expected exit code 0, got ${code}`);
    } finally {
      if (child !== undefined && child!.exitCode === null) {
        child!.kill("SIGKILL");
      }
      removed(dir);
    }
  },
  { timeout: 180_000 },
);

test(
  "hot-patch mode strips alwaysinline on @inline(\"always\") functions and builds cleanly",
  () => {
    const dir = scratch("fish-hotpatch-inline-");
    const srcFile = join(dir, "inlined.fsh");
    const binFile = join(dir, "inlined_app");
    const suffix = process.platform === "darwin" ? "dylib" : "so";
    try {
      write(
        srcFile,
        [
          '@inline("always")',
          "function fastAdd(x: i64): i64 { return x + 1; }",
          "function main() { console.log(fastAdd(41)); }",
        ].join("\n"),
      );
      const snap1 = compileAndSnapshot(srcFile);
      const fullIr1 = snap1.ir.join("\n");
      assert(
        !fullIr1.includes("alwaysinline noinline"),
        "IR must not combine alwaysinline and noinline on hot-patchable functions",
      );
      buildHotPatchBinary(srcFile, binFile);

      // Edit the @inline("always") function body and verify patch compilation succeeds.
      write(
        srcFile,
        [
          '@inline("always")',
          "function fastAdd(x: i64): i64 { return x + 10; }",
          "function main() { console.log(fastAdd(41)); }",
        ].join("\n"),
      );
      const snap2 = compileAndSnapshot(srcFile);
      const decision = classifyHotPatch(snap1.snapshot, snap2.snapshot);
      assert(
        decision.kind === "patch",
        `expected patch decision for @inline("always") body edit, got ${decision.kind}`,
      );
      if (decision.kind === "patch") {
        assert(
          decision.names.length === 1 && decision.names[0] === "fastAdd",
          `expected ["fastAdd"], got ${JSON.stringify(decision.names)}`,
        );
        const patchIr = buildPatchIr(snap2.ir, decision.symbols);
        assert(patchIr !== undefined, "buildPatchIr returned undefined");
        assert(
          !patchIr!.includes("alwaysinline noinline"),
          "patch IR must not combine alwaysinline and noinline",
        );
        compilePatchOrFail(patchIr!, join(dir, `patch-inline.${suffix}`));
      }
    } finally {
      removed(dir);
    }
  },
  { timeout: 120_000 },
);
