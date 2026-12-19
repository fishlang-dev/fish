// `fishc compare`: the comparison in process, and the command run as the native fishc with a fake
// `bun` on PATH, a shell script running the "original" with sh, so no test needs Bun.
import { spawnSync } from "std:child_process";
import { chmodSync, mkdirSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { comparison } from "../../src/compare.fsh";
import { fishcPath, removed, same, scratch, text } from "./support.fsh";

test("streams that match are same, and the first differing line is shown quoted", () => {
  const a = { stdout: "one\ntwo\n", stderr: "", exit: "0" };
  const matched = comparison(a, a);
  assert(matched.same, "a run matches itself");
  same(
    matched.report,
    "stdout: same\nstderr: same\nexit code: same (0)\nthe port matches the original\n",
    "the matching report",
  );
  const b = { stdout: "one\ntwo \n", stderr: "oops\n", exit: "signal SIGSEGV" };
  const differed = comparison(a, b);
  assert(!differed.same, "the runs differ");
  same(
    differed.report,
    'stdout: differs at line 2\n  original: "two"\n  port:     "two "\nstderr: differs at line 1\n  original: ""\n  port:     "oops"\nexit code: differs\n  original: 0\n  port:     signal SIGSEGV\nthe port differs from the original in stdout, stderr, exit code\n',
    "the differing report",
  );
  same(
    comparison(
      { stdout: "a\n", stderr: "", exit: "0" },
      { stdout: "a\nb\n", stderr: "", exit: "0" },
    )
      .report.split("\n")
      .slice(0, 3)
      .join("\n"),
    'stdout: differs at line 2\n  original: ""\n  port:     "b"',
    "a line only one printed",
  );
});

function compareIn(
  dir: string,
  args: string[],
  path: string,
  stdin: string,
): [i64, string, string] {
  const run = spawnSync(fishcPath(), ["compare", ...args], {
    cwd: dir,
    env: { PATH: path, HOME: process.env.HOME ?? "" },
    input: stdin,
  });
  assert(
    run.error === null,
    `can't run ${fishcPath()}: ${run.error?.message ?? ""}`,
  );
  return [run.status ?? -1, text(run.stdout), text(run.stderr)];
}

test(
  "fishc compare runs both with the same arguments and stdin",
  () => {
    const dir = scratch("fish-compare-");
    const bin = join(dir, "bin");
    try {
      mkdirSync(bin);
      writeFileSync(join(bin, "bun"), '#!/bin/sh\nshift\nexec sh "$@"\n');
      chmodSync(join(bin, "bun"), 0o755);
      writeFileSync(join(dir, "same.ts"), "printf '%s\\n' \"$@\"\ncat\n");
      writeFileSync(join(dir, "other.ts"), "echo nope >&2\nexit 3\n");
      writeFileSync(
        join(dir, "port.fsh"),
        'import { readFileSync } from "node:fs";\nfunction main(): void throws IoError {\n  for (const a of process.argv.slice(2)) console.log(a);\n  process.stdout.write(new TextDecoder().decode(readFileSync(0)));\n}\n',
      );
    } catch (e) {
      assert(false, `can't write the programs: ${e.message}`);
    }
    const path = `${bin}:${process.env.PATH ?? ""}`;
    const [code, out, err] = compareIn(
      dir,
      ["same.ts", "port.fsh", "--", "x", "--y"],
      path,
      "in\n",
    );
    same(
      `${code} ${out}${err}`,
      "0 stdout: same\nstderr: same\nexit code: same (0)\nthe port matches the original\n",
      "a matching port",
    );
    const [code2, out2, _err2] = compareIn(
      dir,
      ["other.ts", "port.fsh", "--", "x"],
      path,
      "",
    );
    same(
      `${code2} ${out2}`,
      '1 stdout: differs at line 1\n  original: ""\n  port:     "x"\nstderr: differs at line 1\n  original: "nope"\n  port:     ""\nexit code: differs\n  original: 3\n  port:     0\nthe port differs from the original in stdout, stderr, exit code\n',
      "a differing port",
    );
    const [code3, out3, err3] = compareIn(
      dir,
      ["same.ts", "port.fsh"],
      "/nonexistent",
      "",
    );
    same(
      `${code3} ${out3}${err3}`,
      "2 fishc compare: running the original needs Bun; install it so 'bun' is on PATH\n",
      "no bun on PATH",
    );
    removed(dir);
  },
  { timeout: 120_000 },
);
