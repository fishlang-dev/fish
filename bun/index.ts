// A Bun plugin importing `.fsh` files: `fishc build --addon --cache` compiles each to an N-API
// addon kept in fishc's cache, rebuilt only when the file, what it imports, its package or fishc
// changed, and writes the file's declarations beside it as `<name>.d.fsh.ts`.
import type { BunPlugin } from "bun";

export type FishOptions = {
  // The fishc to run; `$FISHC`, then `fishc` on PATH, when left out.
  fishc?: string;
  // Build with `--release`, optimized, as a deployed service would want.
  release?: boolean;
};

export function fish(options: FishOptions = {}): BunPlugin {
  const fishc = options.fishc ?? process.env.FISHC ?? "fishc";
  return {
    name: "fish",
    setup(build) {
      build.onLoad({ filter: /\.fsh$/ }, ({ path }) => {
        const found = Bun.which(fishc);
        if (found === null) throw new Error(`importing ${path} needs fishc, and '${fishc}' isn't on PATH; install Fish, or set FISHC to the fishc to use`);
        const args = [found, "build", "--addon", path, "--cache"];
        if (options.release === true) args.push("--release");
        const built = Bun.spawnSync(args, { stdout: "pipe", stderr: "pipe" });
        const stderr = built.stderr.toString();
        if (built.exitCode !== 0) throw new Error(stderr.trim());
        if (stderr !== "") process.stderr.write(stderr);
        return { exports: require(built.stdout.toString().trim()), loader: "object" };
      });
    },
  };
}

export default fish();
