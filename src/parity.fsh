// Native-vs-JavaScript target parity checking and portable-subset diagnostics.
import { spawnSync, which } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { check } from "./check.fsh";
import { newCompilation } from "./compilation.fsh";
import { CompileError, formatError, type Source } from "./diag.fsh";
import { jsModule } from "./jsgen.fsh";
import { cachedSession } from "./mathlib.fsh";
import { parse } from "./parser.fsh";

export type TargetRun = {
  code: i64;
  stdout: string;
  stderr: string;
};

export type ParityDiff = {
  matched: boolean;
  reason: string;
  nativeOut: string;
  jsOut: string;
  nativeCode: i64;
  jsCode: i64;
  nativePanic: string;
  jsPanic: string;
};

export type PortableCheck = {
  portable: boolean;
  code: string;
  message: string;
  js: string;
  dts: string;
};

// Extracts the panic message line following `panicked at ...:` in stderr, or "" if none.
export function extractPanicReason(stderr: string): string {
  const lines = stderr.split("\n");
  for (let i: usize = 0; i + 1 < lines.length; i++) {
    const line = lines[i]!;
    if (line.startsWith("panicked at ") && line.endsWith(":"))
      return lines[i + 1]!;
  }
  return "";
}

// Compares a native execution against a JS execution for behavioral parity:
// identical stdout, identical exit code, and when panicking (exit 101), identical panic reason.
export function compareTargetRuns(
  nativeRun: Ref<TargetRun>,
  jsRun: Ref<TargetRun>,
): ParityDiff {
  const nativePanic = extractPanicReason(nativeRun.stderr);
  const jsPanic = extractPanicReason(jsRun.stderr);
  let reason = "";
  if (nativeRun.code !== jsRun.code) {
    reason = `exit code mismatch: native=${nativeRun.code}, js=${jsRun.code}`;
  } else if (nativeRun.stdout !== jsRun.stdout) {
    reason = "stdout mismatch";
  } else if (nativeRun.code === 101 && nativePanic !== jsPanic) {
    reason = `panic reason mismatch: native='${nativePanic}', js='${jsPanic}'`;
  } else if (nativeRun.code !== 101 && nativeRun.stderr !== jsRun.stderr) {
    reason = "stderr mismatch";
  }
  return {
    matched: reason === "",
    reason,
    nativeOut: nativeRun.stdout,
    jsOut: jsRun.stdout,
    nativeCode: nativeRun.code,
    jsCode: jsRun.code,
    nativePanic,
    jsPanic,
  };
}

// Checks whether a Fish source is in the portable dual-target subset by parsing, type-checking,
// and lowering it through the JS backend. Non-portable constructs report `E0803`.
export function checkPortableSubset(
  src: string,
  file: string = "main.fsh",
  release: boolean = false,
): PortableCheck {
  try {
    let compilation = newCompilation(cachedSession());
    const program = parse(src, compilation.ids);
    const checked = check(compilation, program, false);
    const sources: Source[] = [];
    const emitted = jsModule(checked, {
      src,
      file,
      sources,
      release,
      library: false,
    });
    return {
      portable: true,
      code: "",
      message: "",
      js: emitted.js,
      dts: emitted.dts,
    };
  } catch (e) {
    if (e instanceof CompileError) {
      return {
        portable: false,
        code: e.code,
        message: formatError(e, file, src),
        js: "",
        dts: "",
      };
    }
    return {
      portable: false,
      code: "INTERNAL",
      message: e.message,
      js: "",
      dts: "",
    };
  }
}

// Returns true when `node` is available on PATH.
export function nodeAvailable(): boolean {
  return which("node") !== null;
}

// Runs a compiled JS module string under Node in an isolated temporary directory and cleans up.
export function runJsModuleText(
  js: string,
  args: string[] = [],
  timeout: i64 = 15000,
): TargetRun {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-js-run-"));
    const script = join(dir, "main.js");
    writeFileSync(script, js);
    const run = spawnSync("node", [script, ...args], { cwd: dir, timeout });
    const failed = run.error;
    if (failed !== null) {
      return { code: -1, stdout: "", stderr: failed.message };
    }
    const decoder = new TextDecoder();
    return {
      code: run.status ?? -1,
      stdout: decoder.decode(run.stdout),
      stderr: decoder.decode(run.stderr),
    };
  } catch (e) {
    return { code: -1, stdout: "", stderr: e.message };
  } finally {
    try {
      if (dir !== "") rmSync(dir, { recursive: true, force: true });
    } catch (_e) {}
  }
}
