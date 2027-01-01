// The VS Code extension core, compiled with `fishc build --target js --lib` and driven by
// `editors/vscode/extension.js`. Resolves fishc paths, package roots, task definitions, borrow
// and diagnostic explanation URIs, code lens filtering, and LSP server configuration.
import { basename, dirname, join } from "std:path";

export const BORROWS_SCHEME = "fsh-borrows";
export const EXPLAIN_SCHEME = "fsh-explain";

export type TaskSpec = {
  command: string;
  file: string;
  hasTest: boolean;
  test: string;
  args: string[];
  cwd: string;
  label: string;
  isBuildGroup: boolean;
};

export type ServerOptions = {
  inlayHints: boolean;
  codeLens: boolean;
  logPath: string;
};

export type DocumentSelectorItem = {
  scheme: string;
  language: string;
  pattern: string;
};

export function resolveFishcPath(configured: string): string {
  return configured !== "" ? configured : "fishc";
}

// Walks upward from `file` until a directory containing `fish.toml` is found, or returns "".
export function findPackageDir(
  file: string,
  exists: (p: string) => boolean,
): string {
  let dir = dirname(file);
  while (true) {
    if (exists(join(dir, "fish.toml"))) return dir;
    const parent = dirname(dir);
    if (parent === dir) return "";
    dir = parent;
  }
}

export function buildTaskSpec(
  command: string,
  file: string,
  relativePath: string,
  folderPath: string,
  pkgDir: string,
  hasTest: boolean,
  testName: string,
): TaskSpec {
  const args =
    command === "test" ? ["test", hasTest ? testName : ""] : [command, file];
  const cwd = command === "test" && pkgDir !== "" ? pkgDir : folderPath;
  const label =
    command === "test"
      ? `test ${hasTest ? testName : ""}`
      : `${command} ${relativePath}`;
  return {
    command,
    file,
    hasTest,
    test: testName,
    args,
    cwd,
    label,
    isBuildGroup: command === "build",
  };
}

export function defaultTaskCommands(): string[] {
  return ["build", "run", "check"];
}

export function borrowsUriPath(
  filePath: string,
  hasName: boolean,
  name: string,
): string {
  const base = basename(filePath);
  const title = hasName ? `${base} ${name} borrows` : `${base} borrows`;
  return `/${title}`;
}

export function explainUriPath(code: string): string {
  return `/${code}`;
}

export function shouldKeepCodeLens(
  command: string,
  showExplainBorrows: boolean,
): boolean {
  if (showExplainBorrows) return true;
  return command !== "fsh.explainBorrows";
}

export function configKeysToWatch(): string[] {
  return ["fsh.inlayHints.enabled", "fsh.codeLens.enabled", "fsh.lsp.logPath"];
}

export function makeServerOptions(
  inlayHints: boolean,
  codeLens: boolean,
  logPath: string,
): ServerOptions {
  return { inlayHints, codeLens, logPath };
}

export function documentSelectors(
  migrationHintsEnabled: boolean,
): DocumentSelectorItem[] {
  let out: DocumentSelectorItem[] = [
    { scheme: "", language: "fsh", pattern: "" },
    { scheme: "file", language: "", pattern: "**/fish.toml" },
  ];
  if (migrationHintsEnabled) {
    out.push({ scheme: "file", language: "typescript", pattern: "**/*.ts" });
  }
  return out;
}
