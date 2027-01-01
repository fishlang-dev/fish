// C-ABI Fish runtime unit for Unicode case mapping, matching src/runtime/casing.c.
// Exports only fsh_rt_str_case so this module compiles cleanly as a standalone runtime
// object (`--lib --runtime-unit-obj --emit-obj`).
import { strCase } from "./strings_core.fsh";

export function fsh_rt_str_case(s: MutPtr<u8>, upper: i32): MutPtr<u8> {
  return strCase(s, upper);
}
