// Optional calls on indexed expressions (records, maps, arrays) and through optional chains,
// single-evaluation of receivers and keys, short-circuiting of arguments, ownership/drop safety,
// and JS codegen.
import { spawnSync, which } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { analyze } from "../../src/analysis.fsh";
import { CompileError, formatError } from "../../src/diag.fsh";
import { jsModule } from "../../src/jsgen.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { same, text } from "./support.fsh";

function runCompiled(name: string, src: string): string {
  let dir = "";
  let stdout = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-opt-call-"));
    const program = join(dir, `${name}.fsh`);
    writeFileSync(program, src);
    const out = join(dir, name);
    let warnings: string[] = [];
    try {
      for (const w of build(cachedSession(), program, out))
        warnings.push(formatError(w, program, src, "warning"));
    } catch (e) {
      if (e instanceof CompileError)
        assert(false, formatError(e, program, src));
      else assert(false, e.message);
    }
    same(warnings.join("\n"), "", `${name} warnings`);
    const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
    same(text(ran.stderr), "", `${name} stderr`);
    assert(ran.status === 0, `${name} exit code ${ran.status ?? -1}`);
    stdout = text(ran.stdout);
  } catch (e) {
    assert(false, e.message);
  }
  try {
    if (dir !== "") rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
  return stdout;
}

function checkFails(src: string, expectedCode: string, what: string): void {
  let code = "";
  try {
    analyze(cachedSession(), src, "test.fsh");
  } catch (e) {
    if (e instanceof CompileError) code = e.code;
    else assert(false, `${what}: unexpected error ${e.message}`);
  }
  same(code, expectedCode, what);
}

test("optional calls on records, maps, and arrays run with zero leaks", () => {
  const src = `
function main(): void {
  const handlers: Record<string, (n: i64) => i64> = {
    save: (n) => n * 10,
    zero: (_n) => 0,
  };
  console.log(handlers["save"]?.(3) ?? -1);
  console.log(handlers["zero"]?.(3) ?? -1);
  console.log(handlers["missing"]?.(3) ?? -1);

  const voidHandlers: Record<string, (n: i64) => void> = {
    log: (n) => console.log("void", n),
  };
  voidHandlers["log"]?.(7);
  voidHandlers["none"]?.(8);

  const m = new Map<string, (n: i64) => i64>([
    ["inc", (n) => n + 1],
  ]);
  console.log(m.get("inc")?.(41) ?? -1);
  console.log(m.get("absent")?.(41) ?? -1);

  const dense: ((n: i64) => i64)[] = [(n) => n * 2, (n) => n + 5];
  console.log(dense.at(0)?.(6) ?? -1);
  console.log(dense.at(1)?.(10) ?? -1);
  console.log(dense.at(5)?.(6) ?? -1);

  const maybeArr: ((n: i64) => i64)[] | undefined = dense;
  const noArr: ((n: i64) => i64)[] | undefined = undefined;
  console.log(maybeArr?.[0]?.(3) ?? -1);
  console.log(noArr?.[0]?.(3) ?? -1);
}
`;
  same(
    runCompiled("indexed_optional_calls", src),
    "30\n0\n-1\nvoid 7\n42\n-1\n12\n15\n-1\n6\n-1\n",
    "indexed optional calls output",
  );
});

test("optional calls through multi-step optional chains run with zero leaks", () => {
  const src = `
type On = {
  save?: (n: i64) => i64;
  required: (n: i64) => i64;
};
type Config = { on?: On };
type Deep = { mid?: { leaf?: { run?: (n: i64) => i64 } } };
type DenseChain = { list?: ((n: i64) => i64)[] };

function callRef(c: Ref<Config>): i64 {
  return c.on?.save?.(4) ?? -1;
}

function main(): void {
  const full: Config = { on: { save: (n) => n * 3, required: (n) => n + 100 } };
  const noSave: Config = { on: { required: (n) => n + 200 } };
  const noOn: Config = {};

  console.log(full.on?.save?.(2) ?? -1);
  console.log(noSave.on?.save?.(2) ?? -1);
  console.log(noOn.on?.save?.(2) ?? -1);
  console.log(callRef(full), callRef(noSave), callRef(noOn));

  console.log(full.on?.required?.(5) ?? -1);
  console.log(noOn.on?.required?.(5) ?? -1);

  const d1: Deep = { mid: { leaf: { run: (n) => n + 7 } } };
  const d2: Deep = { mid: { leaf: {} } };
  const d3: Deep = { mid: {} };
  const d4: Deep = {};
  console.log(
    d1.mid?.leaf?.run?.(3) ?? -1,
    d2.mid?.leaf?.run?.(3) ?? -1,
    d3.mid?.leaf?.run?.(3) ?? -1,
    d4.mid?.leaf?.run?.(3) ?? -1,
  );

  const dc1: DenseChain | undefined = { list: [(n) => n * 4, (n) => n + 9] };
  const dc2: DenseChain | undefined = { list: undefined };
  const dc3: DenseChain | undefined = undefined;
  console.log(
    dc1?.list?.[0]?.(5) ?? -1,
    dc1?.list?.[1]?.(1) ?? -1,
    dc2?.list?.[0]?.(5) ?? -1,
    dc3?.list?.[0]?.(5) ?? -1,
  );
}
`;
  same(
    runCompiled("chain_optional_calls", src),
    "6\n-1\n-1\n12 -1 -1\n105\n-1\n10 -1 -1 -1\n20 10 -1 -1\n",
    "chain optional calls output",
  );
});

test("single evaluation of receivers and keys, and short-circuiting of arguments", () => {
  const src = `
type Box = { on?: { save?: (n: i64) => i64 } };
type ArrBox = { list?: ((n: i64) => i64)[] };
type Counter = { n: i64 };

function getHandlers<A extends Lifetime>(
  h: Ref<Record<string, (n: i64) => i64>, A>,
  c: Mut<Counter>,
): Ref<Record<string, (n: i64) => i64>, A> {
  c.n += 1;
  return h;
}

function getKey(k: string, c: Mut<Counter>): string {
  c.n += 1;
  return k;
}

function getArg(v: i64, c: Mut<Counter>): i64 {
  c.n += 1;
  return v;
}

function getBox(present: boolean, hasFn: boolean, c: Mut<Counter>): Box | undefined {
  c.n += 1;
  if (!present) return undefined;
  if (!hasFn) return { on: {} };
  return { on: { save: (n) => n * 2 } };
}

function getArrBox(kind: i64, c: Mut<Counter>): ArrBox | undefined {
  c.n += 1;
  if (kind === 0) return undefined;
  if (kind === 1) return { list: undefined };
  return { list: [(n) => n + 3] };
}

function getIdx(c: Mut<Counter>): usize {
  c.n += 1;
  return 0;
}

function main(): void {
  let baseCount: Counter = { n: 0 };
  let keyCount: Counter = { n: 0 };
  let argCount: Counter = { n: 0 };

  const handlers: Record<string, (n: i64) => i64> = {
    hit: (n) => n + 1,
  };

  // Present: base once, key once, arg once.
  const r1 = getHandlers(handlers, baseCount)[getKey("hit", keyCount)]?.(getArg(10, argCount));
  console.log(r1 ?? -1, baseCount.n, keyCount.n, argCount.n);

  // Missing: base once, key once, arg zero times.
  const r2 = getHandlers(handlers, baseCount)[getKey("miss", keyCount)]?.(getArg(20, argCount));
  console.log(r2 ?? -1, baseCount.n, keyCount.n, argCount.n);

  // Chain: outer missing skips arg.
  let boxCount: Counter = { n: 0 };
  const c1 = getBox(false, false, boxCount)?.on?.save?.(getArg(30, argCount));
  console.log(c1 ?? -1, boxCount.n, argCount.n);
  const c2 = getBox(true, false, boxCount)?.on?.save?.(getArg(30, argCount));
  console.log(c2 ?? -1, boxCount.n, argCount.n);
  const c3 = getBox(true, true, boxCount)?.on?.save?.(getArg(30, argCount));
  console.log(c3 ?? -1, boxCount.n, argCount.n);

  // Chained index: missing outer skips BOTH key and arg.
  let arrBaseCount: Counter = { n: 0 };
  let idxCount: Counter = { n: 0 };
  const x0 = getArrBox(0, arrBaseCount)?.list?.[getIdx(idxCount)]?.(getArg(40, argCount));
  console.log(x0 ?? -1, arrBaseCount.n, idxCount.n, argCount.n);
  const x1 = getArrBox(1, arrBaseCount)?.list?.[getIdx(idxCount)]?.(getArg(40, argCount));
  console.log(x1 ?? -1, arrBaseCount.n, idxCount.n, argCount.n);
  const x2 = getArrBox(2, arrBaseCount)?.list?.[getIdx(idxCount)]?.(getArg(40, argCount));
  console.log(x2 ?? -1, arrBaseCount.n, idxCount.n, argCount.n);
}
`;
  same(
    runCompiled("single_eval_short_circuit", src),
    "11 1 1 1\n-1 2 2 1\n-1 1 1\n-1 2 1\n60 3 2\n-1 1 0 2\n-1 2 0 2\n43 3 1 3\n",
    "single evaluation and short-circuiting counts",
  );
});

test("droppable strings, arrays, and temporary holders run without leaks or double-frees", () => {
  const src = `
type On = { fmt?: (s: string, xs: string[]) => string };
type Config = { on?: On };

function makeHandlers(has: boolean): Record<string, (s: string) => string[]> {
  if (!has) return {};
  const prefix = "owned-prefix-" + "heap";
  return {
    wrap: move (s: string) => [prefix.clone(), s + "-tail"],
  };
}

function makeConfig(has: boolean): Config | undefined {
  if (!has) return undefined;
  const tag = "cfg-tag-" + "heap";
  return {
    on: {
      fmt: move (s: string, xs: string[]) => tag + ":" + s + ":" + xs.join(","),
    },
  };
}

function main(): void {
  const a = makeHandlers(true)["wrap"]?.("hello" + " world");
  console.log(a !== undefined ? a.join("|") : "none");
  const b = makeHandlers(false)["wrap"]?.("skipped" + " heap string");
  console.log(b !== undefined ? b.join("|") : "none");

  // Discard droppable return value in statement position (present and absent).
  makeHandlers(true)["wrap"]?.("discarded" + " heap string");
  makeHandlers(false)["wrap"]?.("also-skipped" + " heap string");

  const c = makeConfig(true)?.on?.fmt?.("arg" + "1", ["x" + "1", "y" + "2"]);
  console.log(c ?? "none");
  const d = makeConfig(false)?.on?.fmt?.("arg" + "2", ["z" + "3"]);
  console.log(d ?? "none");

  // Discard droppable return value from optional chain.
  makeConfig(true)?.on?.fmt?.("drop" + "me", ["a" + "b"]);
}
`;
  same(
    runCompiled("droppable_optional_calls", src),
    "owned-prefix-heap|hello world-tail\nnone\ncfg-tag-heap:arg1:x1,y2\nnone\n",
    "droppable values output",
  );
});

test("optional interface method through an optional chain runs with zero leaks", () => {
  const src = `
interface Handler {
  onClose?(): string;
}
class Present implements Handler {
  tag: string;
  constructor(tag: string) { this.tag = tag; }
  onClose(): string { return "closed:" + this.tag; }
}
class Absent implements Handler {}
type Holder = { h?: Dyn<Handler> };

function main(): void {
  const a: Holder = { h: new Present("ok" + "1") };
  const b: Holder = { h: new Absent() };
  const c: Holder = {};
  console.log(a.h?.onClose?.() ?? "none");
  console.log(b.h?.onClose?.() ?? "none");
  console.log(c.h?.onClose?.() ?? "none");
}
`;
  same(
    runCompiled("optional_method_chain", src),
    "closed:ok1\nnone\nnone\n",
    "optional interface method chain output",
  );
});

test("move checker treats optional call arguments as conditional", () => {
  const src = `
class Box {
  xs: string[];
  constructor() { this.xs = ["a"]; }
}
export function take(b: Box): void {}
function main(): void {
  let b = new Box();
  const handlers: Record<string, (n: i64) => void> = {};
  take(b);
  handlers["save"]?.((b = new Box()).xs.length as i64);
  console.log(b.xs[0]);
}
`;
  checkFails(src, "E0201", "reassignment inside optional call arg may be skipped");
});

test("JS backend emits working optional calls on indexes and chains", () => {
  const src = `
type Config = { on?: { save?: (n: i64) => i64 } };
export function run(): string {
  const handlers: Record<string, (n: i64) => i64> = {
    save: (n) => n * 2,
  };
  const a = handlers["save"]?.(5) ?? -1;
  const b = handlers["miss"]?.(5) ?? -1;
  const c1: Config = { on: { save: (n) => n + 1 } };
  const c2: Config = { on: {} };
  const c3: Config = {};
  const arr: ((n: i64) => i64)[] = [(n) => n + 10];
  return [
    String(a),
    String(b),
    String(c1.on?.save?.(3) ?? -1),
    String(c2.on?.save?.(3) ?? -1),
    String(c3.on?.save?.(3) ?? -1),
    String(arr.at(0)?.(2) ?? -1),
    String(arr.at(1)?.(2) ?? -1),
  ].join(",");
}
function main(): void {
  console.log(run());
}
`;
  let jsCode = "";
  try {
    const analyzed = analyze(cachedSession(), src, "opt_call_js.fsh");
    const mod = jsModule(analyzed.checked, {
      src,
      file: "opt_call_js.fsh",
      sources: [],
      release: false,
      library: false,
    });
    jsCode = mod.js;
  } catch (e) {
    if (e instanceof CompileError)
      assert(false, formatError(e, "opt_call_js.fsh", src));
    else assert(false, e.message);
  }
  assert(
    jsCode.includes("?.("),
    `JS output uses optional call syntax:\n${jsCode}`,
  );
  if (which("node") !== null) {
    let dir = "";
    try {
      dir = mkdtempSync(join(tmpdir(), "fish-opt-call-js-"));
      const file = join(dir, "mod.mjs");
      writeFileSync(file, jsCode);
      const ran = spawnSync("node", [file]);
      same(text(ran.stderr), "", "node stderr");
      assert(ran.status === 0, `node exit code ${ran.status ?? -1}`);
      same(text(ran.stdout).trim(), "10,-1,4,-1,-1,12,-1", "node output");
    } catch (e) {
      assert(false, e.message);
    }
    try {
      if (dir !== "") rmSync(dir, { recursive: true, force: true });
    } catch (_e) {}
  }
});
