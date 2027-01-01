// Unit tests for guaranteed threaded dispatch: `@musttail` direct and handler-table calls,
// `@tailcall`, and `@jumpTable` / dense integer `switch` lowering across the checker, LLVM IR
// codegen, and native arm64 backend.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { Lowering } from "../../src/arm64.fsh";
import { check } from "../../src/check.fsh";
import { codegenChecked } from "../../src/codegen.fsh";
import { newCompilation } from "../../src/compilation.fsh";
import { CompileError } from "../../src/diag.fsh";
import { Ir } from "../../src/irread.fsh";
import { objectOf } from "../../src/macho.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { NATIVE } from "../../src/native.fsh";
import { parse } from "../../src/parser.fsh";
import { same } from "./support.fsh";

function checkError(src: string): CompileError | undefined {
  try {
    let compilation = newCompilation(cachedSession());
    const program = parse(src, compilation.ids);
    check(compilation, program, false);
  } catch (e) {
    if (e instanceof CompileError) return e;
    return new CompileError("internal", e.message, 0, 0);
  }
  return undefined;
}

function emitIr(src: string, release: boolean): string {
  let ir = "";
  try {
    let compilation = newCompilation(cachedSession());
    const program = parse(src, compilation.ids);
    const checked = check(compilation, program, false);
    const done = codegenChecked(checked, {
      src,
      file: "threaded_dispatch_test.fsh",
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

function compileAndRunLlvm(src: string, release: boolean): string {
  const ir = emitIr(src, release);
  let out = "";
  try {
    const dir = mkdtempSync(join(tmpdir(), "fish-threaded-llvm-"));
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
      const run = spawnSync("env", ["FISH_LEAKS=1", binPath]);
      const errOut = new TextDecoder().decode(run.stderr);
      assert(
        run.status === 0,
        `program exited with ${run.status ?? -1}:\n${errOut}`,
      );
      assert(errOut === "", `unexpected stderr / leak report:\n${errOut}`);
      out = new TextDecoder().decode(run.stdout);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  } catch (e) {
    assert(false, `compile/run io error: ${e.message}`);
  }
  return out;
}

function compileAndRunArm64(src: string): string {
  const ir = emitIr(src, false);
  let out = "";
  try {
    const obj = objectOf(new TextEncoder().encode(ir));
    const dir = mkdtempSync(join(tmpdir(), "fish-threaded-arm64-"));
    try {
      const oPath = join(dir, "prog.o");
      const cPath = join(dir, "rt.c");
      const binPath = join(dir, "prog");
      writeFileSync(oPath, obj);
      writeFileSync(cPath, NATIVE);
      const cc = spawnSync("clang", [
        "-O0",
        "-DFSH_LOCK_ORDER",
        oPath,
        cPath,
        "-o",
        binPath,
        "-lm",
        "-lpthread",
      ]);
      assert(
        cc.status === 0,
        `arm64 link failed:\n${new TextDecoder().decode(cc.stderr)}`,
      );
      const run = spawnSync("env", ["FISH_LEAKS=1", binPath]);
      const errOut = new TextDecoder().decode(run.stderr);
      assert(
        run.status === 0,
        `arm64 program exited with ${run.status ?? -1}:\n${errOut}`,
      );
      assert(errOut === "", `unexpected arm64 stderr / leak report:\n${errOut}`);
      out = new TextDecoder().decode(run.stdout);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  } catch (e) {
    assert(false, `arm64 compile/run error: ${e.message}`);
  }
  return out;
}

test("checker rejects @musttail on non-call return expressions", () => {
  const e1 = checkError(
    "function f(n: i64): i64 { return @musttail 42; }\nfunction main(): void { f(1); }\n",
  );
  assert(
    e1 !== undefined && e1.message.includes("@musttail"),
    `expected @musttail error on literal, got: ${e1?.message ?? "none"}`,
  );

  const e2 = checkError(
    "function g(n: i64): i64 { return n; }\nfunction f(n: i64): i64 { return @musttail 1 + g(n); }\nfunction main(): void { f(1); }\n",
  );
  assert(
    e2 !== undefined && e2.message.includes("@musttail"),
    `expected @musttail error on non-tail binary expression, got: ${e2?.message ?? "none"}`,
  );
});

test("checker rejects @musttail when caller and callee signatures do not match", () => {
  const eArity = checkError(
    "function g(a: i64, b: i64): i64 { return a + b; }\nfunction f(a: i64): i64 { return @musttail g(a, 1); }\nfunction main(): void { f(1); }\n",
  );
  assert(
    eArity !== undefined && eArity.message.includes("does not match"),
    `expected signature mismatch error for arity, got: ${eArity?.message ?? "none"}`,
  );

  const eType = checkError(
    "function g(a: f64): i64 { return a as i64; }\nfunction f(a: i64): i64 { return @musttail g(a as f64); }\nfunction main(): void { f(1); }\n",
  );
  assert(
    eType !== undefined && eType.message.includes("does not match"),
    `expected signature mismatch error for param type, got: ${eType?.message ?? "none"}`,
  );
});

test("checker rejects @musttail when a local still needs to be dropped", () => {
  const eDrop = checkError(
    [
      "function step(n: i64): i64 {",
      "  if (n <= 0) return 0;",
      '  const msg = `step ${n}`;',
      "  if (msg.length === 0) return -1;",
      "  return @musttail step(n - 1);",
      "}",
      "function main(): void { step(1); }",
    ].join("\n"),
  );
  assert(
    eDrop !== undefined && eDrop.message.includes("still needs to be dropped"),
    `expected pending drop error, got: ${eDrop?.message ?? "none"}`,
  );
});

test("checker rejects @musttail when passing a reference to a local in the current frame", () => {
  const eBorrow = checkError(
    [
      "class Box { v: i64; constructor(v: i64) { this.v = v; } }",
      "function step(b: Mut<Box>): i64 {",
      "  let local = new Box(1);",
      "  return @musttail step(local);",
      "}",
      "function main(): void { let b = new Box(0); step(b); }",
    ].join("\n"),
  );
  assert(
    eBorrow !== undefined &&
      (eBorrow.message.includes("still needs to be dropped") ||
        eBorrow.message.includes("current frame")),
    `expected local borrow/drop error, got: ${eBorrow?.message ?? "none"}`,
  );
});

test("checker rejects @musttail inside try-finally", () => {
  const eFinally = checkError(
    [
      "function step(n: i64): i64 {",
      "  try {",
      "    if (n <= 0) return 0;",
      "    return @musttail step(n - 1);",
      "  } finally {",
      "    console.log(n);",
      "  }",
      "}",
      "function main(): void { step(1); }",
    ].join("\n"),
  );
  assert(
    eFinally !== undefined && eFinally.message.includes("try-finally"),
    `expected try-finally error, got: ${eFinally?.message ?? "none"}`,
  );
});

test("checker rejects invalid @jumpTable switch statements", () => {
  const eStr = checkError(
    [
      "function f(s: string): i64 {",
      "  @jumpTable switch (s) {",
      '    case "a": return 1;',
      '    case "b": return 2;',
      "    default: return 0;",
      "  }",
      "}",
      'function main(): void { f("a"); }',
    ].join("\n"),
  );
  assert(
    eStr !== undefined && eStr.message.includes("integer discriminant"),
    `expected integer discriminant error, got: ${eStr?.message ?? "none"}`,
  );

  const eNonConst = checkError(
    [
      "function f(x: i64, y: i64): i64 {",
      "  @jumpTable switch (x) {",
      "    case 0: return 1;",
      "    case y: return 2;",
      "    default: return 0;",
      "  }",
      "}",
      "function main(): void { f(0, 1); }",
    ].join("\n"),
  );
  assert(
    eNonConst !== undefined &&
      eNonConst.message.includes("compile-time integer literal"),
    `expected non-constant case error, got: ${eNonConst?.message ?? "none"}`,
  );

  const eSparse = checkError(
    [
      "function f(x: i64): i64 {",
      "  @jumpTable switch (x) {",
      "    case 0: return 1;",
      "    case 10000: return 2;",
      "    default: return 0;",
      "  }",
      "}",
      "function main(): void { f(0); }",
    ].join("\n"),
  );
  assert(
    eSparse !== undefined && eSparse.message.includes("too sparse"),
    `expected sparse jump table error, got: ${eSparse?.message ?? "none"}`,
  );
});

const HANDLER_VM_SRC = [
  "class Vm {",
  "  code: i64[];",
  "  pc: i64;",
  "  acc: i64;",
  "  constructor(code: i64[]) {",
  "    this.code = code;",
  "    this.pc = 0;",
  "    this.acc = 0;",
  "  }",
  "}",
  "",
  "class Dispatch {",
  "  ops: ((vm: Mut<Vm>, d: Ref<Dispatch>) => i64)[];",
  "  constructor(ops: ((vm: Mut<Vm>, d: Ref<Dispatch>) => i64)[]) {",
  "    this.ops = ops;",
  "  }",
  "}",
  "",
  "function opHalt(vm: Mut<Vm>, _d: Ref<Dispatch>): i64 {",
  "  return vm.acc;",
  "}",
  "",
  "function opAdd(vm: Mut<Vm>, d: Ref<Dispatch>): i64 {",
  "  vm.acc += 3;",
  "  vm.pc += 1;",
  "  const op = vm.code[vm.pc as usize]!;",
  "  return @musttail d.ops[op as usize]!(vm, d);",
  "}",
  "",
  "function opSub(vm: Mut<Vm>, d: Ref<Dispatch>): i64 {",
  "  vm.acc -= 1;",
  "  vm.pc += 1;",
  "  const op = vm.code[vm.pc as usize]!;",
  "  return @musttail d.ops[op as usize]!(vm, d);",
  "}",
  "",
  "function opInc(vm: Mut<Vm>, d: Ref<Dispatch>): i64 {",
  "  vm.acc += 1;",
  "  vm.pc += 1;",
  "  const op = vm.code[vm.pc as usize]!;",
  "  @musttail return d.ops[op as usize]!(vm, d);",
  "}",
  "",
  "function main(): void {",
  "  const d = new Dispatch([opHalt, opAdd, opSub, opInc]);",
  "  let prog: i64[] = [];",
  "  // 240,000 threaded handler-table dispatches: 80,000 * (3 - 1 + 1) = 240,000",
  "  for (let i: i64 = 0; i < 80000; i++) {",
  "    prog.push(1);",
  "    prog.push(2);",
  "    prog.push(3);",
  "  }",
  "  prog.push(0);",
  "  let vm = new Vm(prog);",
  "  const first = vm.code[0]!;",
  "  const res = d.ops[first as usize]!(vm, d);",
  "  console.log(res);",
  "}",
  "",
].join("\n");

test("LLVM IR emits musttail call for indirect handler-table dispatch", () => {
  const ir = emitIr(HANDLER_VM_SRC, true);
  assert(
    ir.includes("musttail call i64 %"),
    "expected indirect `musttail call i64 %...` in LLVM IR",
  );
  assert(
    ir.includes('musttail call i64 @"fsh.opAdd"'),
    "expected `musttail call` in closure wrapper for opAdd",
  );
});

test("LLVM IR emits switch instruction for @jumpTable integer switch", () => {
  const src = [
    "function dispatch(op: i64): i64 {",
    "  @jumpTable switch (op) {",
    "    case 0: return 10;",
    "    case 1: return 20;",
    "    case 2: return 30;",
    "    case 3: return 40;",
    "    case 4: return 50;",
    "    default: return -1;",
    "  }",
    "}",
    "function main(): void { console.log(dispatch(3)); }",
  ].join("\n");
  const ir = emitIr(src, true);
  assert(
    ir.includes("switch i64 "),
    "expected LLVM `switch i64` instruction for @jumpTable switch",
  );
});

test("arm64 native backend lowers indirect musttail to br x16 and dense switch to jump table", () => {
  const ir = [
    "define i64 @indirect_tail(ptr %fn, ptr %vm) {",
    "entry:",
    "  %r = musttail call i64 %fn(ptr %fn, ptr %vm)",
    "  ret i64 %r",
    "}",
    "define i64 @jt(i64 %x) {",
    "entry:",
    "  switch i64 %x, label %def [ i64 0, label %b0 i64 1, label %b1 i64 2, label %b2 i64 3, label %b3 ]",
    "b0:",
    "  ret i64 10",
    "b1:",
    "  ret i64 20",
    "b2:",
    "  ret i64 30",
    "b3:",
    "  ret i64 40",
    "def:",
    "  ret i64 -1",
    "}",
    "",
  ].join("\n");
  let read = new Ir(new TextEncoder().encode(ir));
  const lines = read.scan();
  let low = new Lowering(read);
  low.unit(lines.defines);
  // br x16 = 0xd61f0200
  assert(
    low.code.words.includes(0xd61f0200),
    "expected `br x16` for indirect musttail call",
  );
  // adr x10, #16 = 0x1000008a; ldrsw x11, [x10, x9, lsl #2] = 0xb8a9794b;
  // add x10, x10, x11 = 0x8b0b014a; br x10 = 0xd61f0140
  assert(
    low.code.words.includes(0x1000008a),
    "expected `adr x10, #16` for arm64 jump table",
  );
  assert(
    low.code.words.includes(0xb8a9794b),
    "expected `ldrsw x11, [x10, x9, lsl #2]` for arm64 jump table",
  );
  assert(
    low.code.words.includes(0x8b0b014a),
    "expected `add x10, x10, x11` for arm64 jump table",
  );
  assert(
    low.code.words.includes(0xd61f0140),
    "expected `br x10` for arm64 jump table",
  );
});

test("threaded handler-table VM runs 240,000 dispatches without stack overflow on LLVM and arm64", () => {
  const llvmOut = compileAndRunLlvm(HANDLER_VM_SRC, true);
  same(llvmOut.trim(), "240000", "LLVM release handler-table VM");
  const llvmDebugOut = compileAndRunLlvm(HANDLER_VM_SRC, false);
  same(llvmDebugOut.trim(), "240000", "LLVM debug handler-table VM");
  if (process.platform === "darwin" && process.arch === "arm64") {
    const arm64Out = compileAndRunArm64(HANDLER_VM_SRC);
    same(arm64Out.trim(), "240000", "arm64 native handler-table VM");
  }
});

test("@jumpTable switch interpreter runs 200,000 dispatches on LLVM and arm64", () => {
  const src = [
    "function run(code: Ref<i64[]>): i64 {",
    "  let pc: usize = 0;",
    "  let acc: i64 = 0;",
    "  while (true) {",
    "    const op = code[pc]!;",
    "    pc += 1;",
    "    @jumpTable switch (op) {",
    "      case -1: acc -= 2; break;",
    "      case 0: return acc;",
    "      case 1: acc += 5; break;",
    "      case 2: acc -= 1; break;",
    "      case 3: acc += 2; break;",
    "      default: acc += 100; break;",
    "    }",
    "  }",
    "  return acc;",
    "}",
    "function main(): void {",
    "  let prog: i64[] = [];",
    "  // 50,000 * (-2 + 5 - 1 + 2) = 200,000 across 200,000 dispatches",
    "  for (let i: i64 = 0; i < 50000; i++) {",
    "    prog.push(-1);",
    "    prog.push(1);",
    "    prog.push(2);",
    "    prog.push(3);",
    "  }",
    "  prog.push(99);",
    "  prog.push(0);",
    "  console.log(run(prog));",
    "}",
    "",
  ].join("\n");
  const llvmOut = compileAndRunLlvm(src, true);
  same(llvmOut.trim(), "200100", "LLVM release @jumpTable VM");
  if (process.platform === "darwin" && process.arch === "arm64") {
    const arm64Out = compileAndRunArm64(src);
    same(arm64Out.trim(), "200100", "arm64 native @jumpTable VM");
  }
});

test("checker rejects @musttail in throwing callers, method-vs-plain calls, and @tailcall ABI mismatches", () => {
  const eThrowingCaller = checkError(
    [
      "function g(n: i64): i64 { return n; }",
      "/** @throws {Error} */",
      "function f(n: i64): i64 {",
      "  if (n < 0) throw new Error(\"neg\");",
      "  return @musttail g(n);",
      "}",
      "function main(): void { try { f(1); } catch (_e) {} }",
    ].join("\n"),
  );
  assert(
    eThrowingCaller !== undefined && eThrowingCaller.message.includes("throws"),
    `expected throwing caller error, got: ${eThrowingCaller?.message ?? "none"}`,
  );

  const eMethodVsPlain = checkError(
    [
      "function plain(n: i64): i64 { return n; }",
      "class C {",
      "  v: i64;",
      "  constructor(v: i64) { this.v = v; }",
      "  step(n: i64): i64 { return @musttail plain(n); }",
      "}",
      "function main(): void { const c = new C(1); c.step(2); }",
    ].join("\n"),
  );
  assert(
    eMethodVsPlain !== undefined &&
      eMethodVsPlain.message.includes("method vs non-method"),
    `expected method vs non-method error, got: ${eMethodVsPlain?.message ?? "none"}`,
  );

  const eAbiMismatch = checkError(
    [
      "function plain(n: i64): i64 { return n; }",
      "@tailcall",
      "function caller(n: i64): i64 { return @musttail plain(n); }",
      "function main(): void { caller(1); }",
    ].join("\n"),
  );
  assert(
    eAbiMismatch !== undefined &&
      eAbiMismatch.message.includes("incompatible calling conventions"),
    `expected calling convention mismatch error, got: ${eAbiMismatch?.message ?? "none"}`,
  );
});

test("normal closure passing a local Ref<i64> is not rewritten to musttail", () => {
  const src = [
    "function readRef(r: Ref<i64>): i64 { return r; }",
    "function apply(f: (r: Ref<i64>) => i64, x: i64): i64 { return f(x); }",
    "function main(): void {",
    "  const out = apply((_r: Ref<i64>): i64 => {",
    "    const localVal: i64 = 12345;",
    "    return readRef(localVal);",
    "  }, 99);",
    "  console.log(out);",
    "}",
  ].join("\n");
  const ir = emitIr(src, true);
  assert(
    !ir.includes('musttail call i64 @"fsh.readRef"'),
    "normal closure passing local stack Ref<i64> must not emit musttail call",
  );
  const llvmOut = compileAndRunLlvm(src, true);
  same(llvmOut.trim(), "12345", "normal closure local Ref<i64> value");
});
