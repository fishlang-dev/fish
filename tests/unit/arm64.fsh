// The native backend's lowering on hand-written IR: which values it keeps in registers, the pairs
// its prologue saves and restores, the compact unwind flags that say so, and where arguments go,
// checked against where clang -O0 puts them. On an arm64 Mac, a program built with `--backend
// native` also runs and prints what the clang build prints, and an object from each backend link
// and call each other with aggregates both ways.
import { spawnSync } from "std:child_process";
import { readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { Lowering } from "../../src/arm64.fsh";
import { Ir } from "../../src/irread.fsh";
import { fishcPath, removed, same, scratch, text } from "./support.fsh";

function lowered(ir: string): Lowering {
  let read = new Ir(new TextEncoder().encode(ir));
  const lines = read.scan();
  let low = new Lowering(read);
  low.unit(lines.defines);
  return low;
}

function has(low: Ref<Lowering>, word: i64): boolean {
  return low.code.words.includes(word);
}

// stp x20, x19, [sp, #-16]! and ldp x20, x19, [x29, #-16]
const SAVE_X19: i64 = 0xa9bf4ff4;
const RESTORE_X19: i64 = 0xa97f4fb4;

test("values live across a call stay in x19 to x21, saved and restored", () => {
  const low = lowered(
    [
      "define i64 @f(i64 %a, i64 %b) {",
      "entry:",
      "  %c = add i64 %a, %b",
      "  %d = call i64 @g(i64 %c)",
      "  %e = add i64 %d, %c",
      "  ret i64 %e",
      "}",
      "declare i64 @g(i64)",
      "",
    ].join("\n"),
  );
  assert(has(low, SAVE_X19), "no stp of x19 and x20");
  assert(has(low, RESTORE_X19), "no ldp of x19 and x20");
  // stp x22, x21, [sp, #-16]!: a, b and c are live at once
  assert(has(low, 0xa9bf57f6), "no stp of x21 and x22");
  // mov x21, x9: the sum into its register, never stored to the frame
  assert(has(low, 0xaa0903f5), "the sum isn't moved into x21");
  same(`${low.code.funcSaves[0]!}`, "3", "unwind flags: two pairs");
});

test("a function holding no values saves no registers", () => {
  const low = lowered(
    ["define void @f() {", "entry:", "  ret void", "}", ""].join("\n"),
  );
  assert(!has(low, SAVE_X19), "x19 saved");
  same(`${low.code.funcSaves[0]!}`, "0", "unwind flags");
});

test("more live values than registers fill x19 to x28 and the rest take slots", () => {
  let lines = ["define i64 @f(i64 %a) {", "entry:"];
  for (let k = 0; k < 12; k++) lines.push(`  %v${k} = add i64 %a, ${k + 1}`);
  lines.push("  call void @h()");
  lines.push("  %s0 = add i64 %v0, %v1");
  for (let k = 2; k < 12; k++)
    lines.push(`  %s${k - 1} = add i64 %s${k - 2}, %v${k}`);
  for (const line of ["  ret i64 %s10", "}", "declare void @h()", ""])
    lines.push(line);
  const low = lowered(lines.join("\n"));
  same(`${low.code.funcSaves[0]!}`, `${0x1f}`, "unwind flags: all five pairs");
  // stp x28, x27, [sp, #-16]!
  assert(has(low, 0xa9bf6ffc), "x27 and x28 not saved");
});

test("floats live across a call stay in d8 to d10", () => {
  const low = lowered(
    [
      "define double @f(double %p) {",
      "entry:",
      "  %q = fadd double %p, %p",
      "  call void @h()",
      "  %r = fadd double %q, %p",
      "  ret double %r",
      "}",
      "declare void @h()",
      "",
    ].join("\n"),
  );
  same(
    `${low.code.funcSaves[0]!}`,
    `${0x300}`,
    "unwind flags: two d pairs and no x pair",
  );
  // stp d9, d8, [sp, #-16]! and ldp d9, d8, [x29, #-16]
  assert(has(low, 0x6dbf23e9), "no stp of d8 and d9");
  assert(has(low, 0x6d7f23a9), "no ldp of d8 and d9");
});

const PROGRAM = `function bump(x: i64): i64 {
  return x + 1;
}
function half(x: f64): f64 {
  return x / 2;
}
function main() {
  let a: i64 = 0;
  let b: i64 = 1;
  for (let n = 0; n < 40; n++) {
    const t = a + b;
    a = b;
    b = t;
  }
  const c = bump(a);
  const d = bump(c);
  const e = bump(d);
  const f = bump(e);
  const g = bump(f);
  const h = bump(g);
  const i = bump(h);
  const j = bump(i);
  const k = bump(j);
  const l = bump(k);
  const m = bump(l);
  const p = half(3.0);
  const q = half(p);
  console.log(a, b, c + d + e + f + g + h + i + j + k + l + m, p + q);
}
`;

test("a program built by the native backend prints what the clang build prints", () => {
  if (process.platform !== "darwin" || process.arch !== "arm64") return;
  const dir = scratch("fish-arm64-");
  const file = join(dir, "main.fsh");
  try {
    writeFileSync(file, PROGRAM);
  } catch (e) {
    assert(false, `can't write ${file}: ${e.message}`);
  }
  let outs: string[] = [];
  for (const backend of ["native", "llvm"]) {
    const exe = join(dir, backend);
    const build = spawnSync(
      "env",
      [
        "FISH_NATIVE_STRICT=1",
        fishcPath(),
        "build",
        file,
        "-o",
        exe,
        "--backend",
        backend,
      ],
      { cwd: dir },
    );
    assert(
      build.status === 0,
      `the ${backend} build failed: ${text(build.stderr)}`,
    );
    outs.push(text(spawnSync(exe, []).stdout));
  }
  removed(dir);
  same(outs[0]!, outs[1]!, "native output against clang's");
  same(outs[0]!, "102334155 165580141 1125675771 2.25\n", "output");
});

// Where `params`, the parameter types of one IR function, are placed, as `at` values joined by spaces.
function placed(params: string): string {
  let read = new Ir(
    new TextEncoder().encode(
      `define void @f(${params}) {\nentry:\n  ret void\n}\n`,
    ),
  );
  const lines = read.scan();
  read.func(lines.defines[0]!);
  let types: i64[] = [];
  for (const v of read.f.params) types.push(read.f.vty[v as usize]!);
  const low = new Lowering(read);
  const pl = low.places(types, -1);
  let out: string[] = [];
  for (const at of pl.at) out.push(`${at}`);
  return out.join(" ");
}

function ints(n: i64): string {
  let out: string[] = [];
  for (let k: i64 = 0; k < n; k++) out.push(`i64 %p${k}`);
  return out.join(", ");
}

function doubles(n: i64): string {
  let out: string[] = [];
  for (let k: i64 = 0; k < n; k++) out.push(`double %d${k}`);
  return out.join(", ");
}

test("an aggregate splits into its leaves, each in the next register or on the stack", () => {
  same(
    placed("i64 %p, { i64, i64, i64 } %x"),
    "0 1 2 3",
    "a struct after an i64",
  );
  same(
    placed(`${ints(6)}, { i64, i64, i64 } %x`),
    "0 1 2 3 4 5 6 7 64",
    "a struct split across x7 and the stack",
  );
  same(
    placed("i64 %p, { i32, [3 x i64] } %x"),
    "0 1 2 3 4",
    "a union's tag and words",
  );
  same(
    placed("{ double, double } %x, float %y"),
    "32 33 34",
    "doubles in d registers",
  );
  same(
    placed(`${doubles(8)}, { float, double } %x`),
    "32 33 34 35 36 37 38 39 64 72",
    "floats on the stack at their own alignment",
  );
  same(
    placed(`${ints(8)}, { i1, i8, i32, i64 } %x`),
    "0 1 2 3 4 5 6 7 64 65 68 72",
    "narrow leaves packed on the stack",
  );
});

test("an array of i64s or doubles takes consecutive registers or goes whole to the stack", () => {
  same(placed("i64 %p, [3 x i64] %x"), "0 1 2 3", "in registers");
  same(
    placed(`${ints(6)}, [3 x i64] %x, i64 %after`),
    "0 1 2 3 4 5 64 72 80 88",
    "x6 and x7 left unused",
  );
  same(
    placed(`${doubles(6)}, [3 x double] %x, double %after`),
    "32 33 34 35 36 37 64 72 80 88",
    "d6 and d7 left unused",
  );
  same(
    placed(`${ints(7)}, [3 x i8] %x`),
    "0 1 2 3 4 5 6 7 64 65",
    "an array of bytes splits like a struct",
  );
});

test("an i128 takes the next two registers, or the stack 16-aligned with x7 left unused", () => {
  same(placed("i64 %p, { i128 } %x"), "0 1", "in x1 and x2");
  same(
    placed(`${ints(7)}, { i128 } %x, i64 %after`),
    "0 1 2 3 4 5 6 64 80",
    "on the stack",
  );
});

test("an aggregate comes back in registers when its leaves fit x0-x7 and d0-d7", () => {
  let read = new Ir(
    new TextEncoder().encode(
      "define void @f([9 x i64] %a, { [8 x i64], i1 } %b, { [4 x i64], [4 x double], i64 } %c, { i64, i128 } %d) {\nentry:\n  ret void\n}\n",
    ),
  );
  const lines = read.scan();
  read.func(lines.defines[0]!);
  let types: i64[] = [];
  for (const v of read.f.params) types.push(read.f.vty[v as usize]!);
  const low = new Lowering(read);
  let got: string[] = [];
  for (const t of types) got.push(`${low.inRegisters(t)}`);
  same(got.join(" "), "false false true true", "in registers");
});

// One unit for each backend, calling each other with aggregates by value and returned: `mix` takes
// a struct split across x6, x7 and the stack, an array of doubles in d0-d2 and narrow leaves on the
// stack; `wide` takes back nine words through x8 and a pair in x0 and d0.
const NATIVE_UNIT = `define { i64, i64, i64 } @mix(i64 %p0, i64 %p1, i64 %p2, i64 %p3, i64 %p4, i64 %p5, { i64, i64, i64 } %x, [3 x double] %d, i64 %y, { i8, i32 } %z) {
entry:
  %x0 = extractvalue { i64, i64, i64 } %x, 0
  %x1 = extractvalue { i64, i64, i64 } %x, 1
  %x2 = extractvalue { i64, i64, i64 } %x, 2
  %d2 = extractvalue [3 x double] %d, 2
  %z0 = extractvalue { i8, i32 } %z, 0
  %z1 = extractvalue { i8, i32 } %z, 1
  %s1 = add i64 %p0, %p1
  %s2 = add i64 %s1, %p2
  %s3 = add i64 %s2, %p3
  %s4 = add i64 %s3, %p4
  %s5 = add i64 %s4, %p5
  %s6 = add i64 %s5, %y
  %a = add i64 %x0, %s6
  %w = zext i32 %z1 to i64
  %b = add i64 %x1, %w
  %f = fptosi double %d2 to i64
  %c = add i64 %x2, %f
  %c2 = zext i8 %z0 to i64
  %c3 = add i64 %c, %c2
  %r0 = insertvalue { i64, i64, i64 } undef, i64 %a, 0
  %r1 = insertvalue { i64, i64, i64 } %r0, i64 %b, 1
  %r2 = insertvalue { i64, i64, i64 } %r1, i64 %c3, 2
  ret { i64, i64, i64 } %r2
}

define i64 @wide() {
entry:
  %v = call { [9 x i64] } @nine(i64 5)
  %e = extractvalue { [9 x i64] } %v, 0, 8
  %p = call { i64, double } @pairOf(i64 7)
  %q = extractvalue { i64, double } %p, 0
  %h = extractvalue { i64, double } %p, 1
  %hi = fptosi double %h to i64
  %s = add i64 %e, %q
  %t = add i64 %s, %hi
  ret i64 %t
}

declare { [9 x i64] } @nine(i64)
declare { i64, double } @pairOf(i64)
`;

const CLANG_UNIT = `@fmt = private constant [21 x i8] c"%lld %lld %lld %lld\\0A\\00"

declare i32 @printf(ptr, ...)
declare { i64, i64, i64 } @mix(i64, i64, i64, i64, i64, i64, { i64, i64, i64 }, [3 x double], i64, { i8, i32 })
declare i64 @wide()

define { [9 x i64] } @nine(i64 %k) {
entry:
  %a = insertvalue { [9 x i64] } zeroinitializer, i64 %k, 0, 8
  ret { [9 x i64] } %a
}

define { i64, double } @pairOf(i64 %k) {
entry:
  %a = insertvalue { i64, double } zeroinitializer, i64 %k, 0
  %b = insertvalue { i64, double } %a, double 2.0, 1
  ret { i64, double } %b
}

define i32 @main() {
entry:
  %r = call { i64, i64, i64 } @mix(i64 1, i64 2, i64 3, i64 4, i64 5, i64 6, { i64, i64, i64 } { i64 1, i64 2, i64 3 }, [3 x double] [double 0.5, double 1.5, double 40.0], i64 10, { i8, i32 } { i8 3, i32 100 })
  %a = extractvalue { i64, i64, i64 } %r, 0
  %b = extractvalue { i64, i64, i64 } %r, 1
  %c = extractvalue { i64, i64, i64 } %r, 2
  %w = call i64 @wide()
  %n = call i32 (ptr, ...) @printf(ptr @fmt, i64 %a, i64 %b, i64 %c, i64 %w)
  ret i32 0
}
`;

// What the program linked from `unit` compiled by the native backend and `other` compiled by clang
// prints, or undefined on another machine.
function bothPrint(unit: string, other: string): string | undefined {
  if (process.platform !== "darwin" || process.arch !== "arm64")
    return undefined;
  const dir = scratch("fish-abi-");
  try {
    writeFileSync(join(dir, "clang.ll"), other);
  } catch (e) {
    assert(false, `can't write the unit: ${e.message}`);
  }
  const native = spawnSync(
    fishcPath(),
    ["native-object", "-o", join(dir, "native.o")],
    { input: unit },
  );
  assert(
    native.status === 0,
    `fishc native-object failed: ${text(native.stderr)}`,
  );
  const clang = spawnSync("clang", [
    "-O2",
    "-Wno-override-module",
    "-c",
    join(dir, "clang.ll"),
    "-o",
    join(dir, "clang.o"),
  ]);
  assert(clang.status === 0, `clang failed: ${text(clang.stderr)}`);
  const link = spawnSync("clang", [
    join(dir, "native.o"),
    join(dir, "clang.o"),
    "-o",
    join(dir, "both"),
  ]);
  assert(link.status === 0, `linking failed: ${text(link.stderr)}`);
  const run = spawnSync(join(dir, "both"), []);
  removed(dir);
  return text(run.stdout);
}

test("a native object and a clang object call each other with aggregates", () => {
  const out = bothPrint(NATIVE_UNIT, CLANG_UNIT);
  if (out !== undefined) same(out, "32 102 46 14\n", "output");
});

test("a musttail call jumps, a million deep, with arguments past the registers swapped", () => {
  const out = bothPrint(
    `define i64 @down(i64 %n, i64 %b, i64 %c, i64 %d, i64 %e, i64 %f, i64 %g, i64 %h, i64 %i, i32 %j, i32 %k, double %x) {
entry:
  %z = icmp eq i64 %n, 0
  br i1 %z, label %done, label %more
done:
  %s = sub i64 %h, %i
  %t = sub i32 %j, %k
  %u = sext i32 %t to i64
  %v = add i64 %s, %u
  %w = fptosi double %x to i64
  %r = add i64 %v, %w
  ret i64 %r
more:
  %m = sub i64 %n, 1
  %y = fadd double %x, 1.0
  %a = musttail call i64 @down(i64 %m, i64 %b, i64 %c, i64 %d, i64 %e, i64 %f, i64 %g, i64 %i, i64 %h, i32 %k, i32 %j, double %y)
  ret i64 %a
}
`,
    `@fmt = private constant [6 x i8] c"%lld\\0A\\00"
declare i32 @printf(ptr, ...)
declare i64 @down(i64, i64, i64, i64, i64, i64, i64, i64, i64, i32, i32, double)
define i32 @main() {
entry:
  %a = call i64 @down(i64 1000001, i64 2, i64 3, i64 4, i64 5, i64 6, i64 7, i64 100, i64 300, i32 10, i32 40, double 0.0)
  %n = call i32 (ptr, ...) @printf(ptr @fmt, i64 %a)
  ret i32 0
}
`,
  );
  if (out !== undefined) same(out, "1000231\n", "output");
});

test("a signext result reaches C sign-extended", () => {
  const out = bothPrint(
    `define signext i16 @less(i16 signext %a) {
entry:
  %r = sub i16 0, %a
  ret i16 %r
}
`,
    `@fmt = private constant [4 x i8] c"%d\\0A\\00"
declare i32 @printf(ptr, ...)
declare signext i16 @less(i16 signext)
define i32 @main() {
entry:
  %a = call signext i16 @less(i16 signext 5)
  %w = sext i16 %a to i32
  %n = call i32 (ptr, ...) @printf(ptr @fmt, i32 %w)
  ret i32 0
}
`,
  );
  if (out !== undefined) same(out, "-5\n", "output");
});

test("fcmp's ugt, uge, ult and ule are its own, not icmp's", () => {
  // cset x9 for hi, pl, lt and le, each true for a NaN too
  const words: i64[] = [0x9a9f97e9, 0x9a9f47e9, 0x9a9fa7e9, 0x9a9fc7e9];
  const names = ["ugt", "uge", "ult", "ule"];
  for (let k: usize = 0; k < names.length; k++) {
    const low = lowered(
      `define i1 @f(double %a, double %b) {\nentry:\n  %c = fcmp ${names[k]!} double %a, %b\n  ret i1 %c\n}\n`,
    );
    assert(has(low, words[k]!), `fcmp ${names[k]!} has another condition`);
  }
});

test("a unit holding what the backend can't lower is refused, never lowered wrong", () => {
  const refused = [
    "define i128 @f(i128 %a) {\n  %r = call i128 @llvm.ctpop.i128(i128 %a)\n  ret i128 %r\n}\n",
    "define i128 @f(i128 %a) {\n  %r = call i128 @llvm.bswap.i128(i128 %a)\n  ret i128 %r\n}\n",
    "define i128 @f(i128 %a) {\n  %r = call i128 @llvm.smax.i128(i128 %a, i128 7)\n  ret i128 %r\n}\n",
    "define void @f(i128 %a) {\n  switch i128 %a, label %x [ i128 1, label %x ]\nx:\n  ret void\n}\n",
    "define void @f(ptr byval(i64) %a) {\n  ret void\n}\n",
    "define void @f() {\n  %a = alloca i8, align 64\n  ret void\n}\n",
    '@g = global i8 0, section "__DATA,__mine"\n',
  ];
  for (const unit of refused) {
    const dir = scratch("fish-refused-");
    const run = spawnSync(
      fishcPath(),
      ["native-object", "-o", join(dir, "unit.o")],
      { input: unit },
    );
    removed(dir);
    assert(run.status === 3, `not refused: ${unit}`);
  }
});

const TAILS_AND_BITS = `import { countOnes, leadingZeros, swapBytes, trailingZeros } from "std:math";
function sum(n: i64, acc: i64): i64 {
  if (n === 0) return acc;
  return sum(n - 1, acc + n);
}
function main() {
  console.log(sum(3000000, 0));
  const ones: i128 = -1;
  const one: i128 = 1;
  console.log(countOnes(ones), leadingZeros(one), trailingZeros(one << 100), swapBytes(one));
  const far: f64 = 2.0 ** 127.0;
  console.log(far as i128);
}
`;

test("tail calls and an i128's bits come out of the native backend as clang gives them", () => {
  if (process.platform !== "darwin" || process.arch !== "arm64") return;
  const dir = scratch("fish-tails-");
  const file = join(dir, "main.fsh");
  try {
    writeFileSync(file, TAILS_AND_BITS);
  } catch (e) {
    assert(false, `can't write ${file}: ${e.message}`);
  }
  const run = spawnSync(fishcPath(), ["run", file, "--backend", "native"]);
  removed(dir);
  same(
    text(run.stdout),
    "4500001500000\n128 127 100 1329227995784915872903807060280344576\n170141183460469231731687303715884105727\n",
    text(run.stderr),
  );
});

// The error a throwing subject leaves its `finally` lives outside the block the paused match keeps.
const PAUSED_FINALLY = `
function size(s: Ref<string>, bad: boolean): i64 throws Error {
  if (bad) throw new Error("bad size");
  return s.length as i64;
}
async function go(bad: boolean): Promise<i64> throws Error {
  try {
    match (size("a".repeat(3), bad)) {
      case n => {
        await sleep(1);
        console.log("arm", n);
      },
    };
  } finally {
    console.log("finally");
  }
  return 1;
}
async function main(): Promise<void> throws Error {
  console.log(await go(false));
  try {
    await go(true);
  } catch (e) {
    console.log(e.message);
  }
}
`;

test("a paused match whose subject throws into a finally runs with the native backend", () => {
  if (process.platform !== "darwin" || process.arch !== "arm64") return;
  const dir = scratch("fish-paused-");
  const file = join(dir, "main.fsh");
  try {
    writeFileSync(file, PAUSED_FINALLY);
  } catch (e) {
    assert(false, `can't write ${file}: ${e.message}`);
  }
  const run = spawnSync(fishcPath(), ["run", file, "--backend", "native"]);
  removed(dir);
  same(
    text(run.stdout),
    "arm 3\nfinally\n1\nfinally\nbad size\n",
    text(run.stderr),
  );
});
