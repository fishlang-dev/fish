// Audits all tracked non-Fish surface files in the repository, enforcing that every
// non-Fish file is explicitly classified (generated from Fish, bootstrap, minimal
// host adapter within its line ceiling, or reference) and optionally verifying all
// Fish surface generators with `--check-generators`.
//   fishc run scripts/outside_surfaces.fsh -- [--check-generators] [--json] [--fishc <path>]
import { spawnSync } from "std:child_process";
import { readFileSync } from "std:fs";
import { join, resolve } from "std:path";
import {
  auditFiles,
  auditPassed,
  classifyPath,
  countFileLines,
  defaultGeneratorChecks,
  formatJsonReport,
  formatTextReport,
  parseOutsideSurfacesArgs,
  type GeneratorCheck,
  type GeneratorCheckResult,
  type PathWithLines,
} from "./outside_surfaces_lib.fsh";

const USAGE =
  "usage: fishc run scripts/outside_surfaces.fsh -- [--check-generators] [--json] [--fishc <path>]";

function fail(message: string): never {
  console.error(`outside-surfaces: ${message}`);
  return process.exit(1);
}

function listTrackedFiles(root: string): string[] throws Error {
  const res = spawnSync("git", ["ls-files"], { cwd: root });
  if (res.status !== 0) {
    const err = new TextDecoder().decode(res.stderr).trim();
    throw new Error(`git ls-files failed: ${err}`);
  }
  const stdout = new TextDecoder().decode(res.stdout);
  let out: string[] = [];
  for (const raw of stdout.split("\n")) {
    const line = raw.trim();
    if (line !== "") out.push(line);
  }
  return out;
}

function runGeneratorChecks(
  root: string,
  fishc: string,
): GeneratorCheckResult[] {
  const checks = defaultGeneratorChecks();
  let results: GeneratorCheckResult[] = [];
  for (let i: usize = 0; i < checks.length; i++) {
    const c: Ref<GeneratorCheck> = checks[i]!;
    let cmdArgs: string[] = ["run", c.script, "--"];
    for (let j: usize = 0; j < c.args.length; j++) {
      cmdArgs.push(c.args[j]!);
    }
    if (c.usesFishcFlag) {
      cmdArgs.push("--fishc");
      cmdArgs.push(fishc);
    }
    const res = spawnSync(fishc, cmdArgs, { cwd: root });
    if (res.status === 0) {
      results.push({
        name: c.name,
        script: c.script,
        ok: true,
        detail: "ok",
      });
    } else {
      const err = new TextDecoder().decode(res.stderr).trim();
      const out = new TextDecoder().decode(res.stdout).trim();
      const detail =
        err !== ""
          ? err
          : out !== ""
            ? out
            : `exited with status ${res.status ?? -1}`;
      results.push({
        name: c.name,
        script: c.script,
        ok: false,
        detail,
      });
    }
  }
  return results;
}

function main(): void {
  const rawArgs = process.argv.slice(2);
  const envFishc = process.env.FISHC ?? "fishc";
  let parsed = { checkGenerators: false, json: false, fishc: "fishc" };
  try {
    parsed = parseOutsideSurfacesArgs(rawArgs, envFishc);
  } catch (e) {
    fail(`${e.message}\n${USAGE}`);
  }

  const root = resolve(import.meta.dir, "..");
  let tracked: string[] = [];
  try {
    tracked = listTrackedFiles(root);
  } catch (e) {
    fail(e.message);
  }

  let items: PathWithLines[] = [];
  for (let i: usize = 0; i < tracked.length; i++) {
    const rel = tracked[i]!;
    const kind = classifyPath(rel);
    if (kind.category === "ignored") continue;
    let lines: usize = 0;
    if (kind.category === "host-adapter") {
      try {
        const content = readFileSync(join(root, rel), "utf8");
        lines = countFileLines(content);
      } catch (e) {
        fail(`could not read ${rel}: ${e.message}`);
      }
    }
    items.push({ path: rel, lines });
  }

  const summary = auditFiles(items);
  const genResults: GeneratorCheckResult[] = parsed.checkGenerators
    ? runGeneratorChecks(root, parsed.fishc)
    : [];

  if (parsed.json) {
    console.log(formatJsonReport(summary, genResults));
  } else {
    console.log(formatTextReport(summary, genResults));
  }

  if (!auditPassed(summary, genResults)) {
    process.exit(1);
  }
}
