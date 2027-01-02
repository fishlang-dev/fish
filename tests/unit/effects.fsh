// Unit tests for the unified inferred effect system (`src/effects.fsh`):
// effect lattice operations, all five orthogonal effect dimensions (async, throws, blocking,
// allocates, capabilities), transitive fixed-point propagation including mutual recursion,
// `@noalloc` verification with E0613 diagnostics, blocking warning integration, and
// `--effects` human/JSON reporting.
import { check, type Checked } from "../../src/check.fsh";
import { flagsOf } from "../../src/commands.fsh";
import { newCompilation } from "../../src/compilation.fsh";
import { CompileError } from "../../src/diag.fsh";
import {
  CAP_ALL,
  CAP_FFI,
  CAP_FS,
  CAP_NET,
  CAP_SPAWN,
  CAP_UNSAFE,
  EFF_ALLOC,
  EFF_ASYNC,
  EFF_BLOCKING,
  EFF_NONE,
  EFF_THROWS,
  capabilitiesOf,
  capabilityBit,
  collectEffectReport,
  effectHas,
  effectJoin,
  effectMeet,
  effectNames,
  effectSetOf,
  effectSubset,
  formatEffectSet,
  formatEffectsReport,
  inferEffects,
  isBlockingInstance,
  type EffectReportEntry,
} from "../../src/effects.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { flatten, load, MEMORY } from "../../src/modules.fsh";
import { same } from "./support.fsh";

function checkOk(src: string): Checked {
  try {
    let compilation = newCompilation(cachedSession());
    let loaded = load(compilation, MEMORY + "effects_test.fsh", src);
    const program = flatten(compilation, loaded, false);
    return check(compilation, program, false);
  } catch (e) {
    panic(`expected check to succeed, got: ${e.message}`);
  }
}

function checkErr(src: string): CompileError | undefined {
  try {
    let compilation = newCompilation(cachedSession());
    let loaded = load(compilation, MEMORY + "effects_err.fsh", src);
    const program = flatten(compilation, loaded, false);
    check(compilation, program, false);
  } catch (e) {
    if (e instanceof CompileError) return e;
    return new CompileError("internal", e.message, 0, 0);
  }
  return undefined;
}

function entryNamed(
  entries: Ref<EffectReportEntry[]>,
  name: string,
): EffectReportEntry {
  for (const e of entries) {
    if (e.name === name) return e.clone();
  }
  assert(false, `expected effect report entry for '${name}'`);
  return entries[0]!.clone();
}

test("effect lattice operations and formatting", () => {
  const ab = effectJoin(EFF_ASYNC, EFF_ALLOC);
  assert(effectHas(ab, EFF_ASYNC), "join includes async");
  assert(effectHas(ab, EFF_ALLOC), "join includes alloc");
  assert(!effectHas(ab, EFF_BLOCKING), "join excludes blocking");
  assert(effectSubset(EFF_ASYNC, ab), "async <= async|alloc");
  assert(!effectSubset(ab, EFF_ASYNC), "async|alloc !<= async");
  assert(
    effectMeet(ab, effectJoin(EFF_ALLOC, EFF_THROWS)) === EFF_ALLOC,
    "effectMeet",
  );

  assert(capabilityBit("net") === CAP_NET, "cap net");
  assert(capabilityBit("fs") === CAP_FS, "cap fs");
  assert(capabilityBit("spawn") === CAP_SPAWN, "cap spawn");
  assert(capabilityBit("ffi") === CAP_FFI, "cap ffi");
  assert(capabilityBit("unsafe") === CAP_UNSAFE, "cap unsafe");
  same(capabilitiesOf(CAP_ALL).join(","), "net,fs,spawn,ffi,unsafe", "all caps");

  same(effectNames(EFF_NONE).join(","), "pure", "pure name");
  const combo = effectJoin(
    effectJoin(EFF_ASYNC, EFF_THROWS),
    effectJoin(CAP_FS, CAP_NET),
  );
  const set = effectSetOf(combo, "Error");
  assert(set.async, "set.async");
  assert(set.throws, "set.throws");
  assert(!set.blocking, "!set.blocking");
  assert(!set.allocates, "!set.allocates");
  same(set.capabilities.join(","), "net,fs", "combo caps");
  same(formatEffectSet(set), "async, throws(Error), cap:net, cap:fs", "formatEffectSet");
});

test("all five orthogonal effect dimensions on individual functions", () => {
  const src = `
import { readFileSync } from "std:fs";
import { spawnSync } from "std:child_process";

declare function getpid(): i32;

function pureAdd(a: i64, b: i64): i64 {
  return a + b;
}

async function asyncOnly(n: i64): Promise<i64> {
  return n * 2;
}

function throwsOnly(n: i64): i64 throws i64 {
  if (n < 0) throw -1;
  return n;
}

function catchesThrow(n: i64): i64 {
  try {
    return throwsOnly(n);
  } catch {
    return 0;
  }
}

@blocking
function blocksOnly(n: i64): i64 {
  return n + 1;
}

function allocArray(n: i64): i64[] {
  return [n, n + 1];
}

function usesUnsafe(n: i64): i64 {
  unsafe {
    return n + 1;
  }
}

function usesFfi(): i32 {
  unsafe {
    return getpid();
  }
}

function usesFs(): string throws IoError {
  return readFileSync("/tmp/nonexistent.txt", "utf8");
}

function usesSpawn(): i64 {
  const res = spawnSync("true", []);
  return res.status ?? 0;
}

async function main(): Promise<void> {
  const a = pureAdd(1, 2);
  const b = await asyncOnly(a);
  const c = catchesThrow(b);
  const d = blocksOnly(c);
  const e = allocArray(d);
  const f = usesUnsafe(e.length as i64);
  const g = usesFfi();
  const h = usesSpawn();
  try {
    const _s = usesFs();
  } catch {}
  console.log(f + (g as i64) + h);
}
`;
  const checked = checkOk(src);
  const table =
    checked.effects !== undefined
      ? checked.effects!
      : inferEffects(checked.tables, checked.instances);
  const entries = collectEffectReport(checked.tables, checked.instances, table);

  const p = entryNamed(entries, "pureAdd");
  assert(!p.async && !p.throws && !p.blocking && !p.allocates, "pureAdd pure");
  assert(p.capabilities.length === 0, "pureAdd caps");
  same(p.effects.join(","), "pure", "pureAdd effects");

  const a = entryNamed(entries, "asyncOnly");
  assert(a.async, "asyncOnly.async");
  assert(!a.throws, "asyncOnly.!throws");
  assert(!a.blocking, "asyncOnly.!blocking");
  assert(!a.allocates, "asyncOnly.!allocates");
  assert(a.capabilities.length === 0, "asyncOnly caps");

  const t = entryNamed(entries, "throwsOnly");
  assert(!t.async && t.throws && !t.blocking && !t.allocates, "throwsOnly");
  assert(t.capabilities.length === 0, "throwsOnly caps");

  const ct = entryNamed(entries, "catchesThrow");
  assert(!ct.throws, "catchesThrow catches error so throws=false");

  const b = entryNamed(entries, "blocksOnly");
  assert(!b.async && !b.throws && b.blocking && !b.allocates, "blocksOnly");
  assert(b.capabilities.length === 0, "blocksOnly caps");

  const al = entryNamed(entries, "allocArray");
  assert(!al.async && !al.throws && !al.blocking && al.allocates, "allocArray");
  assert(al.capabilities.length === 0, "allocArray caps");

  const u = entryNamed(entries, "usesUnsafe");
  assert(!u.async && !u.throws && !u.blocking && !u.allocates, "usesUnsafe");
  same(u.capabilities.join(","), "unsafe", "usesUnsafe caps");

  const ffi = entryNamed(entries, "usesFfi");
  assert(ffi.capabilities.includes("ffi"), "usesFfi has cap:ffi");
  assert(ffi.capabilities.includes("unsafe"), "usesFfi has cap:unsafe");

  const fsFn = entryNamed(entries, "usesFs");
  assert(fsFn.capabilities.includes("fs"), "usesFs has cap:fs");
  assert(fsFn.throws, "usesFs throws");

  const sp = entryNamed(entries, "usesSpawn");
  assert(sp.capabilities.includes("spawn"), "usesSpawn has cap:spawn");
});

test("transitive fixed-point propagation including mutual recursion and await", () => {
  const src = `
@blocking
function leafBlock(n: i64): i64 {
  return n + 1;
}

function leafAlloc(n: i64): i64[] {
  return [n];
}

function ping(n: i64): i64 {
  if (n <= 0) return 0;
  return pong(n - 1);
}

function pong(n: i64): i64 {
  if (n <= 0) {
    const xs = leafAlloc(n);
    return leafBlock(xs.length as i64);
  }
  return ping(n - 1);
}

async function asyncWorker(n: i64): Promise<i64> {
  unsafe {
    return n + 1;
  }
}

async function asyncCaller(n: i64): Promise<i64> {
  return await asyncWorker(n);
}

async function main(): Promise<void> {
  const x = ping(2);
  const y = await asyncCaller(x);
  console.log(y);
}
`;
  const checked = checkOk(src);
  const table = checked.effects!;
  const entries = collectEffectReport(checked.tables, checked.instances, table);

  const ping = entryNamed(entries, "ping");
  const pong = entryNamed(entries, "pong");
  assert(ping.blocking, "ping inherits blocking through mutual recursion");
  assert(ping.allocates, "ping inherits allocates through mutual recursion");
  assert(pong.blocking, "pong inherits blocking");
  assert(pong.allocates, "pong inherits allocates");

  const caller = entryNamed(entries, "asyncCaller");
  assert(caller.async, "asyncCaller is async");
  assert(
    caller.capabilities.includes("unsafe"),
    "asyncCaller inherits cap:unsafe from awaited asyncWorker",
  );
});

test("blocking warning W0004 integrates with unified effect table", () => {
  const src = `
@blocking
function slowIo(): i64 {
  return 42;
}

function helper(): i64 {
  return slowIo();
}

async function handler(): Promise<i64> {
  return helper();
}

async function main(): Promise<void> {
  console.log(await handler());
}
`;
  const checked = checkOk(src);
  const table = checked.effects!;
  let sawBlocking = false;
  for (const id of checked.instances) {
    const entry = table.byInstance.get(id);
    if (entry !== undefined && entry.name === "helper") {
      assert(isBlockingInstance(table, id), "helper marked blocking in EffectTable");
      sawBlocking = true;
    }
  }
  assert(sawBlocking, "found helper instance");
  assert(
    checked.warnings.some((w) => w.code === "W0004"),
    "async handler calling transitive @blocking helper emits W0004",
  );
});

test("@noalloc accepts stack-only functions, value objects, tuples, plain classes, FixedArray, Atomic, and Cell", () => {
  const src = `
const g_counter = new Atomic<i64>(0);

class Point {
  x: i64;
  y: i64;
  constructor(x: i64, y: i64) {
    this.x = x;
    this.y = y;
  }
}

@noalloc
function leaf(a: i64, b: i64): i64 {
  return a * 3 + b;
}

@noalloc
function stackWork(n: i64): i64 {
  let buf: FixedArray<i64, 4> = [1, 2, 3, 4];
  const pair: [i64, i64] = [n, n + 1];
  const obj = { a: pair[0], b: pair[1] };
  const pt = new Point(obj.a, obj.b);
  const cell = new Cell<i64>(pt.x + pt.y);
  let acc: i64 = cell.get();
  for (let i: usize = 0; i < 4; i++) {
    acc += leaf(buf[i], n);
  }
  g_counter.add(1);
  return acc;
}

@noAlloc
function aliasSpelling(x: i64): i64 {
  return stackWork(x);
}

function main(): void {
  console.log(aliasSpelling(5));
}
`;
  const checked = checkOk(src);
  const entries = collectEffectReport(
    checked.tables,
    checked.instances,
    checked.effects!,
  );
  const sw = entryNamed(entries, "stackWork");
  assert(sw.noAlloc, "stackWork marked noAlloc");
  assert(!sw.allocates, "stackWork does not allocate");
});

test("@noalloc rejects direct allocations and heap-allocating constructors with E0613", () => {
  const cases: [string, string][] = [
    [
      "array literal",
      `
@noalloc
function bad(): i64 {
  const xs = [1, 2, 3];
  return xs.length as i64;
}
function main(): void { console.log(bad()); }
`,
    ],
    [
      "heap-allocating class constructor",
      `
class Bag {
  items: i64[];
  constructor(n: i64) {
    this.items = [n];
  }
}
@noalloc
function bad(n: i64): i64 {
  const b = new Bag(n);
  return b.items.length as i64;
}
function main(): void { console.log(bad(1)); }
`,
    ],
    [
      "string concatenation",
      `
@noalloc
function bad(a: string, b: string): usize {
  const c = a + b;
  return c.length;
}
function main(): void { console.log(bad("hi", "there")); }
`,
    ],
    [
      "string interpolation",
      `
@noalloc
function bad(n: i64): usize {
  const s = \`n=\${n}\`;
  return s.length;
}
function main(): void { console.log(bad(7)); }
`,
    ],
    [
      "new Map",
      `
@noalloc
function bad(): usize {
  const m = new Map<string, i64>();
  return m.size;
}
function main(): void { console.log(bad()); }
`,
    ],
    [
      "Array.push",
      `
@noalloc
function bad(xs: Mut<i64[]>): usize {
  xs.push(1);
  return xs.length;
}
function main(): void { let a: i64[] = []; console.log(bad(a)); }
`,
    ],
    [
      "closure allocation",
      `
@noalloc
function bad(n: i64): i64 {
  const f = (x: i64) => x + n;
  return f(1);
}
function main(): void { console.log(bad(3)); }
`,
    ],
  ];

  for (const [label, src] of cases) {
    const err = checkErr(src);
    assert(err !== undefined, `expected E0613 for ${label}`);
    same(err!.code, "E0613", label);
  }
});

test("@noalloc rejects transitive allocations across call chains and mutual recursion with E0613", () => {
  const chainSrc = `
function leafAlloc(n: i64): i64[] {
  return [n];
}

function middle(n: i64): i64 {
  return leafAlloc(n).length as i64;
}

@noalloc
function topEntry(n: i64): i64 {
  return middle(n);
}

function main(): void {
  console.log(topEntry(1));
}
`;
  const err1 = checkErr(chainSrc);
  assert(err1 !== undefined, "expected E0613 for transitive allocation");
  same(err1!.code, "E0613", "transitive alloc code");
  assert(
    err1!.message.includes("topEntry -> middle -> leafAlloc"),
    `expected call chain in message, got: ${err1!.message}`,
  );

  const recSrc = `
@noalloc
function recA(n: i64): i64 {
  if (n <= 0) return 0;
  return recB(n - 1);
}

function recB(n: i64): i64 {
  if (n <= 0) {
    const xs = [1, 2];
    return xs.length as i64;
  }
  return recA(n - 1);
}

function main(): void {
  console.log(recA(2));
}
`;
  const err2 = checkErr(recSrc);
  assert(err2 !== undefined, "expected E0613 for mutual recursion allocation");
  same(err2!.code, "E0613", "mutual recursion alloc code");
});

test("@noalloc rejects direct and transitive indirect calls (function, closure, Dyn)", () => {
  const directFn = `
function id1(x: i64): i64 { return x + 1; }
function id2(x: i64): i64 { return x + 2; }

@noalloc
function callDirect(cb: (x: i64) => i64): i64 {
  return cb(1);
}

function main(): void {
  let flag = true;
  const fnVal: (x: i64) => i64 = flag ? id1 : id2;
  console.log(callDirect(fnVal));
}
`;
  const errDirect = checkErr(directFn);
  assert(errDirect !== undefined, "expected E0613 for direct indirect call");
  same(errDirect!.code, "E0613", "direct indirect call code");

  const transitiveFn = `
function id1(x: i64): i64 { return x + 1; }
function id2(x: i64): i64 { return x + 2; }

function invokeHelper(cb: (x: i64) => i64): i64 {
  return cb(1);
}

@noalloc
function topIndirect(cb: (x: i64) => i64): i64 {
  return invokeHelper(cb);
}

function main(): void {
  let flag = true;
  const fnVal: (x: i64) => i64 = flag ? id1 : id2;
  console.log(topIndirect(fnVal));
}
`;
  const errTrans = checkErr(transitiveFn);
  assert(errTrans !== undefined, "expected E0613 for transitive indirect call");
  same(errTrans!.code, "E0613", "transitive indirect call code");
  assert(
    errTrans!.message.includes("topIndirect -> invokeHelper"),
    `expected indirect call chain in message, got: ${errTrans!.message}`,
  );

  const dynIndirect = `
interface Runner {
  run(x: i64): i64;
}
class SimpleRunner implements Runner {
  run(x: i64): i64 { return x + 1; }
}
function callDyn(r: Ref<Dyn<Runner>>): i64 {
  return r.run(1);
}
@noalloc
function topDyn(r: Ref<Dyn<Runner>>): i64 {
  return callDyn(r);
}
function main(): void {
  const r: Dyn<Runner> = new SimpleRunner();
  console.log(topDyn(r));
}
`;
  const errDyn = checkErr(dynIndirect);
  assert(errDyn !== undefined, "expected E0613 for transitive Dyn call");
  same(errDyn!.code, "E0613", "transitive Dyn call code");
});

test("@noalloc rejects unsupported class members with E1104", () => {
  const fieldSrc = `
class BadField {
  @noalloc
  x: i64 = 1;
}
function main(): void {
  const b = new BadField();
  console.log(b.x);
}
`;
  const errField = checkErr(fieldSrc);
  assert(errField !== undefined, "expected E1104 on class field");
  same(errField!.code, "E1104", "class field code");

  const abstractSrc = `
abstract class BadAbstract {
  @noalloc
  abstract compute(x: i64): i64;
}
function main(): void {}
`;
  const errAbstract = checkErr(abstractSrc);
  assert(errAbstract !== undefined, "expected E1104 on bodyless abstract method");
  same(errAbstract!.code, "E1104", "abstract method code");

  const genSrc = `
class BadGen {
  @noalloc
  *gen(): Generator<i64> {
    yield 1;
  }
}
function main(): void {}
`;
  const errGen = checkErr(genSrc);
  assert(errGen !== undefined, "expected E1104 on generator method");
  same(errGen!.code, "E1104", "generator method code");
});

test("@noalloc rejects allocating setters and awaited futures with witness chains", () => {
  const setterSrc = `
class Box {
  items: i64[] = [];
  set value(n: i64) {
    this.items.push(n);
  }
}

@noalloc
function writeBox(b: Mut<Box>, n: i64): void {
  b.value = n;
}

function main(): void {
  let b = new Box();
  writeBox(b, 42);
  console.log(b.items.length);
}
`;
  const errSetter = checkErr(setterSrc);
  assert(errSetter !== undefined, "expected E0613 for allocating setter");
  same(errSetter!.code, "E0613", "allocating setter code");
  assert(
    errSetter!.message.includes("writeBox ->"),
    `expected setter call chain in message, got: ${errSetter!.message}`,
  );

  const awaitSrc = `
async function allocAsync(n: i64): Promise<i64> {
  const xs = [n, n + 1];
  return xs.length as i64;
}

@noalloc
async function topAsync(n: i64): Promise<i64> {
  return await allocAsync(n);
}

async function main(): Promise<void> {
  console.log(await topAsync(1));
}
`;
  const errAwait = checkErr(awaitSrc);
  assert(errAwait !== undefined, "expected E0613 for awaited allocating future");
  same(errAwait!.code, "E0613", "awaited allocating future code");
  assert(
    errAwait!.message.includes("topAsync -> allocAsync"),
    `expected awaited future chain in message, got: ${errAwait!.message}`,
  );
});

test("collectEffectReport joins effects across monomorphized generic instances", () => {
  const src = `
interface Op {
  run(x: i64): i64;
}

class PureOp implements Op {
  run(x: i64): i64 {
    return x + 1;
  }
}

@blocking
function slowWork(x: i64): i64 {
  const xs = [x];
  return xs.length as i64;
}

class SlowOp implements Op {
  run(x: i64): i64 {
    return slowWork(x);
  }
}

function apply<T extends Op>(n: i64, op: Ref<T>): i64 {
  return op.run(n);
}

function main(): void {
  const p = new PureOp();
  const s = new SlowOp();
  console.log(apply(1, p) + apply(2, s));
}
`;
  const checked = checkOk(src);
  const entries = collectEffectReport(
    checked.tables,
    checked.instances,
    checked.effects!,
  );
  const ap = entryNamed(entries, "apply");
  assert(ap.blocking, "joined apply entry includes blocking from second monomorphization");
  assert(ap.allocates, "joined apply entry includes allocates from second monomorphization");
});

test("--effects flag registration and human/JSON report formatting", () => {
  assert(
    flagsOf("check").includes("--effects"),
    "fishc check usage includes --effects",
  );
  assert(
    !flagsOf("build").includes("--effects"),
    "fishc build usage does not include --effects",
  );

  const src = `
@noalloc
function fastSum(a: i64, b: i64): i64 {
  return a + b;
}

function makeList(n: i64): i64[] {
  return [n];
}

function main(): void {
  console.log(fastSum(1, makeList(2).length as i64));
}
`;
  const checked = checkOk(src);
  const human = formatEffectsReport(
    checked.tables,
    checked.instances,
    checked.effects!,
    false,
  );
  assert(human.includes("fastSum"), `human report missing fastSum:\n${human}`);
  assert(human.includes("pure"), `human report missing pure:\n${human}`);
  assert(human.includes("[@noalloc]"), `human report missing [@noalloc]:\n${human}`);
  assert(human.includes("makeList"), `human report missing makeList:\n${human}`);
  assert(human.includes("allocates"), `human report missing allocates:\n${human}`);

  const jsonText = formatEffectsReport(
    checked.tables,
    checked.instances,
    checked.effects!,
    true,
  );
  assert(jsonText.includes('"functions": ['), `json report malformed:\n${jsonText}`);
  assert(jsonText.includes('"name": "fastSum"'), "json has fastSum");
  assert(jsonText.includes('"noAlloc": true'), "json has noAlloc: true");
  assert(jsonText.includes('"allocates": true'), "json has allocates: true");
});
