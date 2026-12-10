// case: wasm_plugin_calls
// expect: add(i32, i32) -> [i32]
// expect: mul(i64, i64) -> [i64]
// expect: mix(f32, f64) -> [f64]
// expect: pair(i32) -> [i32, f32]
// expect: spin() -> []
// expect: grow(i32) -> [i32]
// expect: trap() -> []
// expect: deep(i32) -> [i32]
// expect: 42
// expect: -2147483648
// expect: 9000000000
// expect: 1.75
// expect: 2 i32 7 f32 0.5
import { Plugin, WasmError, WasmValue } from "std:wasm";
const MODULE: u8[] = [0, 97, 115, 109, 1, 0, 0, 0, 1, 33, 6, 96, 2, 127, 127, 1, 127, 96, 2, 126, 126, 1, 126, 96, 2, 125, 124, 1, 124, 96, 1, 127, 2, 127, 125, 96, 0, 0, 96, 1, 127, 1, 127, 3, 9, 8, 0, 1, 2, 3, 4, 5, 4, 5, 5, 4, 1, 1, 1, 4, 7, 54, 8, 3, 97, 100, 100, 0, 0, 3, 109, 117, 108, 0, 1, 3, 109, 105, 120, 0, 2, 4, 112, 97, 105, 114, 0, 3, 4, 115, 112, 105, 110, 0, 4, 4, 103, 114, 111, 119, 0, 5, 4, 116, 114, 97, 112, 0, 6, 4, 100, 101, 101, 112, 0, 7, 10, 62, 8, 7, 0, 32, 0, 32, 1, 106, 11, 7, 0, 32, 0, 32, 1, 126, 11, 8, 0, 32, 0, 187, 32, 1, 160, 11, 9, 0, 32, 0, 67, 0, 0, 0, 63, 11, 7, 0, 3, 64, 12, 0, 11, 11, 6, 0, 32, 0, 64, 0, 11, 3, 0, 0, 11, 6, 0, 32, 0, 16, 7, 11, 0, 14, 4, 110, 97, 109, 101, 1, 7, 1, 7, 4, 100, 101, 101, 112];
function main() throws WasmError {
  let p = Plugin.load(MODULE);
  for (const f of p.functions()) console.log(`${f.name}(${f.params.join(", ")}) -> [${f.results.join(", ")}]`);
  console.log(p.call("add", [WasmValue.i32(2), WasmValue.i32(40)])[0].asI32());
  console.log(p.call("add", [WasmValue.i32(2147483647), WasmValue.i32(1)])[0].asI32());
  console.log(p.call("mul", [WasmValue.i64(3000000000), WasmValue.i64(3)])[0].asI64());
  console.log(p.call("mix", [WasmValue.f32(1.5), WasmValue.f64(0.25)])[0].asF64());
  const pair = p.call("pair", [WasmValue.i32(7)]);
  console.log(`${pair.length} ${pair[0].type} ${pair[0].asI32()} ${pair[1].type} ${pair[1].asF32()}`);

}
// case: wasm_plugin_limits
// expect: 'spin' trapped: the plugin ran out of fuel
// expect: 1
// expect: -1
// expect: 'trap' trapped: unreachable
// expect: 'deep' trapped: wasm operand stack overflow
// expect: 'add' takes (i32, i32), not (i32)
// expect: 'add' takes (i32, i32), not (i32, i64)
// expect: the plugin exports no function 'missing' taking and giving only i32, i64, f32 and f64
// expect: 2
// expect: 1
// expect: -1
import { Plugin, WasmError, WasmValue } from "std:wasm";
const MODULE: u8[] = [0, 97, 115, 109, 1, 0, 0, 0, 1, 33, 6, 96, 2, 127, 127, 1, 127, 96, 2, 126, 126, 1, 126, 96, 2, 125, 124, 1, 124, 96, 1, 127, 2, 127, 125, 96, 0, 0, 96, 1, 127, 1, 127, 3, 9, 8, 0, 1, 2, 3, 4, 5, 4, 5, 5, 4, 1, 1, 1, 4, 7, 54, 8, 3, 97, 100, 100, 0, 0, 3, 109, 117, 108, 0, 1, 3, 109, 105, 120, 0, 2, 4, 112, 97, 105, 114, 0, 3, 4, 115, 112, 105, 110, 0, 4, 4, 103, 114, 111, 119, 0, 5, 4, 116, 114, 97, 112, 0, 6, 4, 100, 101, 101, 112, 0, 7, 10, 62, 8, 7, 0, 32, 0, 32, 1, 106, 11, 7, 0, 32, 0, 32, 1, 126, 11, 8, 0, 32, 0, 187, 32, 1, 160, 11, 9, 0, 32, 0, 67, 0, 0, 0, 63, 11, 7, 0, 3, 64, 12, 0, 11, 11, 6, 0, 32, 0, 64, 0, 11, 3, 0, 0, 11, 6, 0, 32, 0, 16, 7, 11, 0, 14, 4, 110, 97, 109, 101, 1, 7, 1, 7, 4, 100, 101, 101, 112];
function attempt(p: Mut<Plugin>, name: string, args: WasmValue[]): void {
  try {
    p.call(name, args);
    console.log(`${name} returned`);
  } catch (e) {
    console.log((e as WasmError).message);
  }
}
function main() throws WasmError {
  let p = Plugin.load(MODULE, { maxMemoryPages: 2, fuel: 10000 });
  attempt(p, "spin", []);
  console.log(p.call("grow", [WasmValue.i32(1)])[0].asI32());
  console.log(p.call("grow", [WasmValue.i32(1)])[0].asI32());
  attempt(p, "trap", []);
  attempt(p, "deep", [WasmValue.i32(0)]);
  attempt(p, "add", [WasmValue.i32(1)]);
  attempt(p, "add", [WasmValue.i32(1), WasmValue.i64(1)]);
  attempt(p, "missing", []);
  console.log(p.call("add", [WasmValue.i32(1), WasmValue.i32(1)])[0].asI32());
  let unbounded = Plugin.load(MODULE);
  console.log(unbounded.call("grow", [WasmValue.i32(3)])[0].asI32());
  console.log(unbounded.call("grow", [WasmValue.i32(1)])[0].asI32());
}
// case: wasm_plugin_load_errors
// expect: the plugin is empty, not a WebAssembly module
// expect: WASM module load failed: unknown binary version
// expect: WASM module load failed: magic header not detected
// expect: loaded
// expect: maxMemoryPages is 1 to 65536, not 65537
// expect: fuel is 1 to 2147483647, not -5
// expect: fuel is 1 to 2147483647, not 4294967296
import { Plugin, WasmError } from "std:wasm";
const MODULE: u8[] = [0, 97, 115, 109, 1, 0, 0, 0, 1, 33, 6, 96, 2, 127, 127, 1, 127, 96, 2, 126, 126, 1, 126, 96, 2, 125, 124, 1, 124, 96, 1, 127, 2, 127, 125, 96, 0, 0, 96, 1, 127, 1, 127, 3, 9, 8, 0, 1, 2, 3, 4, 5, 4, 5, 5, 4, 1, 1, 1, 4, 7, 54, 8, 3, 97, 100, 100, 0, 0, 3, 109, 117, 108, 0, 1, 3, 109, 105, 120, 0, 2, 4, 112, 97, 105, 114, 0, 3, 4, 115, 112, 105, 110, 0, 4, 4, 103, 114, 111, 119, 0, 5, 4, 116, 114, 97, 112, 0, 6, 4, 100, 101, 101, 112, 0, 7, 10, 62, 8, 7, 0, 32, 0, 32, 1, 106, 11, 7, 0, 32, 0, 32, 1, 126, 11, 8, 0, 32, 0, 187, 32, 1, 160, 11, 9, 0, 32, 0, 67, 0, 0, 0, 63, 11, 7, 0, 3, 64, 12, 0, 11, 11, 6, 0, 32, 0, 64, 0, 11, 3, 0, 0, 11, 6, 0, 32, 0, 16, 7, 11, 0, 14, 4, 110, 97, 109, 101, 1, 7, 1, 7, 4, 100, 101, 101, 112];
function load(bytes: Ref<u8[]>, pages: i64, fuel: i64): void {
  try {
    if (pages === 0 && fuel === 0) Plugin.load(bytes);
    else if (fuel === 0) Plugin.load(bytes, { maxMemoryPages: pages });
    else Plugin.load(bytes, { fuel: fuel });
    console.log("loaded");
  } catch (e) {
    console.log((e as WasmError).message);
  }
}
function main() {
  const empty: u8[] = [];
  load(empty, 0, 0);
  load([0, 97, 115, 109, 9, 0, 0, 0], 0, 0);
  load([1, 2, 3, 4], 0, 0);
  load(MODULE, 0, 0);
  load(MODULE, 65537, 0);
  load(MODULE, 0, -5);
  load(MODULE, 0, 4294967296);
}
// case: wasm_value_wrong_type
// panic: a wasm i64 read as i32
import { WasmValue } from "std:wasm";
function main() {
  const v = WasmValue.i64(5);
  console.log(v.asI32());
}
