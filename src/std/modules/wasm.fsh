declare function fsh_rt_wasm_load(
  data: Ptr<u8>,
  length: i64,
  pages: i64,
  error: MutPtr<u8>,
  size: i64,
): i64;
declare function fsh_rt_wasm_exports(
  plugin: i64,
  out: MutPtr<u8>,
  size: i64,
): i64;
declare function fsh_rt_wasm_call(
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
): i64;
declare function fsh_rt_wasm_unload(plugin: i64): void;

// What loading or calling a plugin throws: bytes that aren't a module, a module that can't be
// instantiated within its limits, a call whose arguments don't fit the export, or a trap,
// running out of fuel included.
export class WasmError extends Error {
  constructor(message: string) {
    super(message);
  }
}

// The value types an export can take and give.
export type WasmType = "i32" | "i64" | "f32" | "f64";

// An exported function's name and signature.
export type WasmFunction = {
  name: string;
  params: WasmType[];
  results: WasmType[];
};

// maxMemoryPages caps the plugin's linear memory in 64 KiB pages, 1 to 65536, where the module's
// own maximum is the cap by default; memory.grow past it gives -1, and a module needing more to
// start fails to load. fuel bounds the instructions each call runs, 1 to 2147483647, unbounded by
// default; a call running out traps. The start function runs at load without a fuel bound.
export type PluginOptions = { maxMemoryPages?: i64; fuel?: i64 };

// One argument or result, made by WasmValue.i32 and its siblings and read by asI32 and its
// siblings, which panic when the value is of another type.
export class WasmValue {
  readonly type: WasmType;
  #int: i64;
  #float: f64;

  constructor(type: WasmType, int: i64, float: f64) {
    this.type = type;
    this.#int = int;
    this.#float = float;
  }

  static i32(value: i32): WasmValue {
    return new WasmValue("i32", value as i64, 0);
  }

  static i64(value: i64): WasmValue {
    return new WasmValue("i64", value, 0);
  }

  static f32(value: f32): WasmValue {
    return new WasmValue("f32", 0, value as f64);
  }

  static f64(value: f64): WasmValue {
    return new WasmValue("f64", 0, value);
  }

  asI32(): i32 {
    this.#expect("i32");
    return this.#int as i32;
  }

  asI64(): i64 {
    this.#expect("i64");
    return this.#int;
  }

  asF32(): f32 {
    this.#expect("f32");
    return this.#float as f32;
  }

  asF64(): f64 {
    this.#expect("f64");
    return this.#float;
  }

  #expect(type: WasmType): void {
    assert(this.type === type, `a wasm ${this.type} read as ${type}`);
  }
}

// A WebAssembly module's exports run in the vendored interpreter, its memory its own: a plugin
// reaches nothing of the host's, and calls only take and give numbers. A plugin's imports are left
// unlinked, so a call reaching one traps. Freed when dropped.
export class Plugin {
  #handle: i64 = 0;
  #fuel: i64 = -1;
  #functions: WasmFunction[] = [];

  // Loads and instantiates the core module `wasm`, running its start function.
  static load(
    wasm: Ref<u8[]>,
    options: PluginOptions = {},
  ): Plugin throws WasmError {
    const pages = options.maxMemoryPages ?? 0;
    if (options.maxMemoryPages !== undefined && (pages < 1 || pages > 65536))
      throw new WasmError(`maxMemoryPages is 1 to 65536, not ${pages}`);
    const fuel = options.fuel ?? -1;
    if (options.fuel !== undefined && (fuel < 1 || fuel > 2147483647))
      throw new WasmError(`fuel is 1 to 2147483647, not ${fuel}`);
    if (wasm.length === 0)
      throw new WasmError("the plugin is empty, not a WebAssembly module");
    let error: u8[] = new Array(256).fill(0 as u8);
    const handle = unsafe {
      fsh_rt_wasm_load(
        ptrOf(wasm[0]),
        wasm.length as i64,
        pages,
        mutPtrOf(error[0]),
        256,
      )
    };
    if (handle === 0)
      throw new WasmError(unsafe { fromCString(ptrOf(error[0])) });
    let made = new Plugin();
    made.#handle = handle;
    made.#fuel = fuel;
    made.#functions = exportsOf(handle);
    return made;
  }

  // The exported functions taking and giving only i32, i64, f32 and f64, in the module's order.
  functions(): Ref<WasmFunction[]> {
    return this.#functions;
  }

  // Calls the export `name` with `args`, which must match its parameters in number and type, and
  // gives its results.
  call(
    this: Mut<this>,
    name: string,
    args: Ref<WasmValue[]>,
  ): WasmValue[] throws WasmError {
    let found = -1;
    for (let i: usize = 0; i < this.#functions.length; i++)
      if (this.#functions[i].name === name) found = i as i64;
    if (found < 0)
      throw new WasmError(
        `the plugin exports no function '${name}' taking and giving only i32, i64, f32 and f64`,
      );
    const f = this.#functions[found as usize].clone();
    let given: string[] = [];
    for (const a of args) given.push(a.type);
    if (given.join(", ") !== f.params.join(", "))
      throw new WasmError(
        `'${name}' takes (${f.params.join(", ")}), not (${given.join(", ")})`,
      );
    // Each argument's kind for the runtime, 0 to 3 in WasmType's order, and its value.
    let kinds: i64[] = [0];
    let ints: i64[] = [0];
    let floats: f64[] = [0];
    for (let i: usize = 0; i < args.length; i++) {
      const a = args[i].clone();
      const kind: i64 =
        a.type === "i32" ? 0 : a.type === "i64" ? 1 : a.type === "f32" ? 2 : 3;
      const int: i64 =
        kind === 0 ? (a.asI32() as i64) : kind === 1 ? a.asI64() : 0;
      const float: f64 =
        kind === 2 ? (a.asF32() as f64) : kind === 3 ? a.asF64() : 0;
      if (i === 0) {
        kinds[0] = kind;
        ints[0] = int;
        floats[0] = float;
      } else {
        kinds.push(kind);
        ints.push(int);
        floats.push(float);
      }
    }
    const n = f.results.length;
    let outInts: i64[] = new Array(n === 0 ? 1 : n).fill(0);
    let outFloats: f64[] = new Array(n === 0 ? 1 : n).fill(0 as f64);
    let error: u8[] = new Array(256).fill(0 as u8);
    const status = unsafe {
      fsh_rt_wasm_call(
        this.#handle,
        cString(name),
        ptrOf(kinds[0]),
        ptrOf(ints[0]),
        ptrOf(floats[0]),
        args.length as i64,
        mutPtrOf(outInts[0]),
        mutPtrOf(outFloats[0]),
        n as i64,
        this.#fuel,
        mutPtrOf(error[0]),
        256,
      )
    };
    if (status !== 0)
      throw new WasmError(
        `'${name}' trapped: ${unsafe { fromCString(ptrOf(error[0])) }}`,
      );
    let results: WasmValue[] = [];
    for (let i: usize = 0; i < n; i++)
      results.push(new WasmValue(f.results[i], outInts[i], outFloats[i]));
    return results;
  }

  [Symbol.dispose](this: Mut<this>): void {
    if (this.#handle !== 0)
      unsafe {
        fsh_rt_wasm_unload(this.#handle);
      }
    this.#handle = 0;
  }
}

function typeOf(letter: u8): WasmType | null {
  if (letter === 0x69) return "i32";
  if (letter === 0x49) return "i64";
  if (letter === 0x66) return "f32";
  if (letter === 0x46) return "f64";
  return null;
}

// The plugin's exports the runtime lists, keeping those whose types are all numbers.
function exportsOf(handle: i64): WasmFunction[] {
  let size: i64 = 1024;
  let out: u8[] = new Array(size).fill(0 as u8);
  let length = unsafe { fsh_rt_wasm_exports(handle, mutPtrOf(out[0]), size) };
  if (length > size) {
    size = length;
    out = new Array(size).fill(0 as u8);
    length = unsafe { fsh_rt_wasm_exports(handle, mutPtrOf(out[0]), size) };
  }
  let fields: u8[][] = [];
  let start: i64 = 0;
  for (let i: i64 = 0; i < length; i++) {
    if (out[i as usize] === 0) {
      fields.push(out.slice(start, i));
      start = i + 1;
    }
  }
  let found: WasmFunction[] = [];
  for (let i: usize = 0; i + 2 < fields.length; i += 3) {
    let params: WasmType[] = [];
    let results: WasmType[] = [];
    let numeric = true;
    for (const b of fields[i + 1]) {
      const t = typeOf(b);
      if (t === null) numeric = false;
      else params.push(t);
    }
    for (const b of fields[i + 2]) {
      const t = typeOf(b);
      if (t === null) numeric = false;
      else results.push(t);
    }
    if (numeric)
      found.push({
        name: new TextDecoder().decode(fields[i]),
        params: params,
        results: results,
      });
  }
  return found;
}
