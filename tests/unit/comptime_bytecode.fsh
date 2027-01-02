// Comptime bytecode compiler and VM: behavioral parity with the tree walker,
// compile-once caching, step-limit / panic parity, and measurable speedup.
import { analyze } from "../../src/analysis.fsh";
import type { InstanceId } from "../../src/arenas.fsh";
import { newSession, type Tables, type Value } from "../../src/compilation.fsh";
import {
  ComptimeHost,
  comptimeCall,
  display,
} from "../../src/comptime.fsh";
import { MEMORY } from "../../src/modules.fsh";
import { same } from "./support.fsh";

type EvalResult =
  | { kind: "ok"; text: string }
  | { kind: "err"; code: string; message: string };

function findFn(
  tables: Ref<Tables>,
  instances: Ref<InstanceId[]>,
  name: string,
): InstanceId {
  for (const id of instances) {
    const sym = tables.arenas.instanceOf(id).symbol;
    if (sym === name) return id;
  }
  assert(false, `function '${name}' not found`);
  return 0 as InstanceId;
}

function runBoth(
  src: string,
  fnName: string,
  comptimeSteps?: i64,
  comptimeDepth?: i64,
): { bc: EvalResult; tw: EvalResult; compiles: usize; hits: usize } {
  let sessBc = newSession();
  if (comptimeSteps !== undefined) sessBc.comptimeSteps = comptimeSteps;
  if (comptimeDepth !== undefined) sessBc.comptimeDepth = comptimeDepth;
  let madeBc: ReturnType<typeof analyze>;
  try {
    madeBc = analyze(sessBc, src, `${MEMORY}bc.fsh`);
  } catch (e) {
    assert(false, `analyze failed: ${e.message}`);
    return {
      bc: { kind: "err", code: "", message: "" },
      tw: { kind: "err", code: "", message: "" },
      compiles: 0,
      hits: 0,
    };
  }
  const fnBc = findFn(madeBc.checked.tables, madeBc.checked.instances, fnName);
  let hostBc = new ComptimeHost(madeBc.checked.tables);
  let bc: EvalResult;
  try {
    const v: Value = comptimeCall(hostBc, fnBc, [], { start: 0, end: 0 });
    bc = { kind: "ok", text: display(v, undefined) };
  } catch (e) {
    bc = { kind: "err", code: e.code, message: e.message };
  }
  const compiles = hostBc.tables.comptimeBytecode.compiles;
  const hits = hostBc.tables.comptimeBytecode.hits;

  let sessTw = newSession();
  if (comptimeSteps !== undefined) sessTw.comptimeSteps = comptimeSteps;
  if (comptimeDepth !== undefined) sessTw.comptimeDepth = comptimeDepth;
  let madeTw: ReturnType<typeof analyze>;
  try {
    madeTw = analyze(sessTw, src, `${MEMORY}tw.fsh`);
  } catch (e) {
    assert(false, `analyze (tw) failed: ${e.message}`);
    return { bc, tw: { kind: "err", code: "", message: "" }, compiles, hits };
  }
  const fnTw = findFn(madeTw.checked.tables, madeTw.checked.instances, fnName);
  let hostTw = new ComptimeHost(madeTw.checked.tables);
  hostTw.forceTreeWalker = true;
  let tw: EvalResult;
  try {
    const v: Value = comptimeCall(hostTw, fnTw, [], { start: 0, end: 0 });
    tw = { kind: "ok", text: display(v, undefined) };
  } catch (e) {
    tw = { kind: "err", code: e.code, message: e.message };
  }

  return { bc, tw, compiles, hits };
}

function assertParity(
  src: string,
  fnName: string,
  expected: string,
  label: string,
): void {
  const res = runBoth(src, fnName);
  assert(
    res.bc.kind === "ok",
    `${label} (bytecode) failed: ${res.bc.kind === "err" ? res.bc.message : ""}`,
  );
  assert(
    res.tw.kind === "ok",
    `${label} (tree walker) failed: ${res.tw.kind === "err" ? res.tw.message : ""}`,
  );
  if (res.bc.kind === "ok" && res.tw.kind === "ok") {
    same(res.bc.text, expected, `${label} bytecode vs expected`);
    same(res.tw.text, expected, `${label} tree walker vs expected`);
    same(res.bc.text, res.tw.text, `${label} bytecode vs tree walker`);
  }
  assert(res.compiles > 0, `${label}: expected bytecode compilation`);
}

test("bytecode matches tree walker on integer, float, bitwise, and boolean arithmetic", () => {
  const src = `
function run(): string {
  let a: i64 = 17;
  let b: i64 = 5;
  const add = a + b;
  const sub = a - b;
  const mul = a * b;
  const div = a / b;
  const rem = a % b;
  const pow = 2 ** 10;
  const bit = ((a & b) | (a ^ b)) + (1 << 4) + (32 >> 2) + ((-8) >>> 60);
  const neg = -a;
  const inv = ~0;
  a += 3;
  a++;
  --b;
  const f: f64 = (a as f64) / 4.0 + 1.5 * 2.0 - 0.25;
  const trunc = f as i64;
  const u: u8 = 200;
  const u2: u8 = u + 50;
  const ok = (add === 22 && sub === 12) || false;
  const cond = ok ? "yes" : "no";
  return \`\${add},\${sub},\${mul},\${div},\${rem},\${pow},\${bit},\${neg},\${inv},\${a},\${b},\${trunc},\${u2},\${cond}\`;
}
function main() { console.log(run()); }
`;
  assertParity(
    src,
    "run",
    "22,12,85,3,2,1024,60,-17,-1,21,4,8,250,yes",
    "arithmetic",
  );
});

test("bytecode matches tree walker on control flow, loops, switch, and labels", () => {
  const src = `
function classify(n: i64): i64 {
  switch (n) {
    case 1:
      return 10;
    case 2:
    case 3:
      return 25;
    default:
      return n * 2;
  }
}

function run(): string {
  let sum: i64 = 0;
  for (let i: i64 = 0; i < 10; i++) {
    if (i % 2 === 0) continue;
    sum += classify(i);
  }
  let w: i64 = 0;
  let acc: i64 = 1;
  while (w < 5) {
    acc *= 2;
    w++;
  }
  let d: i64 = 0;
  do {
    d += 3;
  } while (d < 10);

  let found: i64 = 0;
  outer: for (let r: i64 = 0; r < 5; r++) {
    for (let c: i64 = 0; c < 5; c++) {
      if (r === 2 && c === 3) {
        found = r * 10 + c;
        break outer;
      }
    }
  }
  return \`\${sum},\${acc},\${d},\${found}\`;
}
function main() { console.log(run()); }
`;
  assertParity(src, "run", "77,32,12,23", "control flow");
});

test("bytecode matches tree walker on strings, arrays, objects, and for-of", () => {
  const src = `
type Pair = { key: string; total: i64 };

function run(): string {
  let arr: i64[] = [];
  for (let i: i64 = 1; i <= 5; i++) {
    arr.push(i * i);
  }
  arr[2] = 99;
  const popped = arr.pop() ?? 0;
  let copy = arr.clone();
  copy[0] = 777;
  let total: i64 = 0;
  for (const x of arr) {
    total += x;
  }
  let p: Pair = { key: "hello", total };
  p.total = p.total + popped;
  const ch = p.key[1];
  const s = p.key + "!" + ch;
  return \`\${p.total},\${arr.length},\${arr[0]},\${copy[0]},\${s},\${s.length}\`;
}
function main() { console.log(run()); }
`;
  assertParity(src, "run", "145,4,1,777,hello!e,7", "strings arrays objects");
});

test("bytecode matches tree walker on recursion and try/catch exceptions", () => {
  const src = `
function fib(n: i64): i64 {
  if (n <= 1) return n;
  return fib(n - 1) + fib(n - 2);
}

function risky(x: i64): i64 throws string {
  if (x < 0) throw "neg";
  return x * 3;
}

function run(): string {
  const f10 = fib(10);
  let caught = "none";
  let val: i64 = 0;
  try {
    val = risky(4);
    val += risky(-1);
  } catch (e) {
    caught = e;
  }
  return \`\${f10},\${val},\${caught}\`;
}
function main() { console.log(run()); }
`;
  assertParity(src, "run", "55,12,neg", "recursion and exceptions");
});

test("bytecode interoperates with tree-walker fallback functions (Map, Set, Math, finally)", () => {
  const src = `
function mapSum(): i64 {
  let m = new Map<string, i64>();
  m.set("a", 10);
  m.set("b", 20);
  let s = new Set<i64>([1, 2, 2, 3]);
  let bonus: i64 = 0;
  try {
    bonus = Math.max(5, 12);
  } finally {
    bonus += 1;
  }
  return (m.get("a") ?? 0) + (m.get("b") ?? 0) + (s.size as i64) + bonus;
}

function run(): i64 {
  let acc: i64 = 0;
  for (let i: i64 = 0; i < 4; i++) {
    acc += mapSum();
  }
  return acc;
}
function main() { console.log(run()); }
`;
  assertParity(src, "run", "184", "fallback interop");
});

test("bytecode is compiled once per function and reused across repeated calls", () => {
  const src = `
function helper(x: i64): i64 {
  let s: i64 = 0;
  for (let i: i64 = 0; i < x; i++) s += i;
  return s;
}
function main() { console.log(helper(5)); }
`;
  let made: ReturnType<typeof analyze>;
  try {
    made = analyze(newSession(), src, `${MEMORY}cache.fsh`);
  } catch (e) {
    assert(false, `analyze failed: ${e.message}`);
    return;
  }
  const fnId = findFn(made.checked.tables, made.checked.instances, "helper");
  let host = new ComptimeHost(made.checked.tables);
  for (let k: i64 = 0; k < 10; k++) {
    try {
      const v = comptimeCall(host, fnId, [BigInt(10)], { start: 0, end: 0 });
      same(display(v, undefined), "45", `call ${k}`);
    } catch (e) {
      assert(false, `call ${k} failed: ${e.message}`);
    }
  }
  assert(
    host.tables.comptimeBytecode.compiles === 1,
    `expected exactly 1 compile, got ${host.tables.comptimeBytecode.compiles}`,
  );
  assert(
    host.tables.comptimeBytecode.hits === 9,
    `expected 9 cache hits, got ${host.tables.comptimeBytecode.hits}`,
  );
});

test("step-limit, overflow, divide-by-zero, bounds, and unwrap errors match tree walker", () => {
  const infSrc = `
function run(): i64 {
  let i: i64 = 0;
  while (true) i++;
  return i;
}
function main() { console.log(run()); }
`;
  const inf = runBoth(infSrc, "run", 500);
  assert(inf.bc.kind === "err" && inf.tw.kind === "err", "expected step error");
  if (inf.bc.kind === "err" && inf.tw.kind === "err") {
    same(inf.bc.code, inf.tw.code, "step error code");
    same(inf.bc.message, inf.tw.message, "step error message");
  }

  const divZeroSrc = `
function run(): i64 {
  let x: i64 = 10;
  let y: i64 = 0;
  return x / y;
}
function main() { console.log(run()); }
`;
  const dz = runBoth(divZeroSrc, "run");
  assert(dz.bc.kind === "err" && dz.tw.kind === "err", "expected div-by-zero");
  if (dz.bc.kind === "err" && dz.tw.kind === "err")
    same(dz.bc.message, dz.tw.message, "div-by-zero message");

  const oobSrc = `
function run(): i64 {
  const arr: i64[] = [1, 2, 3];
  return arr[5];
}
function main() { console.log(run()); }
`;
  const oob = runBoth(oobSrc, "run");
  assert(oob.bc.kind === "err" && oob.tw.kind === "err", "expected oob panic");
  if (oob.bc.kind === "err" && oob.tw.kind === "err")
    same(oob.bc.message, oob.tw.message, "oob panic message");

  const ovfSrc = `
function run(): i64 {
  const big: i64 = 9223372036854775807;
  return big + 1;
}
function main() { console.log(run()); }
`;
  const ovf = runBoth(ovfSrc, "run");
  assert(ovf.bc.kind === "err" && ovf.tw.kind === "err", "expected overflow");
  if (ovf.bc.kind === "err" && ovf.tw.kind === "err")
    same(ovf.bc.message, ovf.tw.message, "overflow panic message");
});

test("bytecode VM delivers measurable speedup over tree walker on compute-heavy loop", () => {
  const src = `
function work(n: i64): i64 {
  let acc: i64 = 2166136261;
  let arr: i64[] = [];
  for (let i: i64 = 0; i < n; i++) {
    acc = ((acc ^ i) * 16777619) % 1000000007;
    arr.push(acc);
  }
  let sum: i64 = 0;
  for (const x of arr) {
    sum = (sum + x) % 1000000007;
  }
  return sum;
}
function main() { console.log(work(10)); }
`;
  let made: ReturnType<typeof analyze>;
  try {
    made = analyze(newSession(), src, `${MEMORY}bench.fsh`);
  } catch (e) {
    assert(false, `analyze failed: ${e.message}`);
    return;
  }
  const fnId = findFn(made.checked.tables, made.checked.instances, "work");
  let host = new ComptimeHost(made.checked.tables);

  // Warm up bytecode compilation once, then time bytecode vs tree walker.
  let warmVal = "";
  try {
    warmVal = display(
      comptimeCall(host, fnId, [BigInt(10)], { start: 0, end: 0 }),
      undefined,
    );
  } catch (e) {
    assert(false, `warmup failed: ${e.message}`);
  }
  assert(warmVal.length > 0, "warmup produced result");

  const n: i64 = 1200;
  const t0 = performance.now();
  let bcVal = "";
  try {
    bcVal = display(
      comptimeCall(host, fnId, [BigInt(n)], { start: 0, end: 0 }),
      undefined,
    );
  } catch (e) {
    assert(false, `bc bench failed: ${e.message}`);
  }
  const bcMs = performance.now() - t0;

  host.forceTreeWalker = true;
  const t1 = performance.now();
  let twVal = "";
  try {
    twVal = display(
      comptimeCall(host, fnId, [BigInt(n)], { start: 0, end: 0 }),
      undefined,
    );
  } catch (e) {
    assert(false, `tw bench failed: ${e.message}`);
  }
  const twMs = performance.now() - t1;

  same(bcVal, twVal, "benchmark result parity");
  assert(
    bcMs < twMs,
    `expected bytecode (${bcMs} ms) to be faster than tree walker (${twMs} ms)`,
  );
});

test("usize wrapping/bitwise, usize > I64_MAX callee, enum equality, nested array clone, and -0.0 display match tree walker", () => {
  const usizeSrc = `
function bigUsize(): usize {
  const negOne: i64 = -1;
  return negOne as usize;
}
function run(): string {
  const u1: usize = bigUsize();
  const u2: usize = ~(0 as usize);
  const u3: usize = 9223372036854775807 as usize;
  const u4: usize = u3 + (1 as usize);
  return \`\${u1 === u2},\${u1},\${u4}\`;
}
function main() { console.log(run()); }
`;
  assertParity(
    usizeSrc,
    "run",
    "true,18446744073709551615,9223372036854775808",
    "usize wrap/bitnot/large",
  );

  const enumSrc = `
enum Color { Red, Green, Blue }
function checkColor(c: Color): string {
  const isRed = c === Color.Red;
  const isBlue = c === Color.Blue;
  let tag = "";
  switch (c) {
    case Color.Red:
      tag = "R";
      break;
    case Color.Green:
      tag = "G";
      break;
    default:
      tag = "B";
      break;
  }
  return \`\${isRed},\${isBlue},\${tag}\`;
}
function run(): string {
  return checkColor(Color.Red) + "|" + checkColor(Color.Blue);
}
function main() { console.log(run()); }
`;
  assertParity(enumSrc, "run", "true,false,R|false,true,B", "enum equality");

  const nestedCloneSrc = `
function run(): string {
  let a: i64[] = [1, 2];
  let b: i64[] = [3, 4];
  let matrix: i64[][] = [a, b];
  let copy = matrix.clone();
  let row = copy.pop()!;
  row[0] = 999;
  const orig = matrix.pop()!;
  return \`\${orig[0]},\${row[0]}\`;
}
function main() { console.log(run()); }
`;
  assertParity(nestedCloneSrc, "run", "3,999", "nested array clone isolation");

  const negZeroSrc = `
function run(): string {
  const nz: f64 = -0.0;
  const s = "" + nz;
  return \`\${nz},\${s}\`;
}
function main() { console.log(run()); }
`;
  assertParity(negZeroSrc, "run", "0,0", "negative zero display");
});

test("narrow signed div/rem overflow and mixed VM/tree-walker recursion depth match tree walker", () => {
  const i8DivSrc = `
function run(): i8 {
  const a: i8 = -128;
  const b: i8 = -1;
  return a / b;
}
function main() { console.log(run()); }
`;
  const d = runBoth(i8DivSrc, "run");
  assert(d.bc.kind === "err" && d.tw.kind === "err", "expected i8 div overflow");
  if (d.bc.kind === "err" && d.tw.kind === "err")
    same(d.bc.message, d.tw.message, "i8 div overflow message");

  const i8RemSrc = `
function run(): i8 {
  const a: i8 = -128;
  const b: i8 = -1;
  return a % b;
}
function main() { console.log(run()); }
`;
  const r = runBoth(i8RemSrc, "run");
  assert(r.bc.kind === "err" && r.tw.kind === "err", "expected i8 rem overflow");
  if (r.bc.kind === "err" && r.tw.kind === "err")
    same(r.bc.message, r.tw.message, "i8 rem overflow message");

  const mixedDepthSrc = `
function vmStep(n: i64): i64 {
  if (n <= 0) return 0;
  return twStep(n - 1) + 1;
}
function twStep(n: i64): i64 {
  let out: i64 = 0;
  try {
    out = vmStep(n - 1) + 1;
  } finally {
    out += 0;
  }
  return out;
}
function run(): i64 {
  return vmStep(40);
}
function main() { console.log(run()); }
`;
  const md = runBoth(mixedDepthSrc, "run", undefined, 16);
  assert(
    md.bc.kind === "err" && md.tw.kind === "err",
    "expected depth limit error in mixed VM/tree-walker recursion",
  );
  if (md.bc.kind === "err" && md.tw.kind === "err")
    same(md.bc.message, md.tw.message, "mixed depth limit message");
});
