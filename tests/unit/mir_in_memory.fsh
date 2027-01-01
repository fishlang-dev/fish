// In-memory MIR: verifies that MirUnit records match irread of emitted LLVM IR, that LLVM IR
// printed from MIR is byte-identical, that native Mach-O objects lowered directly from in-memory
// MIR are byte-identical to objects parsed from IR text, and that programmatic MirBuilder units
// print valid LLVM IR and lower to executable arm64 Mach-O objects.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import {
  B_ADD,
  B_MUL,
  type Func,
  Ir,
  P_SGT,
  T_I64,
} from "../../src/irread.fsh";
import { objectOf } from "../../src/macho.fsh";
import {
  buildMirUnit,
  MirBuilder,
  objectOfMirUnit,
  printMir,
  tryObjectOfMirUnit,
} from "../../src/mir.fsh";
import { fishc, removed, same, scratch, text } from "./support.fsh";

function sameBytes(a: Ref<u8[]>, b: Ref<u8[]>, what: string): void {
  assert(
    a.length === b.length,
    `${what}: length mismatch (${a.length} vs ${b.length})`,
  );
  for (let i: usize = 0; i < a.length; i++) {
    if (a[i]! !== b[i]!) {
      assert(
        false,
        `${what}: first byte mismatch at offset ${i} (${a[i]!} vs ${b[i]!})`,
      );
    }
  }
}

const SAMPLE_FISH = `class Pair {
  x: i64;
  y: i64;
  constructor(x: i64, y: i64) {
    this.x = x;
    this.y = y;
  }
  score(): i64 {
    return this.x * 3 + this.y;
  }
}

function fib(n: i64): i64 {
  let a: i64 = 0;
  let b: i64 = 1;
  for (let i: i64 = 0; i < n; i++) {
    const next = a + b;
    a = b;
    b = next;
  }
  return a;
}

function main() {
  const p = new Pair(fib(10), 7);
  console.log(p.score());
}
`;

test("compiled Fish program MIR matches irread and yields byte-identical IR and Mach-O object", () => {
  const dir = scratch("fish-mir-");
  const file = join(dir, "sample.fsh");
  let irText = "";
  try {
    try {
      writeFileSync(file, SAMPLE_FISH);
    } catch (e) {
      assert(false, `can't write ${file}: ${e.message}`);
    }
    const emitted = fishc(dir, ["build", file, "--emit-llvm"]);
    assert(emitted.code === 0, `emit-llvm failed: ${emitted.err}`);
    irText = emitted.out;
  } finally {
    removed(dir);
  }
  assert(irText.includes("define "), "expected LLVM IR definitions");

  const mir = buildMirUnit(irText);
  assert(mir.supported, `expected supported MIR, got refusal: ${mir.refusal}`);
  assert(
    mir.ir.src.length === 0,
    "MirUnit should clear raw IR bytes once records are built",
  );

  // Lossless LLVM IR projection is byte-for-byte identical.
  same(printMir(mir), irText, "printed LLVM IR matches emitted IR");

  // Records match a fresh irread scan/parse of the emitted IR text.
  const bytes = new TextEncoder().encode(irText);
  let parsed = new Ir(bytes.clone());
  const lines = parsed.scan();
  same(
    `${mir.funcs.length}`,
    `${lines.defines.length}`,
    "function count matches irread",
  );
  same(
    `${mir.globals.length}`,
    `${lines.globals.length}`,
    "global count matches irread",
  );
  for (let i: usize = 0; i < lines.defines.length; i++) {
    parsed.func(lines.defines[i]!);
    const mf: Ref<Func> = mir.funcs[i]!;
    same(
      `${mf.iop.length}`,
      `${parsed.f.iop.length}`,
      `func ${i} instruction count`,
    );
    same(
      `${mf.ok.length}`,
      `${parsed.f.ok.length}`,
      `func ${i} operand count`,
    );
    same(
      `${mf.bfirst.length}`,
      `${parsed.f.bfirst.length}`,
      `func ${i} block count`,
    );
    same(
      `${mf.params.length}`,
      `${parsed.f.params.length}`,
      `func ${i} param count`,
    );
  }

  // Native Mach-O object from in-memory MIR is byte-identical to parsing IR text.
  const mirObj = objectOfMirUnit(mir);
  const textObj = objectOf(bytes);
  assert(mirObj.length > 0, "expected non-empty Mach-O object");
  sameBytes(mirObj, textObj, "Mach-O object from MIR vs irread");
});

test("complex IR with globals, TLS, landingpad, switch, phi, and structs produces byte-identical Mach-O", () => {
  const irText = [
    "@.str = private unnamed_addr constant [6 x i8] c\"hello\\00\"",
    "@g_val = global i64 42, align 8",
    "@g_ptr = constant { ptr, i64 } { ptr @.str, i64 5 }, align 8",
    "@g_tls = thread_local global i64 9, align 8",
    "declare i32 @__gcc_personality_v0(...)",
    "declare void @may_throw()",
    "define i64 @compute(i64 %x) personality ptr @__gcc_personality_v0 {",
    "entry:",
    "  %slot = alloca { i64, i64 }",
    "  %p0 = getelementptr inbounds { i64, i64 }, ptr %slot, i32 0, i32 0",
    "  store i64 %x, ptr %p0",
    "  %t = load i64, ptr @g_tls",
    "  %sum = add i64 %x, %t",
    "  switch i64 %x, label %def [",
    "    i64 0, label %z",
    "    i64 1, label %o",
    "  ]",
    "z:",
    "  br label %join",
    "o:",
    "  invoke void @may_throw() to label %join unwind label %pad",
    "def:",
    "  br label %join",
    "join:",
    "  %v = phi i64 [ 10, %z ], [ %sum, %o ], [ %x, %def ]",
    "  %g = load i64, ptr @g_val",
    "  %out = add i64 %v, %g",
    "  ret i64 %out",
    "pad:",
    "  %lp = landingpad { ptr, i32 } cleanup",
    "  resume { ptr, i32 } %lp",
    "}",
    "",
  ].join("\n");

  const mir = buildMirUnit(irText);
  assert(mir.supported, `unexpected refusal: ${mir.refusal}`);
  same(printMir(mir), irText, "printed IR text");
  const mirObj = objectOfMirUnit(mir);
  const textObj = objectOf(new TextEncoder().encode(irText));
  sameBytes(mirObj, textObj, "complex unit Mach-O object");
});

test("unsupported inline asm is softly refused for native while preserving exact IR text for clang", () => {
  const irText = [
    "define void @has_asm() {",
    "entry:",
    "  call void asm sideeffect \"nop\", \"\"()",
    "  ret void",
    "}",
    "",
  ].join("\n");

  const mir = buildMirUnit(irText);
  assert(!mir.supported, "inline asm unit should be marked unsupported");
  assert(
    mir.refusal.includes("inline assembly"),
    `expected inline assembly refusal, got: ${mir.refusal}`,
  );
  same(printMir(mir), irText, "clang still receives byte-identical IR text");
  const res = tryObjectOfMirUnit(mir);
  assert(!res.ok, "tryObjectOfMirUnit should fail cleanly without exiting");
  assert(
    res.refusal.includes("inline assembly"),
    `expected refusal message, got: ${res.refusal}`,
  );
});

test("MirBuilder builds MIR in memory, prints valid LLVM IR, and lowers to executable arm64 Mach-O", () => {
  let b = new MirBuilder();
  const addMul = b.symbol("mir_add_mul", true, false, false, false, false);
  b.beginFunc(addMul, T_I64);
  const pa = b.addParam(T_I64);
  const pb = b.addParam(T_I64);
  const entry = b.addBlock();
  b.beginBlock(entry);
  const s = b.binaryLocal(B_ADD, T_I64, pa, pb);
  const m = b.binaryLocalInt(B_MUL, T_I64, s, 3);
  b.retLocal(T_I64, m);
  b.endFunc();

  const clampPos = b.symbol("mir_clamp_pos", true, false, false, false, false);
  b.beginFunc(clampPos, T_I64);
  const px = b.addParam(T_I64);
  const cEntry = b.addBlock();
  const cPos = b.addBlock();
  const cNeg = b.addBlock();
  b.beginBlock(cEntry);
  const gt = b.icmpLocalInt(P_SGT, T_I64, px, 0);
  b.condBr(gt, cPos, cNeg);
  b.beginBlock(cPos);
  b.retLocal(T_I64, px);
  b.beginBlock(cNeg);
  b.retInt(T_I64, 0);
  b.endFunc();

  const unit = b.finish();
  const printed = printMir(unit);
  assert(printed.includes("define i64 @mir_add_mul("), "printed mir_add_mul");
  assert(
    printed.includes("define i64 @mir_clamp_pos("),
    "printed mir_clamp_pos",
  );

  // Lowering directly from MirBuilder's in-memory records matches lowering its printed IR text.
  const directObj = objectOfMirUnit(unit);
  const reparsedObj = objectOf(new TextEncoder().encode(printed));
  sameBytes(directObj, reparsedObj, "MirBuilder Mach-O vs printed IR Mach-O");

  // On arm64 macOS, link and execute the Mach-O object built directly from MirBuilder.
  if (process.platform === "darwin" && process.arch === "arm64") {
    const dir = scratch("fish-mir-exec-");
    const objPath = join(dir, "mir.o");
    const cPath = join(dir, "driver.c");
    const exePath = join(dir, "driver");
    try {
      try {
        writeFileSync(objPath, directObj);
        writeFileSync(
          cPath,
          [
            "#include <stdint.h>",
            "#include <stdio.h>",
            "extern int64_t mir_add_mul(int64_t, int64_t);",
            "extern int64_t mir_clamp_pos(int64_t);",
            "int main(void) {",
            "  printf(\"%lld %lld %lld\\n\", (long long)mir_add_mul(4, 5), (long long)mir_clamp_pos(12), (long long)mir_clamp_pos(-7));",
            "  return 0;",
            "}",
            "",
          ].join("\n"),
        );
      } catch (e) {
        assert(false, `can't write driver files: ${e.message}`);
      }
      const link = spawnSync("clang", [cPath, objPath, "-o", exePath]);
      assert(link.status === 0, `clang link failed: ${text(link.stderr)}`);
      const run = spawnSync(exePath, []);
      assert(run.status === 0, `driver exited with ${run.status ?? -1}`);
      same(text(run.stdout), "27 12 0\n", "executed MirBuilder Mach-O output");
    } finally {
      removed(dir);
    }
  }
});

test("irread refusals unwind cleanly via NativeRefusal without crashing or exiting", () => {
  const cases: [string, string, string][] = [
    [
      "undefined named type",
      ["define void @f(%undef_ty %x) {", "entry:", "  ret void", "}", ""].join(
        "\n",
      ),
      "a named type with no definition",
    ],
    [
      "unknown instruction",
      [
        "define i64 @f(ptr %p) {",
        "entry:",
        "  %v = va_arg ptr %p, i64",
        "  ret i64 %v",
        "}",
        "",
      ].join("\n"),
      "an instruction the native backend doesn't read",
    ],
    [
      "byval parameter attribute",
      [
        "define void @f(ptr byval(i64) %p) {",
        "entry:",
        "  ret void",
        "}",
        "",
      ].join("\n"),
      "an attribute the native backend doesn't read",
    ],
  ];
  for (const [label, irText, expected] of cases) {
    const mir = buildMirUnit(irText);
    assert(!mir.supported, `${label}: expected unsupported MIR`);
    assert(
      mir.refusal.includes(expected),
      `${label}: expected '${expected}' in '${mir.refusal}'`,
    );
    same(printMir(mir), irText, `${label}: preserves exact IR text for clang`);
    const res = tryObjectOfMirUnit(mir);
    assert(!res.ok, `${label}: tryObjectOfMirUnit should fail cleanly`);
    assert(
      res.refusal.includes(expected),
      `${label}: expected '${expected}' in '${res.refusal}'`,
    );
  }
});

test("arm64 and macho lowering refusals unwind cleanly via NativeRefusal without exiting", () => {
  const cases: [string, string, string][] = [
    [
      "variadic aggregate call",
      [
        "declare void @varfn(i64, ...)",
        "define void @f({ i64, i64 } %s) {",
        "entry:",
        "  call void (i64, ...) @varfn(i64 1, { i64, i64 } %s)",
        "  ret void",
        "}",
        "",
      ].join("\n"),
      "an aggregate passed to a variadic function",
    ],
    [
      "array of i128 by value",
      [
        "define void @f([2 x i128] %a) {",
        "entry:",
        "  ret void",
        "}",
        "",
      ].join("\n"),
      "an array of i128 passed by value",
    ],
    [
      "thread-local initialized with address",
      [
        "@g = global i64 1, align 8",
        "@t = thread_local global ptr @g, align 8",
        "define void @f() {",
        "entry:",
        "  ret void",
        "}",
        "",
      ].join("\n"),
      "a thread-local global initialized with an address",
    ],
  ];
  for (const [label, irText, expected] of cases) {
    const mir = buildMirUnit(irText);
    assert(mir.supported, `${label}: expected MIR build to succeed`);
    const res = tryObjectOfMirUnit(mir);
    assert(!res.ok, `${label}: tryObjectOfMirUnit should refuse cleanly`);
    assert(
      res.refusal.includes(expected),
      `${label}: expected '${expected}' in '${res.refusal}'`,
    );
  }
});
