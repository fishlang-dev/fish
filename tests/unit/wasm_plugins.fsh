// std:wasm's runtime half: which programs get the vendored WebAssembly runtime, and for which
// targets it is built.
import { callsWasm, runtimeUnits } from "../../src/main.fsh";
import { type Target } from "../../src/target.fsh";

const CALL = `  %h = call i64 @"fsh_rt_wasm_load"(ptr %p, i64 8, i64 0, ptr %e, i64 256)`;

function target(triple: string): Target {
  return { triple, compile: ["-target", triple], link: [], ar: "llvm-ar" };
}

test("only a program calling std:wasm's runtime gets the plugin runtime", () => {
  assert(callsWasm([CALL]), "a call of the loader");
  assert(
    !callsWasm([`declare i64 @"fsh_rt_wasm_load"(ptr, i64, i64, ptr, i64)`]),
    "a declaration alone",
  );
  try {
    const names = runtimeUnits([CALL], false).map((u) => u.name);
    assert(
      names.includes("wasm") &&
        names.includes("wamr-wasm_interp_classic") &&
        names.includes("wamr-invoke"),
      `units: ${names.join(", ")}`,
    );
    assert(
      !runtimeUnits([""], false).some(
        (u) => u.name === "wasm" || u.name.startsWith("wamr-"),
      ),
      "a program not calling it",
    );
  } catch (e) {
    assert(false, e.message);
  }
});

test("the plugin runtime is built for the platform and CPU of the target", () => {
  try {
    const linux = runtimeUnits(
      [CALL],
      false,
      false,
      target("x86_64-unknown-linux-gnu"),
    );
    const glue = linux.find((u) => u.name === "wasm")!;
    assert(
      glue.args.includes("-DBH_PLATFORM_LINUX") &&
        glue.args.includes("-DBUILD_TARGET_X86_64"),
      `flags: ${glue.args.join(" ")}`,
    );
    const invoke = linux.find((u) => u.name === "wamr-invoke")!;
    assert(
      invoke.args.some((a) => a.endsWith("invokeNative_em64.s")),
      "x86-64's call stub",
    );
    const mac = runtimeUnits(
      [CALL],
      false,
      false,
      target("aarch64-apple-darwin"),
    );
    assert(
      mac.find((u) => u.name === "wasm")!.args.includes("-DBH_PLATFORM_DARWIN"),
      "macOS's platform layer",
    );
    assert(
      mac.some((u) => u.args.some((a) => a.endsWith("darwin/platform_init.c"))),
      "macOS's platform source",
    );
  } catch (e) {
    assert(false, e.message);
  }
});

test("a target the plugin runtime isn't vendored for is refused, naming it", () => {
  let said = "";
  try {
    runtimeUnits([CALL], false, false, target("wasm32-wasip1"));
  } catch (e) {
    said = e.message;
  }
  assert(
    said.includes("std:wasm's plugin runtime isn't built for wasm32-wasip1"),
    `said: ${said}`,
  );
});
