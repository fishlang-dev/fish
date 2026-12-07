// The native backend's lowering on hand-written IR: which values it keeps in registers, the pairs
// its prologue saves and restores, and the compact unwind flags that say so. On an arm64 Mac, a
// program built with `--backend native` also runs and prints what the clang build prints.
import { spawnSync } from "node:child_process";
import { writeFileSync } from "node:fs";
import { join } from "node:path";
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
  const low = lowered(["define i64 @f(i64 %a, i64 %b) {", "entry:", "  %c = add i64 %a, %b", "  %d = call i64 @g(i64 %c)", "  %e = add i64 %d, %c", "  ret i64 %e", "}", "declare i64 @g(i64)", ""].join("\n"));
  assert(has(low, SAVE_X19), "no stp of x19 and x20");
  assert(has(low, RESTORE_X19), "no ldp of x19 and x20");
  // stp x22, x21, [sp, #-16]!: a, b and c are live at once
  assert(has(low, 0xa9bf57f6), "no stp of x21 and x22");
  // mov x21, x9: the sum into its register, never stored to the frame
  assert(has(low, 0xaa0903f5), "the sum isn't moved into x21");
  same(`${low.code.funcSaves[0]!}`, "3", "unwind flags: two pairs");
});

test("a function holding no values saves no registers", () => {
  const low = lowered(["define void @f() {", "entry:", "  ret void", "}", ""].join("\n"));
  assert(!has(low, SAVE_X19), "x19 saved");
  same(`${low.code.funcSaves[0]!}`, "0", "unwind flags");
});

test("more live values than registers fill x19 to x28 and the rest take slots", () => {
  let lines = ["define i64 @f(i64 %a) {", "entry:"];
  for (let k = 0; k < 12; k++) lines.push(`  %v${k} = add i64 %a, ${k + 1}`);
  lines.push("  call void @h()");
  lines.push("  %s0 = add i64 %v0, %v1");
  for (let k = 2; k < 12; k++) lines.push(`  %s${k - 1} = add i64 %s${k - 2}, %v${k}`);
  lines.push("  ret i64 %s10", "}", "declare void @h()", "");
  const low = lowered(lines.join("\n"));
  same(`${low.code.funcSaves[0]!}`, `${0x1f}`, "unwind flags: all five pairs");
  // stp x28, x27, [sp, #-16]!
  assert(has(low, 0xa9bf6ffc), "x27 and x28 not saved");
});

test("floats live across a call stay in d8 to d10", () => {
  const low = lowered(["define double @f(double %p) {", "entry:", "  %q = fadd double %p, %p", "  call void @h()", "  %r = fadd double %q, %p", "  ret double %r", "}", "declare void @h()", ""].join("\n"));
  same(`${low.code.funcSaves[0]!}`, `${0x300}`, "unwind flags: two d pairs and no x pair");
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
    const build = spawnSync("env", ["FISH_NATIVE_STRICT=1", fishcPath(), "build", file, "-o", exe, "--backend", backend], { cwd: dir });
    assert(build.status === 0, `the ${backend} build failed: ${text(build.stderr)}`);
    outs.push(text(spawnSync(exe, []).stdout));
  }
  removed(dir);
  same(outs[0]!, outs[1]!, "native output against clang's");
  same(outs[0]!, "102334155 165580141 1125675771 2.25\n", "output");
});
