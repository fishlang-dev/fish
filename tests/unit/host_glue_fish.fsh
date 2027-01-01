// Verifies that all six host glue generators (addon, python, dev, mobile, component, mcu) emit
// valid Fish --lib source that compiles cleanly to LLVM IR and a native object file with the
// expected C-ABI exported symbols.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { addonOf } from "../../src/addon.fsh";
import { componentOf } from "../../src/component.fsh";
import { HANDLERS_FISH, HOST_FISH } from "../../src/dev.fsh";
import { boardSource, startupShim } from "../../src/mcu.fsh";
import { mobileOf } from "../../src/mobile.fsh";
import { pythonOf } from "../../src/python.fsh";
import { fishc, removed, scratch, text } from "./support.fsh";

function compileLibGlue(
  root: string,
  name: string,
  source: string,
  expectedExports: string[],
): void {
  const fshPath = join(root, `${name}.fsh`);
  const llPath = join(root, `${name}.ll`);
  const objPath = join(root, `${name}.o`);
  try {
    writeFileSync(fshPath, source);
  } catch (e) {
    assert(false, `writing ${name}.fsh: ${e.message}`);
  }
  const built = fishc(root, ["build", "--lib", "--emit-llvm", fshPath]);
  assert(
    built.code === 0,
    `${name}: fishc build --lib --emit-llvm failed (code ${built.code}):\n${built.err}`,
  );
  const ir = built.out;
  for (const sym of expectedExports) {
    assert(
      ir.includes(`@"${sym}"(`),
      `${name}: LLVM IR missing C-ABI export '${sym}'`,
    );
  }
  try {
    writeFileSync(llPath, ir);
  } catch (e) {
    assert(false, `writing ${name}.ll: ${e.message}`);
  }
  const cc = spawnSync("clang", [
    "-c",
    "-Wno-override-module",
    "-x",
    "ir",
    llPath,
    "-o",
    objPath,
  ]);
  assert(
    cc.status === 0,
    `${name}: clang -c failed:\n${text(cc.stderr)}`,
  );
}

test("addon host glue compiles as Fish --lib with N-API C-ABI exports", () => {
  const root = scratch("fish-host-glue-addon-");
  const sample = `export function add(a: i64, b: i64): i64 { return a + b; }
export async function later(n: i64): Promise<i64> { return n; }
`;
  let glue = "";
  try {
    glue = addonOf(sample, "./sample.fsh").glue;
  } catch (e) {
    assert(false, `addonOf: ${e.message}`);
  }
  compileLibGlue(root, "addon_glue", glue, [
    "napi_register_module_v1",
    "fishaddon_arg",
    "fishaddon_kind",
    "fishaddon_make_number",
    "fishaddon_deferred",
    "fishaddon_settle",
  ]);
  removed(root);
});

test("python host glue compiles as Fish --lib with CPython C-ABI exports", () => {
  const root = scratch("fish-host-glue-python-");
  const sample = `export function add(a: i64, b: i64): i64 { return a + b; }
export function greet(name: string): string { return name; }
`;
  let glue = "";
  try {
    glue = pythonOf(sample, "./sample.fsh", "sample").glue;
  } catch (e) {
    assert(false, `pythonOf: ${e.message}`);
  }
  compileLibGlue(root, "python_glue", glue, [
    "PyInit_sample",
    "fishpy_arg",
    "fishpy_kind",
    "fishpy_fits",
    "fishpy_make_long",
    "fishpy_raise",
  ]);
  removed(root);
});

test("dev host and handlers glue compile as Fish --lib with C-ABI exports", () => {
  const root = scratch("fish-host-glue-dev-");
  compileLibGlue(root, "dev_handlers_glue", HANDLERS_FISH, [
    "fishdev_h_attach",
    "fishdev_h_state",
    "fishdev_h_keep",
    "fishdev_h_next",
    "fishdev_h_request",
    "fishdev_h_reply",
    "fishdev_h_listen",
  ]);
  compileLibGlue(root, "dev_host_glue", HOST_FISH, [
    "fishdev_strip_ansi",
    "fishdev_glue_start",
    "fishdev_glue_port",
    "fishdev_glue_hostname",
    "fishdev_glue_call",
    "fishdev_glue_free",
    "fishdev_glue_page",
    "fishdev_glue_state",
  ]);
  removed(root);
});

test("mobile base and JNI glue compile as Fish --lib with C-ABI exports", () => {
  const root = scratch("fish-host-glue-mobile-");
  const sample = `export function add(a: i64, b: i64): i64 { return a + b; }
export function greet(name: string): string { return name; }
export function small(n: u8): u8 { return n; }
`;
  let glue = "";
  let jni = "";
  try {
    const made = mobileOf(sample, "./sample.fsh", "sample");
    glue = made.glue;
    jni = made.jni;
  } catch (e) {
    assert(false, `mobileOf: ${e.message}`);
  }
  compileLibGlue(root, "mobile_glue", glue, [
    "fishmobile_copy",
    "fishmobile_give",
    "fishmobile_result",
  ]);
  compileLibGlue(root, "mobile_jni_glue", jni, [
    "fishmobile_copy",
    "fishmobile_give",
    "fishmobile_result",
    "Java_fish_sample_Sample_nativeAdd",
    "Java_fish_sample_Sample_nativeGreet",
    "Java_fish_sample_Sample_nativeSmall",
  ]);
  removed(root);
});

test("component canonical ABI glue compiles as Fish --lib with C-ABI exports", () => {
  const root = scratch("fish-host-glue-component-");
  const sample = `interface Calc {
  add(a: i32, b: i32): i32;
  greet(name: string): string;
}
@component.import declare interface Host {
  scale(n: i32): i32;
  echo(s: string): string;
}
@component.export class CalcImpl implements Calc {
  add(a: i32, b: i32): i32 { return Host.scale(a + b); }
  greet(name: string): string { return Host.echo(name); }
}
`;
  let glue = "";
  try {
    glue = componentOf(sample, "./calc.fsh", "calc", "calc-app").glue;
  } catch (e) {
    assert(false, `componentOf: ${e.message}`);
  }
  compileLibGlue(root, "component_glue", glue, [
    "fishwit_alloc",
    "fishwit_mark",
    "fishwit_release",
    "fishwit_free",
    "fishwit_cabi_realloc",
    "fishwit_import_Host_scale",
    "fishwit_import_Host_echo",
    "fishwit_x_0_0",
    "fishwit_x_0_1",
    "fishwit_post_0_1",
  ]);
  removed(root);
});

test("mcu board glue compiles as Fish --lib both with and without arena", () => {
  const root = scratch("fish-host-glue-mcu-");
  compileLibGlue(root, "mcu_board_bare", boardSource(undefined), [
    "mcu_memcpy",
    "mcu_memmove",
    "mcu_memset",
    "mcu_memcmp",
    "mcu_init_memory",
    "mcu_panic",
    "mcu_panic_bounds",
    "mcu_exit_code",
  ]);
  compileLibGlue(root, "mcu_board_arena", boardSource(4096), [
    "mcu_memcpy",
    "mcu_alloc",
    "mcu_free",
    "mcu_calloc",
    "mcu_realloc",
    "mcu_array_detach",
    "mcu_array_reserve",
    "mcu_array_grow",
    "mcu_array_alloc",
    "mcu_array_zeroed",
    "mcu_bytes_copy",
  ]);
  const shimBare = startupShim(undefined);
  assert(
    !shimBare.includes("fsh_mcu_halt_hw") && shimBare.includes("mcu_halt_hw"),
    "mcu startup shim calls mcu_halt_hw",
  );
  const bareIr = fishc(root, [
    "build",
    "--lib",
    "--emit-llvm",
    join(root, "mcu_board_bare.fsh"),
  ]);
  assert(
    bareIr.code === 0 &&
      !bareIr.out.includes("__atomic_") &&
      !bareIr.out.includes("atomicrmw"),
    "mcu bare board IR has no libatomic calls",
  );
  const arenaIr = fishc(root, [
    "build",
    "--lib",
    "--emit-llvm",
    join(root, "mcu_board_arena.fsh"),
  ]);
  assert(
    arenaIr.code === 0 &&
      !arenaIr.out.includes("__atomic_") &&
      !arenaIr.out.includes("atomicrmw"),
    "mcu arena board IR has no libatomic calls",
  );
  removed(root);
});
