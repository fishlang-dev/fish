// The VS Code debug configuration core, compiled with `fishc build --target js --lib` and driven
// by `editors/vscode/debug.js`. Handles variable substitution, debug binary naming, test index
// lookup, native debugger selection (CodeLLDB vs cppdbg), and error messages.
import { basename } from "std:path";

export const CODELLDB = "vadimcn.vscode-lldb";
export const CPPTOOLS = "ms-vscode.cpptools";
export const DEFAULT_CONFIG_NAME = "Debug the open .fsh file";

export type EnvPair = {
  name: string;
  value: string;
};

export type DefaultLaunchConfig = {
  type: string;
  request: string;
  name: string;
  program: string;
};

export function defaultLaunchConfig(): DefaultLaunchConfig {
  return {
    type: "fsh",
    request: "launch",
    name: DEFAULT_CONFIG_NAME,
    program: "${file}",
  };
}

export function substituteVariables(
  value: string,
  activeFile: string,
  workspaceFolder: string,
): string {
  const fileVal = activeFile !== "" ? activeFile : "${file}";
  const folderVal =
    workspaceFolder !== "" ? workspaceFolder : "${workspaceFolder}";
  return value
    .replaceAll("${file}", fileVal)
    .replaceAll("${workspaceFolder}", folderVal);
}

export function debugBinaryName(file: string, suffix: string): string {
  const base = basename(file);
  const stem = base.endsWith(".fsh") ? base.slice(0, -4) : base;
  return `${stem}${suffix}`;
}

export function validateDebugProgram(file: string): string {
  if (file === "" || !file.endsWith(".fsh")) {
    return 'A fsh debug configuration names the .fsh file to debug as "program".';
  }
  return "";
}

export function validateDebuggerInstalled(
  hasCodeLldb: boolean,
  hasCppTools: boolean,
): string {
  if (!hasCodeLldb && !hasCppTools) {
    return "Debugging Fish needs CodeLLDB (vadimcn.vscode-lldb) or C/C++ (ms-vscode.cpptools) installed.";
  }
  return "";
}

export function nativeDebuggerKind(
  hasCodeLldb: boolean,
  hasCppTools: boolean,
): string {
  if (hasCodeLldb) return "lldb";
  if (hasCppTools) return "cppdbg";
  return "";
}

export function cppdbgMiMode(platform: string): string {
  return platform === "darwin" ? "lldb" : "gdb";
}

// Each line of `fishc test -g` stdout is `<index> <test name>`.
export function findTestIndex(stdout: string, testName: string): string {
  for (const raw of stdout.split("\n")) {
    const line = raw.endsWith("\r") ? raw.slice(0, -1) : raw;
    const sp = line.indexOf(" ");
    if (sp < 0) continue;
    if (line.slice(sp + 1) === testName) {
      return line.slice(0, sp);
    }
  }
  return "";
}

export function buildDebugArgs(file: string, program: string): string[] {
  return ["build", file, "-g", "-o", program];
}

export function buildTestDebugArgs(
  testName: string,
  program: string,
): string[] {
  return ["test", testName, "-g", "-o", program];
}

export function formatBuildFailure(output: string): string {
  return `fishc couldn't build the program to debug: ${output.trim()}`;
}

export function formatMissingPackage(file: string): string {
  return `No fish.toml above ${file}; tests run inside a package.`;
}

export function formatMissingTest(testName: string): string {
  return `no test is named '${testName}'`;
}

export function debugFileCommandName(file: string): string {
  return `Debug ${basename(file)}`;
}

export function debugTestCommandName(testName: string): string {
  return `Debug test ${testName}`;
}
