// `fishc <file.fsh>` and `#!/usr/bin/env fishc` scripts, run as the native fishc, and the cache
// that keeps a script's binary between runs.
import { spawnSync } from "std:child_process";
import { chmodSync, existsSync, statSync, writeFileSync } from "std:fs";
import { dirname, join } from "std:path";
import { scriptDir } from "../../src/scripts.fsh";
import {
  fishcPath,
  removed,
  root as repo,
  same,
  scratch,
  text,
} from "./support.fsh";

// Runs `file` itself with `args`, with the tested fishc first on PATH for its `#!` line.
function executed(
  file: string,
  args: string[],
): { code: i64; out: string; err: string } {
  const path = `${dirname(fishcPath())}:${process.env.PATH ?? ""}`;
  const run = spawnSync("env", [`PATH=${path}`, file, ...args], {
    cwd: dirname(file),
  });
  return {
    code: run.status ?? -1,
    out: text(run.stdout),
    err: text(run.stderr),
  };
}

test(
  "a #! script runs with its arguments, built once and rebuilt when it or an import changes",
  () => {
    const root = scratch("fish-script-");
    const script = join(root, "greet.fsh");
    try {
      removed(scriptRuns(root, script));
    } catch (e) {
      assert(false, `the script's files: ${e.message}`);
    }
    removed(root);
  },
  { timeout: 120_000 },
);

// Gives the script's cache directory, for the test to remove.
/** @throws {IoError} */
function scriptRuns(root: string, script: string): string {
  writeFileSync(join(root, "name.fsh"), `export const NAME = "fish";\n`);
  writeFileSync(
    script,
    `#!/usr/bin/env fishc\nimport { NAME } from "./name.fsh";\nfunction main() {\n  console.log(NAME, process.argv.slice(2).join(" "));\n  process.exit(3);\n}\n`,
  );
  chmodSync(script, 0o755);
  const first = executed(script, ["a", "--help"]);
  same(
    `${first.code} ${first.out}${first.err}`,
    "3 fish a --help\n",
    "the first run",
  );
  const record = join(scriptDir(script), "record");
  assert(existsSync(record), "no record was kept");
  const kept = statSync(record).mtimeMs;
  const second = executed(script, ["b"]);
  same(
    `${second.code} ${second.out}${second.err}`,
    "3 fish b\n",
    "the second run",
  );
  assert(
    statSync(record).mtimeMs === kept,
    "the second run built the script again",
  );
  writeFileSync(join(root, "name.fsh"), `export const NAME = "shark";\n`);
  const edited = executed(script, []);
  same(
    `${edited.code} ${edited.out}${edited.err}`,
    "3 shark \n",
    "the run after an import changed",
  );
  writeFileSync(script, `function main() { const x: i64 = "no"; }\n`);
  const broken = spawnSync(fishcPath(), [script], { cwd: root });
  assert(
    broken.status === 1 && text(broken.stderr).includes("error[E0101]"),
    `a script that doesn't compile: ${text(broken.stderr)}`,
  );
  return scriptDir(script);
}

test(
  "the golden runner lists its slowest programs with --slowest, and takes --fail-fast and --no-retry",
  () => {
    const run = spawnSync(
      fishcPath(),
      [
        "run",
        join(repo(), "tests", "run.fsh"),
        "--",
        "--fishc",
        fishcPath(),
        "--jobs",
        "1",
        "--fail-fast",
        "--no-retry",
        "--slowest",
        "1",
        "fs_readdir_file_types_missing",
      ],
      { cwd: repo() },
    );
    const out = text(run.stdout);
    same(
      String(run.status ?? -1),
      "0",
      `the exit code, with stdout:\n${out}${text(run.stderr)}`,
    );
    assert(
      /^slowest 1:\n  \d+\.\ds fs\.fsh > fs_readdir_file_types_missing\n\n1 pass, 0 fail, 1 programs in \d+s\n$/.test(
        out,
      ),
      out,
    );
  },
  { timeout: 300_000 },
);

test(
  "the differential script runs programs in parallel under --jobs and prints a JSON summary with --json",
  () => {
    const dir = scratch("fish-bun-");
    // A stand-in for Bun that prints what each program expects, so every program compared is the same.
    try {
      writeFileSync(
        join(dir, "bun"),
        `#!/bin/sh\nif [ "$1" = "--version" ]; then echo 9.9.9; exit 0; fi\nsed -n 's|^// expect: ||p' "$2"\n`,
      );
      chmodSync(join(dir, "bun"), 0o755);
    } catch (e) {
      assert(false, `the stand-in Bun: ${e.message}`);
    }
    const run = spawnSync(
      "env",
      [
        `PATH=${dir}:${process.env.PATH ?? ""}`,
        fishcPath(),
        "run",
        join(repo(), "scripts", "differential.fsh"),
        "--",
        "--jobs",
        "2",
        "--json",
        "fs_cp",
      ],
      { cwd: repo() },
    );
    const out = text(run.stdout);
    removed(dir);
    same(
      String(run.status ?? -1),
      "0",
      `the exit code, with stdout:\n${out}${text(run.stderr)}`,
    );
    assert(
      /^\{"bun":"9\.9\.9","differListed":0,"notCompared":0,"notTypeScript":0,"same":2,"seconds":\d+,"stale":\[\],"unexpected":\[\]\}\n$/.test(
        out,
      ),
      out,
    );
  },
  { timeout: 300_000 },
);

test(
  "the build script refuses a sanitizer other than address or thread before it touches stage 0",
  () => {
    const dir = scratch("fish-build-");
    const run = spawnSync(
      fishcPath(),
      [
        "run",
        join(repo(), "scripts", "build.fsh"),
        "--",
        "--sanitize",
        "memory",
        "-o",
        join(dir, "fishc"),
      ],
      { cwd: repo() },
    );
    const err = text(run.stderr);
    removed(dir);
    same(String(run.status ?? -1), "1", `the exit code, with stderr:\n${err}`);
    assert(
      err.includes("build: --sanitize takes address or thread, not 'memory'\n"),
      err,
    );
  },
  { timeout: 120_000 },
);
