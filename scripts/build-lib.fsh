// Builds the self-hosted compiler as an embeddable C-ABI library (`src/embed.fsh`),
// producing `libfishc.a` (or `libfishc.dylib`/`libfishc.so` with `--shared`), `fishc.h`,
// `fishc.pc`, and `fishcConfig.cmake`.
//
// Usage:
//   fishc run scripts/build-lib.fsh -- [-o <path>] [--shared|--static] [--debug] [--fishc <path>]
import { spawnSync } from "std:child_process";
import { existsSync, mkdirSync } from "std:fs";
import { dirname, join, resolve } from "std:path";
import { cacheDir, pinned } from "./stage0.fsh";

function option(args: Ref<string[]>, flag: string): string | undefined {
  for (let i: usize = 0; i + 1 < args.length; i++)
    if (args[i]! === flag) return args[i + 1]!.clone();
  return undefined;
}

function main(): void throws IoError | Error {
  const args = process.argv.slice(2);
  const root = join(import.meta.dir, "..");
  const out = resolve(option(args, "-o") ?? join(root, "build", "fishc"));
  const shared = args.includes("--shared");
  const kind = shared ? "shared" : "static";
  const debug = args.includes("--debug");
  const givenFishc = option(args, "--fishc");
  let compiler = "";
  if (givenFishc !== undefined) {
    compiler = resolve(givenFishc!);
  } else {
    const local = join(root, "build", "fishc");
    if (existsSync(local)) {
      compiler = local;
    } else {
      const p = pinned(root);
      compiler = join(cacheDir(), "stage0", p.commit, "bin", "fishc");
    }
  }
  if (!existsSync(compiler))
    throw new Error(
      `fishc binary not found at ${compiler}; pass --fishc <path> or build fishc first`,
    );

  mkdirSync(dirname(out), { recursive: true });
  let flags = [
    "build",
    join(root, "src", "embed.fsh"),
    `--lib=${kind}`,
    "-o",
    out,
  ];
  flags.push(debug ? "-g" : "--release");

  console.log(`building embeddable compiler library (${kind}) at ${out}`);
  const run = spawnSync(compiler, flags, {
    cwd: root,
    stdio: "inherit",
  });
  if (run.status !== 0)
    throw new Error(`building embeddable library failed with exit ${run.status ?? -1}`);
}
