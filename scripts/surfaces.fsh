// Rebuilds the web, Bun, and editor JS surfaces from their Fish sources with
// `fishc build --target js --lib`. With `--check`, verifies the checked-in JS and `.d.ts`
// outputs match what fishc emits without modifying the working tree.
//   fishc run scripts/surfaces.fsh -- [--check] [--fishc <path>]
import { spawnSync } from "std:child_process";
import { mkdtempSync, readFileSync, rmSync } from "std:fs";
import { tmpdir } from "std:os";
import { basename, join } from "std:path";

type Surface = {
  name: string;
  src: string;
  out: string;
};

const SURFACES: Surface[] = [
  {
    name: "bun",
    src: join("bun", "src", "main.fsh"),
    out: join("bun", "dist", "core.js"),
  },
  {
    name: "playground-worker",
    src: join("playground", "src", "worker.fsh"),
    out: join("playground", "public", "worker.core.js"),
  },
  {
    name: "playground",
    src: join("playground", "src", "playground.fsh"),
    out: join("playground", "public", "playground.core.js"),
  },
  {
    name: "study",
    src: join("study", "src", "study.fsh"),
    out: join("study", "public", "study.core.js"),
  },
  {
    name: "vscode-debug",
    src: join("editors", "vscode", "src", "debug.fsh"),
    out: join("editors", "vscode", "dist", "debug.core.mjs"),
  },
  {
    name: "vscode-extension",
    src: join("editors", "vscode", "src", "extension.fsh"),
    out: join("editors", "vscode", "dist", "extension.core.mjs"),
  },
];

function fail(message: string): never {
  console.error(`surfaces: ${message}`);
  return process.exit(1);
}

function dtsPathFor(jsPath: string): string {
  if (jsPath.endsWith(".mjs")) return `${jsPath.slice(0, -4)}.d.ts`;
  if (jsPath.endsWith(".js")) return `${jsPath.slice(0, -3)}.d.ts`;
  return `${jsPath}.d.ts`;
}

function main(): void {
  const args = process.argv.slice(2);
  let check = false;
  let fishc = process.env.FISHC ?? "fishc";
  for (let i: usize = 0; i < args.length; i++) {
    const a = args[i]!;
    if (a === "--check") {
      check = true;
    } else if (a === "--fishc" && i + 1 < args.length) {
      i += 1;
      fishc = args[i]!;
    } else {
      fail(
        "usage: fishc run scripts/surfaces.fsh -- [--check] [--fishc <path>]",
      );
    }
  }

  for (const s of SURFACES) {
    if (!check) {
      const r = spawnSync(fishc, [
        "build",
        s.src,
        "--target",
        "js",
        "--lib",
        "-o",
        s.out,
      ]);
      if (r.status !== 0) {
        const err = new TextDecoder().decode(r.stderr).trim();
        fail(`couldn't build ${s.src}: ${err}`);
      }
      console.log(`built ${s.out}`);
    } else {
      let dir = "";
      try {
        dir = mkdtempSync(join(tmpdir(), "fish-surfaces-"));
      } catch (e) {
        fail(`couldn't create temp dir: ${e.message}`);
      }
      let failure = "";
      try {
        const out = join(dir, basename(s.out));
        const dts = dtsPathFor(out);
        const r = spawnSync(fishc, [
          "build",
          s.src,
          "--target",
          "js",
          "--lib",
          "-o",
          out,
        ]);
        if (r.status !== 0) {
          const err = new TextDecoder().decode(r.stderr).trim();
          failure = `couldn't build ${s.src}: ${err}`;
        } else {
          try {
            const checkedJs = readFileSync(s.out, "utf8");
            const builtJs = readFileSync(out, "utf8");
            if (checkedJs !== builtJs) {
              failure = `${s.out} is out of date; run scripts/surfaces.fsh`;
            } else {
              const checkedDtsPath = dtsPathFor(s.out);
              const checkedDts = readFileSync(checkedDtsPath, "utf8");
              const builtDts = readFileSync(dts, "utf8");
              if (checkedDts !== builtDts) {
                failure = `${checkedDtsPath} is out of date; run scripts/surfaces.fsh`;
              }
            }
          } catch (e) {
            failure = `couldn't read generated output for ${s.name}: ${e.message}`;
          }
        }
      } finally {
        try {
          rmSync(dir, { recursive: true, force: true });
        } catch {
          // Best-effort cleanup.
        }
      }
      if (failure !== "") {
        fail(failure);
      }
      console.log(`ok ${s.name}`);
    }
  }
}
