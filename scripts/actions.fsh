// Rebuilds the GitHub Actions (setup-fish and survey-fish) from their Fish sources with
// `fishc build --target js --lib`. With `--check`, verifies the checked-in `dist/core.js` and
// `dist/core.d.ts` match what fishc emits without modifying the working tree.
//   fishc run scripts/actions.fsh -- [--check] [--fishc <path>]
import { spawnSync } from "std:child_process";
import { mkdtempSync, readFileSync, rmSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";

const ACTIONS = ["setup-fish", "survey-fish"];

function fail(message: string): never {
  console.error(`actions: ${message}`);
  return process.exit(1);
}

function readText(path: string): string {
  try {
    return readFileSync(path, "utf8");
  } catch (e) {
    fail(`couldn't read ${path}: ${e.message}`);
  }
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
        "usage: fishc run scripts/actions.fsh -- [--check] [--fishc <path>]",
      );
    }
  }

  for (const name of ACTIONS) {
    const src = join(name, "src", "main.fsh");
    if (!check) {
      const out = join(name, "dist", "core.js");
      const r = spawnSync(fishc, [
        "build",
        src,
        "--target",
        "js",
        "--lib",
        "-o",
        out,
      ]);
      if (r.status !== 0) {
        const err = new TextDecoder().decode(r.stderr).trim();
        fail(`couldn't build ${src}: ${err}`);
      }
      console.log(`built ${out}`);
    } else {
      let dir = "";
      try {
        dir = mkdtempSync(join(tmpdir(), "fish-actions-"));
      } catch (e) {
        fail(`couldn't create temp dir: ${e.message}`);
      }
      try {
        const out = join(dir, "core.js");
        const dts = join(dir, "core.d.ts");
        const r = spawnSync(fishc, [
          "build",
          src,
          "--target",
          "js",
          "--lib",
          "-o",
          out,
        ]);
        if (r.status !== 0) {
          const err = new TextDecoder().decode(r.stderr).trim();
          fail(`couldn't build ${src}: ${err}`);
        }
        if (readText(join(name, "dist", "core.js")) !== readText(out)) {
          fail(
            `${join(name, "dist", "core.js")} is out of date; run scripts/actions.fsh`,
          );
        }
        if (readText(join(name, "dist", "core.d.ts")) !== readText(dts)) {
          fail(
            `${join(name, "dist", "core.d.ts")} is out of date; run scripts/actions.fsh`,
          );
        }
        console.log(`ok ${name}`);
      } finally {
        try {
          rmSync(dir, { recursive: true, force: true });
        } catch {
          // Best-effort cleanup.
        }
      }
    }
  }
}
