// A Bun plugin importing `.fsh` files: `fishc build --addon --cache` compiles each to an N-API
// addon kept in fishc's cache, rebuilt only when the file, what it imports, its package or fishc
// changed, and writes the file's declarations beside it as `<name>.d.fsh.ts`.
import type { BunPlugin } from "bun";
import { compileAddon } from "./dist/core.js";

export type FishOptions = {
  // The fishc to run; `$FISHC`, then `fishc` on PATH, when left out.
  fishc?: string;
  // Build with `--release`, optimized, as a deployed service would want.
  release?: boolean;
};

const host = {
  env: (name: string) => process.env[name] ?? "",
  which: (cmd: string) => Bun.which(cmd) ?? "",
  spawnSync: (args: string[]) => {
    const built = Bun.spawnSync(args, { stdout: "pipe", stderr: "pipe" });
    return {
      exitCode: built.exitCode,
      stdout: built.stdout.toString(),
      stderr: built.stderr.toString(),
    };
  },
  writeStderr: (text: string) => {
    process.stderr.write(text);
  },
};

export function fish(options: FishOptions = {}): BunPlugin {
  return {
    name: "fish",
    setup(build) {
      build.onLoad({ filter: /\.fsh$/ }, ({ path }) => {
        const res = compileAddon(
          host,
          path,
          options.fishc ?? "",
          options.release === true,
        );
        if (!res.ok) throw new Error(res.error);
        return { exports: require(res.addonPath), loader: "object" };
      });
    },
  };
}

export default fish();
