// Unit tests for HIR-driven LLVM codegen: verifies that lowerInstance populates
// per-node checker facts on Hir, that codegenChecked lowers diverse Fish programs
// deterministically through Hir, and that compiled binaries execute with expected
// runtime results.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { check } from "../../src/check.fsh";
import { codegenChecked } from "../../src/codegen.fsh";
import { newCompilation } from "../../src/compilation.fsh";
import { lowerInstance } from "../../src/hir.fsh";
import type { InstanceId } from "../../src/arenas.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { parse } from "../../src/parser.fsh";
import { fishc, removed, scratch } from "./support.fsh";

function emitIr(src: string, file: string): string {
  let ir = "";
  try {
    let compilation = newCompilation(cachedSession());
    const program = parse(src, compilation.ids);
    const checked = check(compilation, program, false);
    const done = codegenChecked(checked, {
      src,
      file,
      release: false,
      panic: "unwind",
      keep: false,
    });
    ir = done.ir.join("\n");
  } catch (e) {
    assert(false, `codegen failed for ${file}: ${e.message}`);
  }
  return ir;
}

function buildAndRun(src: string, name: string): string {
  const dir = scratch(`fish-codegen-hir-${name}-`);
  const file = join(dir, "main.fsh");
  const out = join(dir, "prog");
  try {
    writeFileSync(file, src);
  } catch (e) {
    removed(dir);
    assert(false, `write failed for ${name}: ${e.message}`);
  }
  const built = fishc(dir, ["build", "main.fsh", "-o", out]);
  if (built.code !== 0) {
    removed(dir);
    assert(false, `build failed for ${name}:\n${built.err}`);
  }
  const ran = spawnSync(out, []);
  const decoder = new TextDecoder();
  const stdout = decoder.decode(ran.stdout);
  const stderr = decoder.decode(ran.stderr);
  const code = ran.status ?? -1;
  removed(dir);
  assert(code === 0, `run failed for ${name} (code ${code}):\n${stderr}`);
  return stdout;
}

const LITERALS_ARITH_SRC = `
function compute(a: i64, b: i64): i64 {
  const sum = a + b;
  const diff = a - b;
  const prod = sum * diff;
  const shifted = (prod & 255) | 3;
  return shifted;
}

function main() {
  console.log(compute(10, 4));
}
`;

const CLASSES_ACCESSORS_SRC = `
class Box {
  private _v: i64;
  label: string | null;

  constructor(v: i64, label: string | null) {
    this._v = v;
    this.label = label;
  }

  get value(): i64 {
    return this._v;
  }

  set value(next: i64) {
    this._v = next;
  }

  describe(): string {
    if (this.label !== null) {
      return this.label;
    }
    return "empty";
  }
}

function main() {
  let b = new Box(10, "ok");
  b.value = 42;
  console.log(b.value, b.describe());
}
`;

const ARRAYS_PREDICATES_SRC = `
type Item = i64 | string;

function isString(x: Item): x is string {
  return typeof x === "string";
}

function main() {
  const items: Item[] = [1, "a", 2, "bc"];
  const strings = items.filter(isString);
  console.log(strings.length, strings[0], strings[1]);
}
`;

const GENERICS_DYN_SRC = `
interface Show {
  show(): string;
  tag?(): string;
}

class Num implements Show {
  n: i64;
  constructor(n: i64) {
    this.n = n;
  }
  show(): string {
    return \`num:\${this.n}\`;
  }
}

function render<T extends Show>(x: Ref<T>): string {
  const extra = x.tag?.() ?? "none";
  return \`\${x.show()}:\${extra}\`;
}

function boxShow(x: Dyn<Show>): string {
  return x.show();
}

function main() {
  const n = new Num(7);
  console.log(render(n));
  console.log(boxShow(new Num(9)));
}
`;

const CLOSURES_ENVS_SRC = `
function apply(f: (x: i64) => i64, x: i64): i64 {
  return f(x);
}

function makeAdder(base: i64): (x: i64) => i64 {
  function localAdd(x: i64): i64 {
    return base + x;
  }
  const checkLocal = apply(localAdd, 0);
  return move (x: i64): i64 => checkLocal + x;
}

function callMaybe(f: ((x: i64) => i64) | null, x: i64): i64 {
  return f?.(x) ?? -1;
}

function main() {
  const add5 = makeAdder(5);
  console.log(callMaybe(add5, 3), callMaybe(null, 3));
}
`;

const PATTERN_MATCH_SRC = `
type Shape = { kind: "circle"; r: i64 } | { kind: "rect"; w: i64; h: i64 };

function area(s: Shape): i64 {
  return match (s) {
    case { kind: "circle", r } => r * r * 3,
    case { kind: "rect", w, h } => w * h,
  };
}

function main() {
  console.log(area({ kind: "circle", r: 2 }), area({ kind: "rect", w: 3, h: 4 }));
}
`;

const EXCEPTIONS_SRC = `
class Fail {
  msg: string;
  constructor(msg: string) {
    this.msg = msg;
  }
}

function risky(n: i64): i64 throws Fail {
  if (n < 0) throw new Fail("neg");
  return n * 2;
}

function main() {
  let seen = "";
  try {
    console.log(risky(3));
    console.log(risky(-1));
  } catch (e) {
    seen = e.msg;
  } finally {
    seen = \`\${seen}:done\`;
  }
  console.log(seen);
}
`;

const ASYNC_GEN_SRC = `
function* count(n: i64): Generator<i64> {
  for (let i: i64 = 0; i < n; i++) {
    yield i * 10;
  }
}

async function computeAsync(n: i64): Promise<i64> {
  let total: i64 = 0;
  for (const v of count(n)) {
    total += v;
  }
  return total;
}

async function main(): Promise<void> {
  const res = await computeAsync(4);
  console.log(res);
}
`;

const DROPS_JSON_SRC = `
class Resource {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose]() {
    console.log(\`drop:\${this.name}\`);
  }
}

function consume(r: Resource): string {
  return r.name;
}

function main() {
  const r = new Resource("r1");
  console.log(consume(r));
  const payload = { b: 2, a: 1 };
  console.log(JSON.stringify(payload));
}
`;

test("lowerInstance populates Hir with types, locals, calls, setters, patterns, raises, and flags", () => {
  try {
    let compilation = newCompilation(cachedSession());
    const program = parse(CLASSES_ACCESSORS_SRC, compilation.ids);
    const checked = check(compilation, program, false);
    const arenas = checked.tables.arenas;
    const count = arenas.instanceCount();
    let sawType = false;
    let sawLocal = false;
    let sawCall = false;
    let sawSetter = false;
    let sawNarrowed = false;
    for (let i: usize = 1; i <= count; i++) {
      const hir = lowerInstance(arenas, i as InstanceId);
      if (hir.hasSetters) sawSetter = true;
      for (const n of hir.nodes) {
        if (n.type !== undefined) sawType = true;
        if (n.local !== undefined) sawLocal = true;
        if (n.call !== undefined) sawCall = true;
        if (hir.narrowedFieldOf(n.id) !== undefined) sawNarrowed = true;
      }
    }
    assert(sawType, "expected Hir to record node types");
    assert(sawLocal, "expected Hir to record node locals");
    assert(sawCall, "expected Hir to record calls");
    assert(sawSetter, "expected Hir to record setters");
    assert(sawNarrowed, "expected Hir to record narrowed fields");
  } catch (e) {
    assert(false, `lowerInstance check failed: ${e.message}`);
  }
});

test("lowerInstance populates raises, caught, patterns, and consumes facts", () => {
  try {
    let c1 = newCompilation(cachedSession());
    const p1 = parse(EXCEPTIONS_SRC, c1.ids);
    const ch1 = check(c1, p1, false);
    let sawRaise = false;
    let sawCaught = false;
    for (let i: usize = 1; i <= ch1.tables.arenas.instanceCount(); i++) {
      const hir = lowerInstance(ch1.tables.arenas, i as InstanceId);
      for (const n of hir.nodes) {
        if (hir.raiseOf(n.id) !== undefined) sawRaise = true;
        if (hir.caughtOf(n.id) !== undefined) sawCaught = true;
      }
    }
    assert(sawRaise, "expected Hir to record raises");
    assert(sawCaught, "expected Hir to record caught types");

    let c2 = newCompilation(cachedSession());
    const p2 = parse(PATTERN_MATCH_SRC, c2.ids);
    const ch2 = check(c2, p2, false);
    let sawPattern = false;
    for (let i: usize = 1; i <= ch2.tables.arenas.instanceCount(); i++) {
      const hir = lowerInstance(ch2.tables.arenas, i as InstanceId);
      for (const n of hir.nodes) {
        if (hir.patternOf(n.id) !== undefined) sawPattern = true;
      }
    }
    assert(sawPattern, "expected Hir to record pattern info");

    let c3 = newCompilation(cachedSession());
    const p3 = parse(DROPS_JSON_SRC, c3.ids);
    const ch3 = check(c3, p3, false);
    let sawConsumes = false;
    let sawSpelled = false;
    for (let i: usize = 1; i <= ch3.tables.arenas.instanceCount(); i++) {
      const hir = lowerInstance(ch3.tables.arenas, i as InstanceId);
      for (const n of hir.nodes) {
        if (hir.consumes(n.id)) sawConsumes = true;
        if (hir.spelledOf(n.id) !== undefined) sawSpelled = true;
      }
    }
    assert(sawConsumes, "expected Hir to record consumes flags");
    assert(sawSpelled, "expected Hir to record spelled types");
  } catch (e) {
    assert(false, `lowerInstance fact check failed: ${e.message}`);
  }
});

test("HIR-driven codegen emits deterministic byte-identical IR across diverse language features", () => {
  const cases: [string, string][] = [
    ["literals_arith.fsh", LITERALS_ARITH_SRC],
    ["classes_accessors.fsh", CLASSES_ACCESSORS_SRC],
    ["arrays_predicates.fsh", ARRAYS_PREDICATES_SRC],
    ["generics_dyn.fsh", GENERICS_DYN_SRC],
    ["closures_envs.fsh", CLOSURES_ENVS_SRC],
    ["pattern_match.fsh", PATTERN_MATCH_SRC],
    ["exceptions.fsh", EXCEPTIONS_SRC],
    ["async_gen.fsh", ASYNC_GEN_SRC],
    ["drops_json.fsh", DROPS_JSON_SRC],
  ];
  for (const [name, src] of cases) {
    const first = emitIr(src, name);
    const second = emitIr(src, name);
    assert(first.length > 0, `expected non-empty IR for ${name}`);
    assert(
      first === second,
      `IR mismatch between repeated HIR codegen runs for ${name}`,
    );
  }
});

test("compiled binaries execute with expected runtime behavior", () => {
  assert(
    buildAndRun(LITERALS_ARITH_SRC, "arith").trim() === "87",
    "arith output mismatch",
  );
  assert(
    buildAndRun(CLASSES_ACCESSORS_SRC, "classes").trim() === "42 ok",
    "classes output mismatch",
  );
  assert(
    buildAndRun(ARRAYS_PREDICATES_SRC, "arrays").trim() === "2 a bc",
    "arrays output mismatch",
  );
  assert(
    buildAndRun(GENERICS_DYN_SRC, "generics").trim() === "num:7:none\nnum:9",
    "generics output mismatch",
  );
  assert(
    buildAndRun(CLOSURES_ENVS_SRC, "closures").trim() === "8 -1",
    "closures output mismatch",
  );
  assert(
    buildAndRun(PATTERN_MATCH_SRC, "match").trim() === "12 12",
    "match output mismatch",
  );
  assert(
    buildAndRun(EXCEPTIONS_SRC, "exceptions").trim() === "6\nneg:done",
    "exceptions output mismatch",
  );
  assert(
    buildAndRun(ASYNC_GEN_SRC, "async").trim() === "60",
    "async output mismatch",
  );
  const dropsOut = buildAndRun(DROPS_JSON_SRC, "drops").trim();
  assert(
    dropsOut === 'drop:r1\nr1\n{"b":2,"a":1}',
    `drops/json output mismatch: got ${dropsOut}`,
  );
});
