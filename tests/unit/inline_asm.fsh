// Unit tests for inline assembly (`asm(template, opts?)` and `asm<T>(template, opts)`):
// unsafe enforcement, compile-time validation, LLVM IR lowering, native arm64 backend refusal,
// and real execution on arm64 macOS (debug and release).
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { check } from "../../src/check.fsh";
import { codegenChecked } from "../../src/codegen.fsh";
import { newCompilation } from "../../src/compilation.fsh";
import { CompileError } from "../../src/diag.fsh";
import {
  escapeLlvmAsmString,
  validateAsmClobber,
  validateAsmConstraint,
  validateAsmTemplate,
} from "../../src/inlineasm.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { NATIVE } from "../../src/native.fsh";
import { parse } from "../../src/parser.fsh";
import { fishcPath } from "./support.fsh";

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
  try {
    let compilation = newCompilation(cachedSession());
    const program = parse(src, compilation.ids);
    const checked = check(compilation, program, false);
    const done = codegenChecked(checked, {
      src,
      file: "inline_asm_test.fsh",
      release,
      panic: "unwind",
      keep: false,
    });
    return done.ir.join("\n");
  } catch (e) {
    assert(false, `compile failed: ${e.message}`);
    return "";
  }
}

function compileAndRun(src: string, release: boolean): string {
  const ir = emitIr(src, release);
  let out = "";
  try {
    const dir = mkdtempSync(join(tmpdir(), "fish-asm-"));
    try {
      const llPath = join(dir, "prog.ll");
      const cPath = join(dir, "rt.c");
      const binPath = join(dir, "prog");
      writeFileSync(llPath, ir);
      writeFileSync(cPath, NATIVE);
      const optFlag = release ? "-O2" : "-O0";
      const ccArgs: string[] = release
        ? [
            optFlag,
            "-Wno-override-module",
            llPath,
            cPath,
            "-o",
            binPath,
            "-lm",
            "-lpthread",
          ]
        : [
            optFlag,
            "-DFSH_LOCK_ORDER",
            "-Wno-override-module",
            llPath,
            cPath,
            "-o",
            binPath,
            "-lm",
            "-lpthread",
          ];
      const cc = spawnSync("clang", ccArgs);
      assert(
        cc.status === 0,
        `clang failed:\n${new TextDecoder().decode(cc.stderr)}`,
      );
      const run = spawnSync(binPath, []);
      const errOut = new TextDecoder().decode(run.stderr);
      assert(
        run.status === 0,
        `program exited with ${run.status ?? -1}:\n${errOut}`,
      );
      assert(errOut === "", `unexpected stderr:\n${errOut}`);
      out = new TextDecoder().decode(run.stdout);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  } catch (e) {
    assert(false, `compile/run io error: ${e.message}`);
  }
  return out;
}

test("asm is rejected outside unsafe with E1001", () => {
  const err = checkError('function main() { asm("nop"); }');
  assert(err !== undefined, "expected error outside unsafe");
  assert(err!.code === "E1001", `expected E1001, got ${err!.code}: ${err!.message}`);
});

test("asm validates template, options, constraints, clobbers and operand bounds", () => {
  const nonLiteral = checkError(
    'function main() { const s = "nop"; unsafe { asm(s); } }',
  );
  assert(nonLiteral !== undefined && nonLiteral!.code === "E0504", "expected E0504 for non-literal template");

  const emptyBare = checkError('function main() { unsafe { asm(""); } }');
  assert(emptyBare !== undefined && emptyBare!.code === "E0504", "expected E0504 for empty bare template");

  const badOp = checkError(
    'function main() { const a: i64 = 1; const _x = unsafe { asm<i64>("add $0, $1, $2", { out: "=r", in: [["r", a]] }) }; }',
  );
  assert(
    badOp !== undefined && badOp!.code === "E0504" && badOp!.message.includes("$2"),
    `expected operand bounds error, got ${badOp !== undefined ? badOp!.code : "none"}: ${badOp !== undefined ? badOp!.message : ""}`,
  );

  const badOutConstraint = checkError(
    'function main() { const _x = unsafe { asm<u64>("mov $0, sp", { out: "r" }) }; }',
  );
  assert(
    badOutConstraint !== undefined && badOutConstraint!.code === "E0504",
    `expected E0504 for output constraint missing '=', got ${badOutConstraint !== undefined ? badOutConstraint!.code : "none"}`,
  );

  const plusOnDirect = checkError(
    'function main() { const _x = unsafe { asm<u64>("mov $0, sp", { out: "+r" }) }; }',
  );
  assert(
    plusOnDirect !== undefined && plusOnDirect!.code === "E0504",
    `expected E0504 for '+' on direct asm<T>, got ${plusOnDirect !== undefined ? plusOnDirect!.code : "none"}`,
  );

  const badInConstraint = checkError(
    'function main() { const a: i64 = 1; unsafe { asm("nop", { in: [["=r", a]] }); } }',
  );
  assert(
    badInConstraint !== undefined && badInConstraint!.code === "E0504",
    `expected E0504 for '=' on input constraint, got ${badInConstraint !== undefined ? badInConstraint!.code : "none"}`,
  );

  const badClobber = checkError(
    'function main() { unsafe { asm("nop", { clobbers: ["a,b"] }); } }',
  );
  assert(
    badClobber !== undefined && badClobber!.code === "E0504",
    `expected E0504 for invalid clobber, got ${badClobber !== undefined ? badClobber!.code : "none"}`,
  );

  const unknownOpt = checkError(
    'function main() { unsafe { asm("nop", { bogus: true }); } }',
  );
  assert(
    unknownOpt !== undefined && unknownOpt!.code === "E0504",
    `expected E0504 for unknown option, got ${unknownOpt !== undefined ? unknownOpt!.code : "none"}`,
  );

  const missingOut = checkError(
    'function main() { const _x = unsafe { asm<u64>("mov $0, sp", {}) }; }',
  );
  assert(
    missingOut !== undefined && missingOut!.code === "E0504",
    `expected E0504 for missing out on asm<T>, got ${missingOut !== undefined ? missingOut!.code : "none"}`,
  );
});

test("asm rejects non-scalar types and immutable output targets", () => {
  const strIn = checkError(
    'function main() { const s = "hi"; unsafe { asm("nop", { in: [["r", s]] }); } }',
  );
  assert(
    strIn !== undefined && strIn!.code === "E1006",
    `expected E1006 for string input, got ${strIn !== undefined ? strIn!.code : "none"}: ${strIn !== undefined ? strIn!.message : ""}`,
  );

  const arrRet = checkError(
    'function main() { const _x = unsafe { asm<i64[]>("nop", { out: "=r" }) }; }',
  );
  assert(
    arrRet !== undefined && arrRet!.code === "E1006",
    `expected E1006 for array return type, got ${arrRet !== undefined ? arrRet!.code : "none"}: ${arrRet !== undefined ? arrRet!.message : ""}`,
  );

  const constOut = checkError(
    'function main() { const x: u64 = 0; unsafe { asm("mov $0, sp", { out: [["=r", x]] }); } }',
  );
  assert(
    constOut !== undefined,
    "expected error when writing asm output to const binding",
  );
});

test("asm enforces definite initialization order when out appears before in", () => {
  const uninitRead = checkError(
    'function main() { let x: i64; unsafe { asm("mov $0, $1", { out: [["=r", x]], in: [["r", x]] }); } }',
  );
  assert(
    uninitRead !== undefined,
    "expected use-before-assignment error when uninitialized x is read in 'in' after 'out'",
  );

  const initByOut = checkError(
    'function main() { let x: i64; unsafe { asm("mov $0, #42", { out: [["=r", x]] }); const _y = x; } }',
  );
  assert(
    initByOut === undefined,
    `expected output target to initialize x, got error: ${initByOut !== undefined ? initByOut!.message : ""}`,
  );
});

test("asm identifier remains contextual and does not break local bindings named asm", () => {
  const err = checkError(
    'function main() { const asm = 41; const _y = asm + 1; }',
  );
  assert(
    err === undefined,
    `unexpected error for local named asm: ${err !== undefined ? err!.message : ""}`,
  );
});

test("asm emits valid LLVM inline assembly IR for spin hints, sp, counters, multi-output and clobbers", () => {
  const src = [
    "function spin(): void {",
    '  unsafe { asm("yield"); }',
    "}",
    "function barrier(): void {",
    '  unsafe { asm("", { clobbers: ["memory"] }); }',
    "}",
    "function readSp(): u64 {",
    '  return unsafe { asm<u64>("mov $0, sp", { out: "=r" }) };',
    "}",
    "function readCounter(): u64 {",
    '  return unsafe { asm<u64>("mrs $0, cntvct_el0", { out: "=r", clobbers: ["cc"] }) };',
    "}",
    "function pureAdd(a: i64, b: i64): i64 {",
    "  return unsafe {",
    '    asm<i64>("add $0, $1, $2", { out: "=r", in: [["r", a], ["r", b]], volatile: false })',
    "  };",
    "}",
    "function addInPlace(x: Mut<i64>, delta: i64): void {",
    "  unsafe {",
    '    asm("add $0, $0, $1", { out: [["+r", x]], in: [["r", delta]] });',
    "  }",
    "}",
    "function twoOut(a: i64, b: i64): i64 {",
    "  let s: i64 = 0;",
    "  let d: i64 = 0;",
    "  unsafe {",
    '    asm("add $0, $2, $3\\nsub $1, $2, $3", {',
    '      out: [["=&r", s], ["=r", d]],',
    '      in: [["r", a], ["r", b]],',
    "    });",
    "  }",
    "  return s + d;",
    "}",
    "function main() {",
    "  spin();",
    "  barrier();",
    "  let v: i64 = 10;",
    "  addInPlace(v, 5);",
    "  console.log(readSp(), readCounter(), pureAdd(1, 2), v, twoOut(9, 4));",
    "}",
  ].join("\n");

  const ir = emitIr(src, true);
  assert(
    ir.includes('call void asm sideeffect "yield", ""()'),
    `expected yield inline asm in IR:\n${ir}`,
  );
  assert(
    ir.includes('call void asm sideeffect "", "~{memory}"()'),
    `expected memory barrier inline asm in IR:\n${ir}`,
  );
  assert(
    ir.includes('= call i64 asm sideeffect "mov $0, sp", "=r"()'),
    `expected sp inline asm in IR:\n${ir}`,
  );
  assert(
    ir.includes('= call i64 asm sideeffect "mrs $0, cntvct_el0", "=r,~{cc}"()'),
    `expected cntvct_el0 inline asm in IR:\n${ir}`,
  );
  assert(
    ir.includes('= call i64 asm "add $0, $1, $2", "=r,r,r"(i64'),
    `expected pure (non-sideeffect) add inline asm in IR:\n${ir}`,
  );
  assert(
    ir.includes('= call i64 asm sideeffect "add $0, $0, $1", "=r,r,0"(i64'),
    `expected tied +r inline asm in IR:\n${ir}`,
  );
  assert(
    ir.includes(
      '= call { i64, i64 } asm sideeffect "add $0, $2, $3\\0Asub $1, $2, $3", "=&r,=r,r,r"(i64',
    ),
    `expected multi-output inline asm in IR:\n${ir}`,
  );
  assert(
    ir.includes("extractvalue { i64, i64 }"),
    `expected extractvalue for multi-output inline asm in IR:\n${ir}`,
  );
});

test("inlineasm helpers validate constraints, clobbers, templates and LLVM escaping", () => {
  assert(validateAsmConstraint("=r", "retOut") === undefined, "=r valid");
  assert(validateAsmConstraint("=&{x0}", "out") === undefined, "=&{x0} valid");
  assert(validateAsmConstraint("+r", "out") === undefined, "+r valid");
  assert(validateAsmConstraint("r", "in") === undefined, "r valid");
  assert(validateAsmConstraint("0", "in") === undefined, "tied 0 valid");
  assert(validateAsmConstraint("", "in") !== undefined, "empty invalid");
  assert(validateAsmConstraint("=r,r", "out") !== undefined, "comma invalid");
  assert(validateAsmClobber("memory"), "memory clobber valid");
  assert(validateAsmClobber("cc"), "cc clobber valid");
  assert(!validateAsmClobber("{x0}"), "braces in clobber invalid");
  assert(validateAsmTemplate("add $0, $1, $$42", 2) === undefined, "$$42 escaped");
  assert(validateAsmTemplate("add ${0:w}, $1", 2) === undefined, "${0:w} valid");
  assert(validateAsmTemplate("add $0, $2", 2) === "2", "$2 out of bounds");
  assert(
    validateAsmTemplate("add $0, $9999999999999999999999999", 2) ===
      "9999999999999999999999999",
    "huge operand index rejected without overflow",
  );
  assert(escapeLlvmAsmString('a\nb\tc"d\\e') === "a\\0Ab\\09c\\22d\\5Ce", "escaping");
});

test("native arm64 backend cleanly refuses inline assembly IR so dev builds fall back to clang", () => {
  const ir = emitIr(
    'function main() { unsafe { asm("yield"); } }',
    false,
  );
  try {
    const dir = mkdtempSync(join(tmpdir(), "fish-asm-native-"));
    try {
      const run = spawnSync(
        fishcPath(),
        ["native-object", "-o", join(dir, "unit.o")],
        { input: ir },
      );
      assert(
        run.status === 3,
        `expected native-object to refuse inline assembly with exit 3, got ${run.status ?? -1}: ${new TextDecoder().decode(run.stderr)}`,
      );
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  } catch (e) {
    assert(false, `native-object io error: ${e.message}`);
  }
});

test("arm64 inline assembly executes with real runtime values in debug and release builds", () => {
  if (process.arch !== "arm64") return;
  const src = [
    "function readSp(): u64 {",
    '  return unsafe { asm<u64>("mov $0, sp", { out: "=r" }) };',
    "}",
    "function readCycles(): u64 {",
    '  return unsafe { asm<u64>("mrs $0, cntvct_el0", { out: "=r" }) };',
    "}",
    "function addAsm(a: i64, b: i64): i64 {",
    "  return unsafe {",
    '    asm<i64>("add $0, $1, $2", {',
    '      out: "=r",',
    '      in: [["r", a], ["r", b]],',
    "      volatile: false,",
    "    })",
    "  };",
    "}",
    "function addMut(x: Mut<i64>, delta: i64): void {",
    "  unsafe {",
    '    asm("add $0, $0, $1", { out: [["+r", x]], in: [["r", delta]] });',
    "  }",
    "}",
    "function main() {",
    '  unsafe { asm("yield"); }',
    '  unsafe { asm("", { clobbers: ["memory"] }); }',
    "  const sp = readSp();",
    "  assert(sp !== 0 && (sp % 16) === 0, `unexpected sp: ${sp}`);",
    "  const t0 = readCycles();",
    '  unsafe { asm("yield"); }',
    "  const t1 = readCycles();",
    "  assert(t0 > 0 && t1 >= t0, `unexpected cycle counter: ${t0} -> ${t1}`);",
    "  const sum = addAsm(19, 23);",
    "  let acc: i64 = 100;",
    "  addMut(acc, 23);",
    "  let s: i64 = 0;",
    "  let d: i64 = 0;",
    "  unsafe {",
    '    asm("add $0, $2, $3\\nsub $1, $2, $3", {',
    '      out: [["=&r", s], ["=r", d]],',
    '      in: [["r", 50], ["r", 8]],',
    "    });",
    "  }",
    "  const val: u64 = 0x123456789abcdef0;",
    "  const loaded = unsafe {",
    '    asm<u64>("ldr $0, [$1]", { out: "=r", in: [["r", ptrOf(val)]] })',
    "  };",
    "  let flag = false;",
    "  unsafe {",
    '    asm("mov $0, $1", { out: [["=r", flag]], in: [["r", true]] });',
    "  }",
    "  console.log(sum, acc, s, d, loaded === val, flag);",
    "}",
  ].join("\n");

  const debugOut = compileAndRun(src, false);
  assert(
    debugOut === "42 123 58 42 true true\n",
    `unexpected debug output: ${JSON.stringify(debugOut)}`,
  );
  const releaseOut = compileAndRun(src, true);
  assert(
    releaseOut === "42 123 58 42 true true\n",
    `unexpected release output: ${JSON.stringify(releaseOut)}`,
  );
});
