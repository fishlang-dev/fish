// Package templates (`api`, `cli`, `worker`, `lib`): scaffolding each template into a fresh
// directory, building it, running its binary or benchmarks, and running its own tests.
import { spawnSync } from "std:child_process";
import { existsSync, mkdirSync } from "std:fs";
import { join } from "std:path";
import { usageOf } from "../../src/commands.fsh";
import { createPackage } from "../../src/manifest.fsh";
import { TEMPLATES, templateFor } from "../../src/templates.fsh";
import { fishc, read, removed, same, scratch, text } from "./support.fsh";

function scaffold(root: string, name: string, template: string): string {
  const dir = join(root, name);
  try {
    mkdirSync(dir, { recursive: true });
    const picked = templateFor(template, name);
    assert(picked !== undefined, `missing template '${template}'`);
    const isLib = picked!.lib === true;
    createPackage(dir, name, isLib, picked!);
  } catch (e) {
    assert(false, `can't scaffold ${template}: ${e.message}`);
  }
  return dir;
}

test("template registry and CLI usage list api, cli, worker and lib", () => {
  same(TEMPLATES.join(", "), "api, cli, worker, lib", "TEMPLATES");
  assert(
    templateFor("web", "other") === undefined,
    "unknown template should return undefined",
  );
  assert(
    usageOf("new").includes("[--template api|cli|worker|lib]"),
    `new usage: ${usageOf("new")}`,
  );
  assert(
    usageOf("init").includes("[--template api|cli|worker|lib]"),
    `init usage: ${usageOf("init")}`,
  );
});

test(
  "cli template scaffolds a parseArgs CLI package that builds, runs and passes its tests",
  () => {
    const root = scratch("fish-tpl-cli-");
    try {
      const p = scaffold(root, "greeter", "cli");
      for (const f of [
        "fish.toml",
        "README.md",
        "src/main.fsh",
        "src/format.fsh",
        "tests/cli.fsh",
      ]) {
        assert(existsSync(join(p, f)), `no ${f}`);
      }
      assert(
        read(join(p, "README.md")).startsWith("# greeter\n"),
        "the README's name",
      );
      same(read(join(p, ".gitignore")), "/target\n", "the .gitignore");
      const built = fishc(p, ["build"]);
      assert(built.code === 0, `build failed: ${built.err}`);
      const bin = join(p, "target", "debug", "greeter");
      const help = spawnSync(bin, ["--help"], { cwd: p });
      assert(
        help.status === 0 &&
          text(help.stdout).includes("--name <text>") &&
          text(help.stdout).includes("--shout"),
        `--help failed: ${text(help.stdout)}${text(help.stderr)}`,
      );
      const greeted = spawnSync(
        bin,
        ["--name", "Fish", "--count", "2", "--shout", "aboard"],
        { cwd: p },
      );
      assert(
        greeted.status === 0 &&
          text(greeted.stdout) === "HELLO, FISH! ABOARD\nHELLO, FISH! ABOARD\n",
        `cli run failed: ${text(greeted.stdout)}${text(greeted.stderr)}`,
      );
      const tested = fishc(p, ["test"]);
      assert(
        tested.code === 0 && tested.out.includes("2 passed, 0 failed"),
        `tests failed: ${tested.out}${tested.err}`,
      );
    } finally {
      removed(root);
    }
  },
  { timeout: 180_000 },
);

test(
  "worker template scaffolds a spawnWorker package that builds, runs and passes its tests",
  () => {
    const root = scratch("fish-tpl-worker-");
    try {
      const p = scaffold(root, "jobs", "worker");
      for (const f of [
        "fish.toml",
        "README.md",
        "src/main.fsh",
        "src/job.fsh",
        "tests/worker.fsh",
      ]) {
        assert(existsSync(join(p, f)), `no ${f}`);
      }
      assert(
        read(join(p, "README.md")).startsWith("# jobs\n"),
        "the README's name",
      );
      same(read(join(p, ".gitignore")), "/target\n", "the .gitignore");
      const built = fishc(p, ["build"]);
      assert(built.code === 0, `build failed: ${built.err}`);
      const bin = join(p, "target", "debug", "jobs");
      const ran = spawnSync(bin, [], { cwd: p });
      assert(
        ran.status === 0 &&
          text(ran.stdout).includes("job 1: 3 words, 15 bytes") &&
          text(ran.stdout).includes("job 2: 6 words, 34 bytes"),
        `worker run failed: ${text(ran.stdout)}${text(ran.stderr)}`,
      );
      const tested = fishc(p, ["test"]);
      assert(
        tested.code === 0 && tested.out.includes("2 passed, 0 failed"),
        `tests failed: ${tested.out}${tested.err}`,
      );
    } finally {
      removed(root);
    }
  },
  { timeout: 180_000 },
);

test(
  "lib template scaffolds a library package with tests and bench() blocks",
  () => {
    const root = scratch("fish-tpl-lib-");
    try {
      const p = scaffold(root, "mathkit", "lib");
      for (const f of [
        "fish.toml",
        "README.md",
        "src/lib.fsh",
        "tests/lib.fsh",
        "benches/lib.fsh",
      ]) {
        assert(existsSync(join(p, f)), `no ${f}`);
      }
      assert(
        !existsSync(join(p, "src", "main.fsh")),
        "a library got a main.fsh",
      );
      assert(
        read(join(p, "README.md")).startsWith("# mathkit\n"),
        "the README's name",
      );
      assert(
        read(join(p, "fish.toml")).includes(`lib = "src/lib.fsh"`),
        "the manifest's lib field",
      );
      same(read(join(p, ".gitignore")), "/target\n", "the .gitignore");
      const built = fishc(p, ["build", "src/lib.fsh", "--lib"]);
      assert(built.code === 0, `library build failed: ${built.err}`);
      const tested = fishc(p, ["test"]);
      assert(
        tested.code === 0 && tested.out.includes("3 passed, 0 failed"),
        `tests failed: ${tested.out}${tested.err}`,
      );
      const listed = fishc(p, ["bench", "--list"]);
      assert(
        listed.code === 0 &&
          listed.out.includes("benches/lib.fsh > gcd 1071 and 462") &&
          listed.out.includes("benches/lib.fsh > sumTo 1000"),
        `bench --list failed: ${listed.out}${listed.err}`,
      );
      const benched = fishc(p, ["bench"]);
      assert(
        benched.code === 0 &&
          benched.out.includes("benches/lib.fsh > gcd 1071 and 462:") &&
          benched.out.includes("benches/lib.fsh > sumTo 1000:"),
        `bench run failed: ${benched.out}${benched.err}`,
      );
    } finally {
      removed(root);
    }
  },
  { timeout: 180_000 },
);
