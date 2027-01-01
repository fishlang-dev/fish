// The bun-plugin-fish core, compiled with `fishc build --target js --lib` and driven by
// `bun/index.ts`. Resolves fishc, constructs the cached N-API addon build invocation, and
// validates the compiler's exit status and output path.

export type BunExecResult = {
  exitCode: i64;
  stdout: string;
  stderr: string;
};

export type BunHost = {
  env: (name: string) => string;
  which: (cmd: string) => string;
  spawnSync: (args: string[]) => BunExecResult;
  writeStderr: (text: string) => void;
};

export type CompileAddonResult = {
  ok: boolean;
  addonPath: string;
  error: string;
};

export function resolveFishc(optionFishc: string, envFishc: string): string {
  if (optionFishc !== "") return optionFishc;
  if (envFishc !== "") return envFishc;
  return "fishc";
}

export function buildAddonArgs(
  fishcPath: string,
  filePath: string,
  release: boolean,
): string[] {
  let args = [fishcPath, "build", "--addon", filePath, "--cache"];
  if (release) args.push("--release");
  return args;
}

export function compileAddon(
  host: BunHost,
  filePath: string,
  optionFishc: string,
  release: boolean,
): CompileAddonResult {
  const fishc = resolveFishc(optionFishc, host.env("FISHC"));
  const found = host.which(fishc);
  if (found === "") {
    return {
      ok: false,
      addonPath: "",
      error: `importing ${filePath} needs fishc, and '${fishc}' isn't on PATH; install Fish, or set FISHC to the fishc to use`,
    };
  }
  const args = buildAddonArgs(found, filePath, release);
  const built = host.spawnSync(args);
  if (built.exitCode !== 0) {
    return {
      ok: false,
      addonPath: "",
      error: built.stderr.trim(),
    };
  }
  if (built.stderr !== "") {
    host.writeStderr(built.stderr);
  }
  return {
    ok: true,
    addonPath: built.stdout.trim(),
    error: "",
  };
}
