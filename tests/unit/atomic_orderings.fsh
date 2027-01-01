// Unit tests for explicit atomic memory orderings on Atomic<T>, raw pointer atomics
// inside unsafe, and atomicFence: typechecking, ordering validation, unsafe enforcement,
// LLVM IR emission, and native execution.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { check } from "../../src/check.fsh";
import { codegenChecked } from "../../src/codegen.fsh";
import { newCompilation } from "../../src/compilation.fsh";
import { CompileError } from "../../src/diag.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { NATIVE } from "../../src/native.fsh";
import { parse } from "../../src/parser.fsh";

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
      file: "atomic_orderings_test.fsh",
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
    const dir = mkdtempSync(join(tmpdir(), "fish-atomic-"));
    try {
      const llPath = join(dir, "prog.ll");
      const cPath = join(dir, "rt.c");
      const binPath = join(dir, "prog");
      writeFileSync(llPath, ir);
      writeFileSync(cPath, NATIVE);
      const ccArgs: string[] = [
        release ? "-O2" : "-O0",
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

test("Atomic<T> emits explicit LLVM orderings and preserves seq_cst defaults", () => {
  const src = [
    "function main() {",
    "  const a = new Atomic<i64>(10);",
    "  const r0 = a.load();",
    '  const r1 = a.load("relaxed");',
    '  const r2 = a.load("acquire");',
    '  const r3 = a.load("seq_cst");',
    "  a.store(1);",
    '  a.store(2, "relaxed");',
    '  a.store(3, "release");',
    '  a.store(4, "seq_cst");',
    '  const x1 = a.exchange(5, "acq_rel");',
    '  const x2 = a.add(1, "relaxed");',
    '  const x3 = a.sub(1, "release");',
    '  const x4 = a.and(7, "acquire");',
    '  const x5 = a.or(8, "acq_rel");',
    '  const x6 = a.xor(3, "seq_cst");',
    "  const c0 = a.compareExchange(0, 1);",
    '  const c1 = a.compareExchange(1, 2, "acq_rel");',
    '  const c2 = a.compareExchange(2, 3, "release");',
    '  const c3 = a.compareExchange(3, 4, "acq_rel", "relaxed");',
    "  console.log(r0 + r1 + r2 + r3 + x1 + x2 + x3 + x4 + x5 + x6 + c0 + c1 + c2 + c3);",
    "}",
  ].join("\n");

  const ir = emitIr(src, false);
  assert(
    ir.includes("load atomic i64, ptr") && ir.includes("seq_cst, align 8"),
    `expected default seq_cst load in IR:\n${ir}`,
  );
  assert(
    ir.includes("monotonic, align 8"),
    `expected monotonic ordering for relaxed in IR:\n${ir}`,
  );
  assert(
    ir.includes("acquire, align 8"),
    `expected acquire ordering in IR:\n${ir}`,
  );
  assert(
    ir.includes("release, align 8"),
    `expected release ordering in IR:\n${ir}`,
  );
  assert(
    ir.includes("atomicrmw xchg ptr") && ir.includes("acq_rel, align 8"),
    `expected atomicrmw xchg acq_rel in IR:\n${ir}`,
  );
  assert(
    ir.includes("atomicrmw add ptr") && ir.includes("monotonic, align 8"),
    `expected atomicrmw add monotonic in IR:\n${ir}`,
  );
  assert(
    ir.includes("atomicrmw sub ptr") && ir.includes("release, align 8"),
    `expected atomicrmw sub release in IR:\n${ir}`,
  );
  assert(
    ir.includes("atomicrmw and ptr") && ir.includes("acquire, align 8"),
    `expected atomicrmw and acquire in IR:\n${ir}`,
  );
  assert(
    ir.includes("atomicrmw or ptr") && ir.includes("acq_rel, align 8"),
    `expected atomicrmw or acq_rel in IR:\n${ir}`,
  );
  assert(
    ir.includes("atomicrmw xor ptr") && ir.includes("seq_cst, align 8"),
    `expected atomicrmw xor seq_cst in IR:\n${ir}`,
  );
  assert(
    ir.includes("cmpxchg ptr") && ir.includes("seq_cst seq_cst, align 8"),
    `expected default cmpxchg seq_cst seq_cst in IR:\n${ir}`,
  );
  assert(
    ir.includes("acq_rel acquire, align 8"),
    `expected cmpxchg acq_rel acquire default failure in IR:\n${ir}`,
  );
  assert(
    ir.includes("release monotonic, align 8"),
    `expected cmpxchg release monotonic default failure in IR:\n${ir}`,
  );
  assert(
    ir.includes("acq_rel monotonic, align 8"),
    `expected cmpxchg acq_rel monotonic explicit failure in IR:\n${ir}`,
  );
});

test("raw pointer atomics on @c fields and fences emit exact LLVM IR", () => {
  const src = [
    "@c",
    "class SyncState {",
    "  count: i32 = 0;",
    "  flag: boolean = false;",
    "  head: MutPtr<i64> = nullPtr<i64>();",
    "}",
    "function main() {",
    "  let s = new SyncState();",
    "  let v: i64 = 99;",
    "  const vp = mutPtrOf(v);",
    "  atomicFence();",
    '  atomicFence("acquire");',
    '  atomicFence("release");',
    '  atomicFence("acq_rel");',
    '  atomicFence("seq_cst");',
    "  unsafe {",
    "    const cp = mutPtrOf(s.count);",
    "    const cr = ptrOf(s.count);",
    '    atomicStore(cp, 10, "release");',
    '    const a = atomicLoad(cr, "acquire");',
    '    const b = atomicFetchAdd(cp, 5, "acq_rel");',
    '    const c = atomicFetchSub(cp, 2, "relaxed");',
    '    const d = atomicFetchAnd(cp, 15, "acquire");',
    '    const e = atomicFetchOr(cp, 16, "release");',
    '    const f = atomicFetchXor(cp, 1, "seq_cst");',
    '    const g = atomicSwap(cp, 42, "acq_rel");',
    '    const h = atomicExchange(cp, 50, "relaxed");',
    '    const k = atomicCompareExchange(cp, 50, 60, "acq_rel", "relaxed");',
    "    const fp = mutPtrOf(s.flag);",
    '    atomicStore(fp, true, "release");',
    '    const fl = atomicLoad(fp, "acquire");',
    "    const hp = mutPtrOf(s.head);",
    '    atomicStore(hp, vp, "release");',
    '    const p1 = atomicLoad(hp, "acquire");',
    '    const p2 = atomicSwap(hp, nullPtr<i64>(), "acq_rel");',
    '    const p3 = atomicCompareExchange(hp, nullPtr<i64>(), vp, "seq_cst", "acquire");',
    "    console.log(a, b, c, d, e, f, g, h, k, fl, p1 === vp, p2 === vp, p3 === nullPtr<i64>());",
    "  }",
    "}",
  ].join("\n");

  const ir = emitIr(src, false);
  assert(ir.includes("fence seq_cst"), `expected fence seq_cst:\n${ir}`);
  assert(ir.includes("fence acquire"), `expected fence acquire:\n${ir}`);
  assert(ir.includes("fence release"), `expected fence release:\n${ir}`);
  assert(ir.includes("fence acq_rel"), `expected fence acq_rel:\n${ir}`);
  assert(
    ir.includes("store atomic i32 10, ptr") && ir.includes("release, align 4"),
    `expected i32 atomicStore release:\n${ir}`,
  );
  assert(
    ir.includes("load atomic i32, ptr") && ir.includes("acquire, align 4"),
    `expected i32 atomicLoad acquire:\n${ir}`,
  );
  assert(
    ir.includes("atomicrmw add ptr") && ir.includes("i32 5 acq_rel, align 4"),
    `expected atomicFetchAdd:\n${ir}`,
  );
  assert(
    ir.includes("atomicrmw sub ptr") && ir.includes("i32 2 monotonic, align 4"),
    `expected atomicFetchSub:\n${ir}`,
  );
  assert(
    ir.includes("atomicrmw xchg ptr") && ir.includes("i32 42 acq_rel, align 4"),
    `expected atomicSwap:\n${ir}`,
  );
  assert(
    ir.includes("cmpxchg ptr") &&
      ir.includes("i32 50, i32 60 acq_rel monotonic, align 4"),
    `expected atomicCompareExchange:\n${ir}`,
  );
  assert(
    ir.includes("load atomic i8, ptr") && ir.includes("acquire, align 1"),
    `expected boolean atomicLoad as i8 align 1:\n${ir}`,
  );
  assert(
    ir.includes("load atomic ptr, ptr") && ir.includes("acquire, align 8"),
    `expected pointer atomicLoad:\n${ir}`,
  );
  assert(
    ir.includes("atomicrmw xchg ptr") &&
      ir.includes("ptr null acq_rel, align 8"),
    `expected pointer atomicSwap:\n${ir}`,
  );
  assert(
    ir.includes("cmpxchg ptr") && ir.includes("seq_cst acquire, align 8"),
    `expected pointer atomicCompareExchange:\n${ir}`,
  );

  const expected = "10 10 15 13 13 29 28 42 50 true true true true\n";
  assert(compileAndRun(src, false) === expected, "debug run mismatch");
  assert(compileAndRun(src, true) === expected, "release run mismatch");
});

test("invalid memory orderings are refused at compile time", () => {
  const cases: [string, string][] = [
    [
      'function main() { const a = new Atomic<i32>(0); a.load("release"); }',
      "load('release')",
    ],
    [
      'function main() { const a = new Atomic<i32>(0); a.load("acq_rel"); }',
      "load('acq_rel')",
    ],
    [
      'function main() { const a = new Atomic<i32>(0); a.store(1, "acquire"); }',
      "store('acquire')",
    ],
    [
      'function main() { const a = new Atomic<i32>(0); a.store(1, "acq_rel"); }',
      "store('acq_rel')",
    ],
    ['function main() { atomicFence("relaxed"); }', "atomicFence('relaxed')"],
    [
      'function main() { const a = new Atomic<i32>(0); a.compareExchange(0, 1, "release", "acquire"); }',
      "failure stronger than release",
    ],
    [
      'function main() { const a = new Atomic<i32>(0); a.compareExchange(0, 1, "acquire", "seq_cst"); }',
      "failure stronger than acquire",
    ],
    [
      'function main() { const a = new Atomic<i32>(0); a.compareExchange(0, 1, "seq_cst", "release"); }',
      "failure cannot be release",
    ],
    [
      'function main() { const a = new Atomic<i32>(0); a.compareExchange(0, 1, "seq_cst", "acq_rel"); }',
      "failure cannot be acq_rel",
    ],
    [
      'function main() { const a = new Atomic<i32>(0); const o = "acquire"; a.load(o); }',
      "non-literal ordering on Atomic.load",
    ],
    [
      'function main() { const o = "seq_cst"; atomicFence(o); }',
      "non-literal ordering on atomicFence",
    ],
    [
      'function main() { const a = new Atomic<i32>(0); a.load("invalid"); }',
      "unknown ordering name",
    ],
    [
      'function main() { let x: i32 = 0; unsafe { atomicLoad(ptrOf(x), "release"); } }',
      "atomicLoad('release')",
    ],
    [
      'function main() { let x: i32 = 0; unsafe { atomicStore(mutPtrOf(x), 1, "acquire"); } }',
      "atomicStore('acquire')",
    ],
    [
      'function main() { let x: i32 = 0; unsafe { atomicCompareExchange(mutPtrOf(x), 0, 1, "relaxed", "acquire"); } }',
      "atomicCompareExchange failure stronger than relaxed",
    ],
  ];
  for (const c of cases) {
    const err = checkError(c[0]!);
    assert(err !== undefined, `expected compile error for ${c[1]!}`);
  }
});

test("raw pointer atomics require unsafe, mutable pointers for writes, and valid target types", () => {
  const cases: [string, string][] = [
    [
      "function main() { let x: i32 = 0; atomicLoad(ptrOf(x)); }",
      "atomicLoad outside unsafe",
    ],
    [
      "function main() { let x: i32 = 0; atomicStore(mutPtrOf(x), 1); }",
      "atomicStore outside unsafe",
    ],
    [
      "function main() { let x: i32 = 0; atomicSwap(mutPtrOf(x), 1); }",
      "atomicSwap outside unsafe",
    ],
    [
      "function main() { let x: i32 = 0; atomicCompareExchange(mutPtrOf(x), 0, 1); }",
      "atomicCompareExchange outside unsafe",
    ],
    [
      "function main() { let x: i32 = 0; atomicFetchAdd(mutPtrOf(x), 1); }",
      "atomicFetchAdd outside unsafe",
    ],
    [
      "function main() { let x: i32 = 0; unsafe { atomicStore(ptrOf(x), 1); } }",
      "atomicStore on immutable Ptr",
    ],
    [
      "function main() { let x: i32 = 0; unsafe { atomicSwap(ptrOf(x), 1); } }",
      "atomicSwap on immutable Ptr",
    ],
    [
      "function main() { let x: i32 = 0; unsafe { atomicFetchAdd(ptrOf(x), 1); } }",
      "atomicFetchAdd on immutable Ptr",
    ],
    [
      "function main() { let x: f64 = 1.0; unsafe { atomicLoad(ptrOf(x)); } }",
      "atomicLoad on float",
    ],
    [
      "function main() { let x: i128 = 0; unsafe { atomicLoad(ptrOf(x)); } }",
      "atomicLoad on i128",
    ],
    [
      "function main() { let x: i64 = 0; const p = mutPtrOf(x); let q = mutPtrOf(p); unsafe { atomicFetchAdd(q, p); } }",
      "atomicFetchAdd on pointer",
    ],
  ];
  for (const c of cases) {
    const err = checkError(c[0]!);
    assert(err !== undefined, `expected compile error for ${c[1]!}`);
  }
});
