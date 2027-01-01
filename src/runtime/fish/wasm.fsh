// C-ABI Fish runtime unit for WebAssembly execution, matching src/runtime/wasm.c.
// Exports only fsh_rt_wasm_load, fsh_rt_wasm_exports, fsh_rt_wasm_call, and
// fsh_rt_wasm_unload so this module compiles cleanly as a standalone runtime object
// (`--lib --runtime-unit-obj --emit-obj`).
import {
  PluginRegistry,
  wasmF32,
  wasmF64,
  wasmI32,
  wasmI64,
  wasmValAsF32,
  wasmValAsF64,
  wasmValAsI32,
  wasmValAsI64,
  type WasmVal,
} from "./wasm_core.fsh";
import { VAL_F32, VAL_F64, VAL_I32, VAL_I64 } from "./wasm_decode.fsh";

const WASM_PLUGINS = new Lock<PluginRegistry>(new PluginRegistry());

function writeError(out: MutPtr<u8>, size: i64, msg: string): void {
  if (size <= 0 || unsafe { out.isNull() }) return;
  const bytes = new TextEncoder().encode(msg);
  const limit = size - 1;
  const n = (bytes.length as i64) < limit ? (bytes.length as i64) : limit;
  for (let i: i64 = 0; i < n; i++) {
    unsafe {
      out.offset(i).write(bytes[i as usize]!);
    }
  }
  unsafe {
    out.offset(n).write(0 as u8);
  }
}

// Loads and instantiates a core WebAssembly module, running its start function.
// `pages` caps linear memory in 64 KiB pages (0 = module's own maximum).
// Returns a non-zero handle on success, or 0 with error message written to `error`.
export function fsh_rt_wasm_load(
  data: Ptr<u8>,
  length: i64,
  pages: i64,
  error: MutPtr<u8>,
  size: i64,
): i64 {
  if (length > 4294967295) {
    writeError(error, size, "the module is larger than 4 GiB");
    return 0;
  }
  if (length < 0 || (length > 0 && unsafe { data.isNull() })) {
    writeError(
      error,
      size,
      "WASM module load failed: magic header not detected",
    );
    return 0;
  }
  let bytes: u8[] = [];
  for (let i: i64 = 0; i < length; i++) {
    bytes.push(unsafe { data.offset(i).read() });
  }
  let handle: i64 = 0;
  let errMsg = "";
  WASM_PLUGINS.update((reg) => {
    const res = reg.load(bytes, pages);
    if (res.ok) {
      handle = res.handle;
    } else {
      errMsg = res.error;
    }
  });
  if (handle === 0) {
    writeError(error, size, errMsg);
  }
  return handle;
}

// Writes exported function descriptors (`name \0 params \0 results \0`) to `out`
// and returns the total byte length required.
export function fsh_rt_wasm_exports(
  plugin: i64,
  out: MutPtr<u8>,
  size: i64,
): i64 {
  let encoded: u8[] = [];
  WASM_PLUGINS.update((reg) => {
    encoded = reg.exportsBytes(plugin);
  });
  const total = encoded.length as i64;
  if (size > 0 && !unsafe { out.isNull() }) {
    const n = total < size ? total : size;
    for (let i: i64 = 0; i < n; i++) {
      unsafe {
        out.offset(i).write(encoded[i as usize]!);
      }
    }
  }
  return total;
}

// Calls exported function `name` with typed arguments and optional `fuel` limit (-1 = unbounded).
// Returns 0 on success, or -1 with trap reason written to `error`.
export function fsh_rt_wasm_call(
  plugin: i64,
  name: Ptr<u8>,
  kinds: Ptr<i64>,
  ints: Ptr<i64>,
  floats: Ptr<f64>,
  count: i64,
  outInts: MutPtr<i64>,
  outFloats: MutPtr<f64>,
  results: i64,
  fuel: i64,
  error: MutPtr<u8>,
  size: i64,
): i64 {
  if (unsafe { name.isNull() }) {
    writeError(error, size, "the plugin exports no such function");
    return -1;
  }
  if (count < 0 || results < 0) {
    writeError(error, size, "negative argument or result count");
    return -1;
  }
  if (count > 0 && unsafe { kinds.isNull() }) {
    writeError(error, size, "argument kinds pointer is null");
    return -1;
  }
  const fnName = unsafe { fromCString(name) };
  let args: WasmVal[] = [];
  for (let i: i64 = 0; i < count; i++) {
    const k = unsafe { kinds.offset(i).read() };
    if (k === 0) {
      if (unsafe { ints.isNull() }) {
        writeError(error, size, "integer argument buffer is null");
        return -1;
      }
      args.push(wasmI32(unsafe { ints.offset(i).read() } as i32));
    } else if (k === 1) {
      if (unsafe { ints.isNull() }) {
        writeError(error, size, "integer argument buffer is null");
        return -1;
      }
      args.push(wasmI64(unsafe { ints.offset(i).read() }));
    } else if (k === 2) {
      if (unsafe { floats.isNull() }) {
        writeError(error, size, "float argument buffer is null");
        return -1;
      }
      args.push(wasmF32(unsafe { floats.offset(i).read() } as f32));
    } else {
      if (unsafe { floats.isNull() }) {
        writeError(error, size, "float argument buffer is null");
        return -1;
      }
      args.push(wasmF64(unsafe { floats.offset(i).read() }));
    }
  }

  let ok = false;
  let errMsg = "";
  let outVals: WasmVal[] = [];
  WASM_PLUGINS.update((reg) => {
    const res = reg.call(plugin, fnName, args, fuel);
    if (res.ok) {
      ok = true;
      outVals = res.values;
    } else {
      errMsg = res.error;
    }
  });

  if (!ok) {
    writeError(error, size, errMsg);
    return -1;
  }

  const n =
    results < (outVals.length as i64) ? results : (outVals.length as i64);
  for (let i: i64 = 0; i < n; i++) {
    const v = outVals[i as usize]!.clone();
    if (v.kind === VAL_I32) {
      if (unsafe { outInts.isNull() }) {
        writeError(error, size, "integer result buffer is null");
        return -1;
      }
      unsafe {
        outInts.offset(i).write(wasmValAsI32(v) as i64);
      }
    } else if (v.kind === VAL_I64) {
      if (unsafe { outInts.isNull() }) {
        writeError(error, size, "integer result buffer is null");
        return -1;
      }
      unsafe {
        outInts.offset(i).write(wasmValAsI64(v));
      }
    } else if (v.kind === VAL_F32) {
      if (unsafe { outFloats.isNull() }) {
        writeError(error, size, "float result buffer is null");
        return -1;
      }
      unsafe {
        outFloats.offset(i).write(wasmValAsF32(v) as f64);
      }
    } else if (v.kind === VAL_F64) {
      if (unsafe { outFloats.isNull() }) {
        writeError(error, size, "float result buffer is null");
        return -1;
      }
      unsafe {
        outFloats.offset(i).write(wasmValAsF64(v));
      }
    }
  }
  return 0;
}

// Frees a loaded WebAssembly plugin handle.
export function fsh_rt_wasm_unload(plugin: i64): void {
  WASM_PLUGINS.update((reg) => {
    reg.unload(plugin);
  });
}
