// The golden runner's build cache: which programs it keeps, and what their keys hold.
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { buildKey, cacheable, keep, keptBuild } from "../goldencache.fsh";
import type { Outcome, Program } from "../harness.fsh";

const DONE: Outcome = {
  failed: false,
  printed: "",
  warnings: [],
  notes: [],
  stdout: "",
  stderr: "warned\n",
  exitCode: 0,
  signal: "",
  timedOut: false,
};

test("a program reading files beside it or naming its own path is not kept", () => {
  assert(cacheable("function main(): void {}"), "a plain program");
  assert(!cacheable(`import { x } from "./other.fsh";`), "a relative import");
  assert(!cacheable(`const t = readText("../data.txt");`), "a parent path");
  assert(!cacheable("console.log(import.meta.dir);"), "import.meta");
});

test("a build's key changes with its source, its flags and its name, and nothing else", () => {
  try {
    const p: Program = {
      name: "a.fsh > one",
      label: "one.fsh",
      file: "/x/cases/a/one.fsh",
      src: "function main(): void {}",
      problem: "",
    };
    const moved: Program = { ...p, file: "/elsewhere/cases/a/one.fsh" };
    const edited: Program = { ...p, src: "function main(): void { }" };
    const renamed: Program = { ...p, name: "a.fsh > two" };
    const base = buildKey(["build", "one.fsh"], p);
    assert(
      buildKey(["build", "one.fsh"], moved) === base,
      "a case in another temporary directory keys the same",
    );
    assert(buildKey(["build", "one.fsh"], edited) !== base, "an edit");
    assert(buildKey(["build", "one.fsh", "--release"], p) !== base, "a flag");
    assert(buildKey(["build", "one.fsh"], renamed) !== base, "a name");
  } catch (e) {
    assert(false, e.message);
  }
});

test("a directory program's key covers every file under it", () => {
  try {
    const dir = mkdtempSync(join(tmpdir(), "fishc-goldencache-"));
    mkdirSync(join(dir, "prog", "lib"), { recursive: true });
    writeFileSync(join(dir, "prog", "main.fsh"), "function main(): void {}");
    writeFileSync(join(dir, "prog", "lib", "util.fsh"), "export const x = 1;");
    const p: Program = {
      name: "prog",
      label: "prog",
      file: join(dir, "prog", "main.fsh"),
      src: "function main(): void {}",
      problem: "",
    };
    const before = buildKey(["build", "main.fsh"], p);
    writeFileSync(join(dir, "prog", "lib", "util.fsh"), "export const x = 2;");
    const after = buildKey(["build", "main.fsh"], p);
    rmSync(dir, { recursive: true, force: true });
    assert(before !== after, "an imported file's edit changes the key");
  } catch (e) {
    assert(false, e.message);
  }
});

test("a kept build reads back as it was, with its binary beside it", () => {
  try {
    const dir = mkdtempSync(join(tmpdir(), "fishc-goldencache-"));
    const out = join(dir, "built");
    writeFileSync(out, "binary");
    const p: Program = {
      name: "a.fsh > one",
      label: "one.fsh",
      file: join(dir, "one.fsh"),
      src: "",
      problem: "",
    };
    const entry = join(dir, "entry");
    assert(keptBuild(entry) === undefined, "nothing is kept yet");
    const at = keep(entry, DONE, out, p);
    const back = keptBuild(entry);
    const timedOut = keep(
      join(dir, "slow"),
      { ...DONE, timedOut: true },
      out,
      p,
    );
    const slow = keptBuild(join(dir, "slow"));
    rmSync(dir, { recursive: true, force: true });
    assert(at === join(entry, "a.fsh_one"), at);
    assert(
      back !== undefined && back!.stderr === "warned\n" && back!.exitCode === 0,
      "the build's output",
    );
    assert(
      timedOut === out && slow === undefined,
      "a build that timed out is not kept",
    );
  } catch (e) {
    assert(false, e.message);
  }
});
