// Unit tests for verified contracts (`@requires`, `@ensures`, `@invariant`, loop `invariant(...)`,
// `old(...)`): SMT-LIB2 emission, counterexample model parsing, parser/typechecker validation,
// z3-backed proofs and refutations, missing-solver fallback, and runtime contract assertions.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import type { InstanceId } from "../../src/arenas.fsh";
import { check } from "../../src/check.fsh";
import { codegenChecked } from "../../src/codegen.fsh";
import { newCompilation } from "../../src/compilation.fsh";
import {
  buildSingleModelScript,
  buildSmtScript,
  findZ3,
  formatCounterexample,
  parseSmtModel,
  type SmtVc,
} from "../../src/contracts.fsh";
import { CompileError } from "../../src/diag.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { flatten, load, MEMORY } from "../../src/modules.fsh";
import { NATIVE } from "../../src/native.fsh";
import { same } from "./support.fsh";

function checkResult(src: string): {
  error: CompileError | undefined;
  warnings: string[];
  verifiedCount: usize;
} {
  try {
    let compilation = newCompilation(cachedSession());
    let loaded = load(compilation, MEMORY + "contracts_test.fsh", src);
    const program = flatten(compilation, loaded, false);
    const checked = check(compilation, program, false);
    let warnings: string[] = [];
    for (const w of checked.warnings) warnings.push(w.message);
    return {
      error: undefined,
      warnings,
      verifiedCount: checked.tables.verifiedContracts.size,
    };
  } catch (e) {
    if (e instanceof CompileError) {
      return { error: e, warnings: [], verifiedCount: 0 };
    }
    return {
      error: new CompileError("internal", e.message, 0, 0),
      warnings: [],
      verifiedCount: 0,
    };
  }
}

function emitIr(src: string, release: boolean): string {
  let ir = "";
  try {
    let compilation = newCompilation(cachedSession());
    let loaded = load(compilation, MEMORY + "contracts_ir.fsh", src);
    const program = flatten(compilation, loaded, false);
    const checked = check(compilation, program, false);
    const done = codegenChecked(checked, {
      src,
      file: MEMORY + "contracts_ir.fsh",
      release,
      panic: "unwind",
      keep: false,
    });
    ir = done.ir.join("\n");
  } catch (e) {
    assert(false, `compile failed: ${e.message}`);
  }
  return ir;
}

function compileAndRun(
  src: string,
  release: boolean,
): { status: i64; stdout: string; stderr: string } {
  const ir = emitIr(src, release);
  let result = { status: -1 as i64, stdout: "", stderr: "" };
  try {
    const dir = mkdtempSync(join(tmpdir(), "fish-contracts-"));
    try {
      const llPath = join(dir, "prog.ll");
      const cPath = join(dir, "rt.c");
      const binPath = join(dir, "prog");
      writeFileSync(llPath, ir);
      writeFileSync(cPath, NATIVE);
      const cc = spawnSync("clang", [
        release ? "-O2" : "-O0",
        "-DFSH_LOCK_ORDER",
        "-Wno-override-module",
        llPath,
        cPath,
        "-o",
        binPath,
        "-lm",
        "-lpthread",
      ]);
      assert(
        cc.status === 0,
        `clang failed (${release ? "release" : "debug"}):\n${new TextDecoder().decode(cc.stderr)}`,
      );
      const run = spawnSync(binPath, []);
      result = {
        status: run.status === null ? -1 : run.status!,
        stdout: new TextDecoder().decode(run.stdout),
        stderr: new TextDecoder().decode(run.stderr),
      };
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  } catch (e) {
    assert(false, `compile/run io error: ${e.message}`);
  }
  return result;
}

test("SMT-LIB2 script builder selects logic and wraps VCs in push/pop", () => {
  const vcLinear: SmtVc = {
    id: 0,
    instance: 1 as InstanceId,
    kind: "ensures",
    label: "result >= 0",
    fnName: "absVal",
    start: 0,
    end: 10,
    decls: [{ name: "x__0", sort: "Int" }],
    assumptions: ["(> x__0 (- 9223372036854775808))"],
    goal: "(>= (ite (< x__0 0) (- x__0) x__0) 0)",
    trackedVars: [["x", "x__0"]],
    logic: "QF_LIA",
  };
  const linearScript = buildSmtScript([vcLinear.clone()]);
  assert(linearScript.includes("(set-logic QF_LIA)"));
  assert(linearScript.includes("(push)"));
  assert(linearScript.includes("(declare-const x__0 Int)"));
  assert(linearScript.includes("(check-sat)"));
  assert(linearScript.includes("(pop)"));

  const vcNonLinear: SmtVc = {
    id: 1,
    instance: 2 as InstanceId,
    kind: "ensures",
    label: "2 * result === n * (n - 1)",
    fnName: "sumTo",
    start: 0,
    end: 10,
    decls: [{ name: "n__0", sort: "Int" }],
    assumptions: ["(>= n__0 0)"],
    goal: "(= (* 2 n__0) (* n__0 (- n__0 1)))",
    trackedVars: [["n", "n__0"]],
    logic: "QF_NIA",
  };
  const mixedScript = buildSmtScript([vcLinear.clone(), vcNonLinear.clone()]);
  assert(mixedScript.includes("(set-logic QF_NIA)"));

  const modelScript = buildSingleModelScript(vcLinear);
  assert(modelScript.includes("(check-sat)"));
  assert(modelScript.includes("(get-model)"));
});

test("SMT counterexample model parser extracts integers, negatives, and booleans", () => {
  const sample = `sat
(
  (define-fun x__0 () Int
    (- 9223372036854775808))
  (define-fun hi__1 () Int
    42)
  (define-fun flag__2 () Bool
    false)
)
`;
  const parsed = parseSmtModel(sample);
  same(parsed.get("x__0") ?? "", "-9223372036854775808", "neg i64.MIN");
  same(parsed.get("hi__1") ?? "", "42", "pos int");
  same(parsed.get("flag__2") ?? "", "false", "bool");
  const formatted = formatCounterexample(parsed, [
    ["x", "x__0"],
    ["hi", "hi__1"],
    ["flag", "flag__2"],
  ]);
  same(
    formatted,
    "x = -9223372036854775808, hi = 42, flag = false",
    "formatted counterexample",
  );
});

test("parser and typechecker reject malformed contract decorators and expressions", () => {
  // Missing argument on @requires
  const missingArg = checkResult(`
@requires
function f(x: i64): i64 { return x; }
function main(): void { f(1); }
`);
  assert(missingArg.error !== undefined);
  same(missingArg.error!.code, "E1104", "missing arg code");

  // @requires on a class
  const reqOnClass = checkResult(`
@requires(true)
class Bad { x: i64 = 0; }
function main(): void { const b = new Bad(); console.log(b.x); }
`);
  assert(reqOnClass.error !== undefined);
  same(reqOnClass.error!.code, "E1104", "requires on class code");

  // @invariant on a function
  const invOnFn = checkResult(`
@invariant(true)
function f(x: i64): i64 { return x; }
function main(): void { f(1); }
`);
  assert(invOnFn.error !== undefined);
  same(invOnFn.error!.code, "E1104", "invariant on fn code");

  // Non-boolean @requires condition
  const nonBoolReq = checkResult(`
@requires(42)
function f(x: i64): i64 { return x; }
function main(): void { f(1); }
`);
  assert(nonBoolReq.error !== undefined);
  same(nonBoolReq.error!.code, "E0102", "non-bool requires code");

  // old(...) outside @ensures
  const oldOutside = checkResult(`
function f(x: i64): i64 { return old(x); }
function main(): void { f(1); }
`);
  assert(oldOutside.error !== undefined);
  same(oldOutside.error!.code, "E0612", "old outside ensures code");

  // Non-boolean loop invariant(...)
  const badLoopInv = checkResult(`
function f(n: i64): i64 {
  let i: i64 = 0;
  while (i < n) {
    invariant(i);
    i = i + 1;
  }
  return i;
}
function main(): void { f(3); }
`);
  assert(badLoopInv.error !== undefined);
  same(badLoopInv.error!.code, "E0111", "non-bool loop invariant code");
});

test("SMT solver proves valid requires, ensures, old, class invariants, and loop invariants", () => {
  if (findZ3() === undefined) return;
  const res = checkResult(`
@requires(x > i64.MIN)
@ensures(result >= 0)
function safeAbs(x: i64): i64 {
  if (x < 0) return -x;
  return x;
}

@requires(lo <= hi)
@ensures(result >= lo && result <= hi)
function clamp(x: i64, lo: i64, hi: i64): i64 {
  if (x < lo) return lo;
  if (x > hi) return hi;
  return x;
}

@requires(0 <= lo && lo <= hi)
@ensures(result >= lo && result <= hi)
function midpoint(lo: i64, hi: i64): i64 {
  return lo + (hi - lo) / 2;
}

@requires(x < i64.MAX)
@ensures(result === old(x) + 1)
function inc(x: i64): i64 {
  return x + 1;
}

@requires(n >= 0 && n <= 1000000)
@ensures(2 * result === n * (n - 1))
function sumTo(n: i64): i64 {
  let s: i64 = 0;
  let i: i64 = 0;
  while (i < n) {
    invariant(i >= 0 && i <= n && 2 * s === i * (i - 1));
    s = s + i;
    i = i + 1;
  }
  return s;
}

@invariant(this.lo <= this.hi)
class Interval {
  lo: i64;
  hi: i64;
  @requires(lo <= hi)
  constructor(lo: i64, hi: i64) {
    this.lo = lo;
    this.hi = hi;
  }
  @requires(this.lo >= 0 && this.hi <= 1000000)
  @ensures(result >= 0)
  width(): i64 {
    return this.hi - this.lo;
  }
}

function main(): void {
  const a = safeAbs(-5);
  const c = clamp(12, 0, 10);
  const m = midpoint(4, 10);
  const k = inc(7);
  const s = sumTo(5);
  const iv = new Interval(2, 9);
  console.log(a + c + m + k + s + iv.width());
}
`);
  assert(
    res.error === undefined,
    `expected valid contracts to prove, got: ${res.error?.message ?? ""}`,
  );
  assert(
    res.verifiedCount >= 7,
    `expected at least 7 verified instances, got ${res.verifiedCount}`,
  );
});

test("SMT solver refutes invalid contracts and overflow with concrete counterexamples", () => {
  if (findZ3() === undefined) return;

  // abs(x) without x > i64.MIN overflows on -x when x = i64.MIN
  const absOverflow = checkResult(`
@ensures(result >= 0)
function badAbs(x: i64): i64 {
  if (x < 0) return -x;
  return x;
}
function main(): void { console.log(badAbs(1)); }
`);
  assert(absOverflow.error !== undefined, "expected badAbs to be refuted");
  same(absOverflow.error!.code, "E0612", "badAbs code");
  assert(
    absOverflow.error!.message.includes("counterexample:") &&
      absOverflow.error!.message.includes("-9223372036854775808"),
    `expected counterexample with i64.MIN, got: ${absOverflow.error!.message}`,
  );

  // (lo + hi) / 2 overflows when lo + hi > i64.MAX
  const midOverflow = checkResult(`
@requires(0 <= lo && lo <= hi)
@ensures(result >= lo && result <= hi)
function badMid(lo: i64, hi: i64): i64 {
  return (lo + hi) / 2;
}
function main(): void { console.log(badMid(1, 3)); }
`);
  assert(midOverflow.error !== undefined, "expected badMid overflow to be refuted");
  same(midOverflow.error!.code, "E0612", "badMid code");
  assert(
    midOverflow.error!.message.includes("overflow") &&
      midOverflow.error!.message.includes("counterexample:"),
    `expected overflow counterexample, got: ${midOverflow.error!.message}`,
  );

  // Wrong postcondition on clamp (strictly greater than lo)
  const badClamp = checkResult(`
@requires(lo <= hi)
@ensures(result > lo)
function badClamp(x: i64, lo: i64, hi: i64): i64 {
  if (x < lo) return lo;
  if (x > hi) return hi;
  return x;
}
function main(): void { console.log(badClamp(5, 0, 10)); }
`);
  assert(badClamp.error !== undefined, "expected badClamp to be refuted");
  same(badClamp.error!.code, "E0612", "badClamp code");
  assert(
    badClamp.error!.message.includes("counterexample:"),
    `expected counterexample, got: ${badClamp.error!.message}`,
  );

  // Wrong loop postcondition
  const badLoop = checkResult(`
@requires(n >= 0 && n <= 1000)
@ensures(2 * result === n * n)
function badSum(n: i64): i64 {
  let s: i64 = 0;
  let i: i64 = 0;
  while (i < n) {
    invariant(i >= 0 && i <= n && 2 * s === i * (i - 1));
    s = s + i;
    i = i + 1;
  }
  return s;
}
function main(): void { console.log(badSum(4)); }
`);
  assert(badLoop.error !== undefined, "expected badSum to be refuted");
  same(badLoop.error!.code, "E0612", "badSum code");
  assert(
    badLoop.error!.message.includes("counterexample:"),
    `expected counterexample, got: ${badLoop.error!.message}`,
  );
});

test("missing solver falls back to runtime checks with a warning", () => {
  const prev = process.env.FISH_Z3;
  process.env.FISH_Z3 = "none";
  try {
    const res = checkResult(`
@requires(lo <= hi)
@ensures(result >= lo && result <= hi)
function clamp(x: i64, lo: i64, hi: i64): i64 {
  if (x < lo) return lo;
  if (x > hi) return hi;
  return x;
}
function main(): void { console.log(clamp(5, 0, 10)); }
`);
    assert(
      res.error === undefined,
      `missing solver should warn, not fail: ${res.error?.message ?? ""}`,
    );
    assert(
      res.warnings.some((w) => w.includes("z3")),
      `expected missing-z3 warning, got: ${res.warnings.join("; ")}`,
    );
    assert(
      res.verifiedCount === 0,
      `expected 0 verified instances without z3, got ${res.verifiedCount}`,
    );
  } finally {
    if (prev === undefined) delete process.env.FISH_Z3;
    else process.env.FISH_Z3 = prev;
  }
});

test("runtime contract assertions enforce preconditions in dev mode and pass on valid calls", () => {
  const validProg = `
@requires(lo <= hi)
@ensures(result >= lo && result <= hi)
function clamp(x: i64, lo: i64, hi: i64): i64 {
  if (x < lo) return lo;
  if (x > hi) return hi;
  return x;
}

@requires(x < i64.MAX)
@ensures(result === old(x) + 1)
function inc(x: i64): i64 {
  return x + 1;
}

function main(): void {
  console.log(clamp(15, 0, 10));
  console.log(inc(41));
}
`;
  const ok = compileAndRun(validProg, false);
  assert(
    ok.status === 0,
    `expected valid program exit status 0, got ${ok.status}:\n${ok.stderr}`,
  );
  same(ok.stdout.trim(), "10\n42", "valid program stdout");

  // Caller passes lo > hi: runtime @requires check must panic in dev mode.
  const badCallProg = `
@requires(lo <= hi)
@ensures(result >= lo && result <= hi)
function clamp(x: i64, lo: i64, hi: i64): i64 {
  if (x < lo) return lo;
  if (x > hi) return hi;
  return x;
}

function main(): void {
  console.log(clamp(5, 10, 0));
}
`;
  const failed = compileAndRun(badCallProg, false);
  assert(failed.status !== 0, "expected runtime contract violation to panic");
  assert(
    failed.stderr.includes("contract failed (requires)"),
    `expected 'contract failed (requires)' in stderr, got: ${failed.stderr}`,
  );

  // Release build elides proved `@ensures` checks, but NEVER elides `@requires` checks
  // because uncontracted or external callers may violate preconditions.
  if (findZ3() !== undefined) {
    const relIr = emitIr(validProg, true);
    assert(
      !relIr.includes("contract failed (ensures)"),
      "expected proved @ensures check to be elided in release mode",
    );
    assert(
      relIr.includes("contract failed (requires)"),
      "expected @requires check to stay active in release mode",
    );
    const relBad = compileAndRun(badCallProg, true);
    assert(
      relBad.status !== 0 && relBad.stderr.includes("contract failed (requires)"),
      `expected @requires to panic in release mode, got status=${relBad.status} stderr=${relBad.stderr}`,
    );
  }
});

test("soundness regressions: signed %, narrowing as-cast, if-branch SSA, loop cond mutation, and old(this.x)", () => {
  // async function with @requires rejected
  const asyncContract = checkResult(`
@requires(x > 0)
async function f(x: i64): Promise<i64> { return x; }
async function main(): Promise<void> { await f(1); }
`);
  assert(asyncContract.error !== undefined);
  same(asyncContract.error!.code, "E1104", "async contract rejected");

  // non-Copy old(...) rejected
  const nonCopyOld = checkResult(`
@ensures(result === old(s).length)
function f(s: string): usize { return s.length; }
function main(): void { console.log(f("hi")); }
`);
  assert(nonCopyOld.error !== undefined);
  same(nonCopyOld.error!.code, "E0612", "non-Copy old rejected");

  if (findZ3() === undefined) return;

  // 1. Signed remainder `x % 2` can be negative (e.g. -1 % 2 === -1): must be REFUTED.
  const remNeg = checkResult(`
@ensures(result >= 0)
function modTwo(x: i64): i64 {
  return x % 2;
}
function main(): void { console.log(modTwo(-3)); }
`);
  assert(remNeg.error !== undefined, "expected signed x % 2 >= 0 to be refuted");
  same(remNeg.error!.code, "E0612", "signed remainder refuted");

  // 2. Narrowing cast `x as i8` must NOT be falsely proved unsat.
  const narrowCast = checkResult(`
@requires(x > 0)
@ensures(result > 0)
function toByte(x: i64): i8 {
  return x as i8;
}
function main(): void { console.log(toByte(200)); }
`);
  assert(
    narrowCast.verifiedCount === 0,
    `narrowing cast must not be marked verified, got ${narrowCast.verifiedCount}`,
  );
  assert(
    narrowCast.warnings.some((w) => w.includes("unsupported")),
    `expected unsupported warning for narrowing cast, got: ${narrowCast.warnings.join("; ")}`,
  );

  // 3. Reassignment inside `if` branch preserves SSA definition across merge.
  const ifSsa = checkResult(`
@requires(x > i64.MIN)
@ensures(result >= 0)
function absBranch(x: i64): i64 {
  let r: i64 = x;
  if (x < 0) {
    r = -x;
  }
  return r;
}
function main(): void { console.log(absBranch(-9)); }
`);
  assert(
    ifSsa.error === undefined && ifSsa.verifiedCount === 1,
    `expected if-branch SSA abs to prove, got err=${ifSsa.error?.message ?? ""} verified=${ifSsa.verifiedCount}`,
  );

  // 4. Mutation inside `while (i++ < n)` condition must havoc `i`, never falsely proving `result === 0`.
  const condMut = checkResult(`
@requires(n >= 0 && n <= 100)
@ensures(result === 0)
function badLoopCond(n: i64): i64 {
  let i: i64 = 0;
  while (i++ < n) {
    invariant(i >= 0 && i <= n + 1);
  }
  return i;
}
function main(): void { console.log(badLoopCond(3)); }
`);
  assert(
    condMut.error !== undefined,
    "expected while (i++ < n) with ensures(result === 0) to be refuted",
  );
  same(condMut.error!.code, "E0612", "loop cond mutation refuted");

  // 5. `old(this.x)` aliases pre-state `this.x` even when `this.x` is not mentioned in `@requires`.
  const oldField = checkResult(`
class Counter {
  x: i64;
  constructor(x: i64) { this.x = x; }
  @requires(delta >= 0 && delta <= 100)
  @ensures(this.x === old(this.x) + delta)
  add(this: Mut<this>, delta: i64): void {
    if (this.x <= 1000000) {
      this.x = this.x + delta;
    } else {
      return;
    }
  }
}
function main(): void {
  let c = new Counter(5);
  c.add(3);
  console.log(c.x);
}
`);
  // Because the `else` branch returns early without adding `delta`, `this.x === old(this.x) + delta`
  // must be REFUTED when `delta > 0`!
  assert(
    oldField.error !== undefined,
    "expected early-return Counter.add to be refuted for old(this.x) + delta",
  );
  same(oldField.error!.code, "E0612", "old(this.x) refuted on early return");

  const oldFieldValid = checkResult(`
class Counter2 {
  x: i64;
  constructor(x: i64) { this.x = x; }
  @requires(this.x <= 1000000 && delta >= 0 && delta <= 100)
  @ensures(this.x === old(this.x) + delta)
  add(this: Mut<this>, delta: i64): void {
    this.x = this.x + delta;
  }
}
function main(): void {
  let c = new Counter2(5);
  c.add(3);
  console.log(c.x);
}
`);
  assert(
    oldFieldValid.error === undefined && oldFieldValid.verifiedCount === 1,
    `expected valid old(this.x) to prove, got err=${oldFieldValid.error?.message ?? ""} verified=${oldFieldValid.verifiedCount}`,
  );
});
