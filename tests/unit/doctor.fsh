// `fishc doctor`: the version parsing it decides by, and the command run on this machine, which
// builds Fish, so its required checks pass.
import { spawnSync } from "std:child_process";
import { clangArch, clangMajor } from "../../src/doctor.fsh";
import { fishcPath, same, text } from "./support.fsh";

test("clang's major version is read from Apple's, a distribution's and LLVM's wording", () => {
  same(
    `${clangMajor("Apple clang version 21.0.0 (clang-2100.3.34.2)") ?? (0 as usize)}`,
    "21",
    "Apple clang",
  );
  same(
    `${clangMajor("Ubuntu clang version 18.1.3 (1ubuntu1)") ?? (0 as usize)}`,
    "18",
    "Ubuntu's clang",
  );
  same(
    `${clangMajor("clang version 14.0.0") ?? (0 as usize)}`,
    "14",
    "LLVM's clang",
  );
  assert(clangMajor("gcc (GCC) 12.2.0") === undefined, "gcc read as clang");
});

test("each target's architecture is named as clang -print-targets names it", () => {
  same(
    [
      clangArch("x86_64-unknown-linux-musl"),
      clangArch("aarch64-apple-darwin"),
      clangArch("browser"),
      clangArch("lambda"),
      clangArch("thumbv7em-none-eabihf"),
    ]
      .map((a) => a ?? "")
      .join(" "),
    "x86-64 aarch64 wasm32 x86-64 thumb",
    "the architectures",
  );
  assert(
    clangArch("x86_64-w64-windows-gnu") === undefined,
    "a Windows target asks this clang",
  );
});

test("fishc doctor passes its required checks here and lists every target", () => {
  const run = spawnSync(fishcPath(), ["doctor"]);
  const out = text(run.stdout);
  same(
    `${run.status ?? -1}`,
    "0",
    `the exit code, with:\n${out}${text(run.stderr)}`,
  );
  assert(/^ok {4}clang: .*clang version \d+/m.test(out), out);
  assert(/^ok {4}linking: clang linked and ran a C program/m.test(out), out);
  assert(
    out.includes("\ntargets\n") &&
      out.includes("wasm32-wasip1") &&
      !out.includes("FAIL"),
    out,
  );
  const usage = spawnSync(fishcPath(), ["doctor", "extra"]);
  assert(
    usage.status === 2 &&
      text(usage.stderr).includes("usage: fishc doctor [--sysroot <dir>]"),
    text(usage.stderr),
  );
});
