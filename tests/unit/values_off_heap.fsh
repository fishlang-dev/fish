// Unit tests for keeping values off the heap:
// 1. Empty array literals `[]` emit `zeroinitializer` instead of `fsh_rt_array_alloc(0)`.
// 2. Non-instrumented `--release` builds emit LLVM allocator attributes on `fsh_rt_alloc`,
//    `fsh_rt_array_alloc`, `fsh_rt_array_zeroed`, and `fsh_rt_free` (omitted under debug,
//    `--leaks`, `--heap-profile`, and `--sanitize ownership`).
// 3. Non-escaping, non-mutated fixed-size `T[]` literals promote to stack `alloca [N x T]`
//    with `cap = -1`, while mutated or escaping arrays remain heap-allocated.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { check } from "../../src/check.fsh";
import { codegenChecked } from "../../src/codegen.fsh";
import { newCompilation } from "../../src/compilation.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { NATIVE } from "../../src/native.fsh";
import { parse } from "../../src/parser.fsh";
import { same } from "./support.fsh";

type EmitOpts = {
  release: boolean;
  leaks?: boolean;
  heapProfile?: boolean;
  ownership?: boolean;
};

function emitIr(src: string, opts: EmitOpts): string {
  let ir = "";
  try {
    let compilation = newCompilation(cachedSession());
    const program = parse(src, compilation.ids);
    const checked = check(compilation, program, false);
    const done = codegenChecked(checked, {
      src,
      file: "values_off_heap_test.fsh",
      release: opts.release,
      panic: "unwind",
      leaks: opts.leaks === true,
      ownership: opts.ownership === true,
      profile: opts.heapProfile === true ? "heap" : false,
      keep: false,
    });
    ir = done.ir.join("\n");
  } catch (e) {
    assert(false, `compile failed: ${e.message}`);
  }
  return ir;
}

function functionIr(ir: string, name: string): string {
  const candidates = [`@"fsh.${name}:ptr"(`, `@"fsh.${name}"(`];
  let markerIdx: i64 = -1;
  for (const needle of candidates) {
    let pos: i64 = 0;
    while (pos >= 0) {
      const hit = ir.indexOf(needle, pos);
      if (hit < 0) break;
      const lineStart = ir.lastIndexOf("\n", hit) + 1;
      if (ir.slice(lineStart, hit).startsWith("define ")) {
        markerIdx = lineStart;
        break;
      }
      pos = hit + 1;
    }
    if (markerIdx >= 0) break;
  }
  assert(markerIdx >= 0, `expected definition for ${name} in IR`);
  const end = ir.indexOf("\n}\n", markerIdx);
  assert(end >= 0, `expected closing brace for ${name} in IR`);
  return ir.slice(markerIdx, end + 2);
}

function compileAndRun(src: string, release: boolean): string {
  const ir = emitIr(src, { release });
  let out = "";
  try {
    const dir = mkdtempSync(join(tmpdir(), "fish-values-off-heap-"));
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

const EMPTY_ARRAY_SRC = `
function emptyReadOnly(): i64 {
  const a: i64[] = [];
  const b: string[] = [];
  return (a.length + b.length) as i64;
}

function emptyThenPush(): i64 {
  let nums: i64[] = [];
  nums.push(10);
  nums.push(20);
  nums.push(30);
  let words: string[] = [];
  words.push("alpha_long_string");
  words.push("beta_long_string");
  return nums[0]! + nums[1]! + nums[2]! + (words.length as i64);
}

function main(): void {
  console.log(\`empty:\${emptyReadOnly()},\${emptyThenPush()}\`);
}
`;

test("empty array literals emit zeroinitializer and push/drop cleanly", () => {
  const ir = emitIr(EMPTY_ARRAY_SRC, { release: false });
  const fn1 = functionIr(ir, "emptyReadOnly");
  const fn2 = functionIr(ir, "emptyThenPush");
  assert(
    !fn1.includes("@fsh_rt_array_alloc"),
    `emptyReadOnly should not call fsh_rt_array_alloc:\n${fn1}`,
  );
  assert(
    !fn2.includes("@fsh_rt_array_alloc"),
    `emptyThenPush should not call fsh_rt_array_alloc for []:\n${fn2}`,
  );
  same(compileAndRun(EMPTY_ARRAY_SRC, false), "empty:0,62\n", "empty debug");
  same(compileAndRun(EMPTY_ARRAY_SRC, true), "empty:0,62\n", "empty release");
});

test("release IR emits LLVM allocator attributes unless instrumented", () => {
  const relIr = emitIr(EMPTY_ARRAY_SRC, { release: true });
  assert(
    relIr.includes(
      'declare noalias ptr @fsh_rt_alloc(i64) allockind("alloc,uninitialized") allocsize(0) "alloc-family"="fsh"',
    ),
    "release IR should emit allocator attributes on fsh_rt_alloc",
  );
  assert(
    relIr.includes(
      'declare noalias ptr @fsh_rt_array_alloc(i64) allockind("alloc,uninitialized") allocsize(0) "alloc-family"="fsh"',
    ),
    "release IR should emit allocator attributes on fsh_rt_array_alloc",
  );
  assert(
    relIr.includes(
      'declare noalias ptr @fsh_rt_array_zeroed(i64) allockind("alloc,zeroed") allocsize(0) "alloc-family"="fsh"',
    ),
    "release IR should emit allocator attributes on fsh_rt_array_zeroed",
  );
  assert(
    relIr.includes(
      'declare void @fsh_rt_free(ptr allocptr) allockind("free") "alloc-family"="fsh"',
    ),
    "release IR should emit allockind(free) on fsh_rt_free",
  );

  const dbgIr = emitIr(EMPTY_ARRAY_SRC, { release: false });
  assert(!dbgIr.includes("allockind("), "debug IR must omit allockind");

  const leaksIr = emitIr(EMPTY_ARRAY_SRC, { release: true, leaks: true });
  assert(!leaksIr.includes("allockind("), "--leaks IR must omit allockind");

  const heapIr = emitIr(EMPTY_ARRAY_SRC, { release: true, heapProfile: true });
  assert(
    !heapIr.includes("allockind("),
    "--heap-profile IR must omit allockind",
  );

  const ownIr = emitIr(EMPTY_ARRAY_SRC, { release: true, ownership: true });
  assert(
    !ownIr.includes("allockind("),
    "--sanitize ownership IR must omit allockind",
  );
});

const STACK_PROMOTION_SRC = `
function sumRef(xs: Ref<i64[]>): i64 {
  let total: i64 = 0;
  for (const x of xs) total += x;
  return total;
}

function inlineIncludes(tag: string): boolean {
  return ["alpha_long_tag", "beta_long_tag", "gamma_long_tag"].includes(tag);
}

function inlineForOf(a: i64, b: i64, c: i64): i64 {
  let total: i64 = 0;
  for (const x of [a, b, c]) total += x;
  return total;
}

function localRefAndIndex(base: i64, idx: usize): i64 {
  const arr = [base, base + 1, base + 2, base + 3];
  return sumRef(arr) + arr[idx]! + (arr.length as i64) + (arr.capacity as i64);
}

function inlineRefArg(x: i64): i64 {
  return sumRef([x, x * 2, x * 3]);
}

function stringElementsDroppedInLoop(n: i64): i64 {
  let hits: i64 = 0;
  for (let i: i64 = 0; i < n; i++) {
    const dyn = \`dynamic_string_value_\${i}\`;
    const list = [dyn, "constant_long_value_a", "constant_long_value_b"];
    if (list.includes(\`dynamic_string_value_\${i}\`)) hits += 1;
  }
  return hits;
}

function main(): void {
  const a = inlineIncludes("beta_long_tag") ? 1 : 0;
  const b = inlineIncludes("missing_tag") ? 1 : 0;
  const c = inlineForOf(10, 20, 30);
  const d = localRefAndIndex(5, 2);
  const e = inlineRefArg(7);
  const f = stringElementsDroppedInLoop(5);
  console.log(\`stack:\${a},\${b},\${c},\${d},\${e},\${f}\`);
}
`;

test("non-escaping fixed-size arrays promote to stack alloca with zero leaks", () => {
  const ir = emitIr(STACK_PROMOTION_SRC, { release: false });
  for (const name of [
    "inlineIncludes",
    "inlineForOf",
    "localRefAndIndex",
    "inlineRefArg",
    "stringElementsDroppedInLoop",
  ]) {
    const fn = functionIr(ir, name);
    assert(
      !fn.includes("@fsh_rt_array_alloc"),
      `${name} should not call fsh_rt_array_alloc:\n${fn}`,
    );
    assert(
      fn.includes("alloca ["),
      `${name} should stack-allocate its array buffer:\n${fn}`,
    );
  }
  same(
    compileAndRun(STACK_PROMOTION_SRC, false),
    "stack:1,0,60,41,42,5\n",
    "stack debug",
  );
  same(
    compileAndRun(STACK_PROMOTION_SRC, true),
    "stack:1,0,60,41,42,5\n",
    "stack release",
  );
});

const ESCAPING_AND_MUTATED_SRC = `
type Boxed = { items: i64[] };

function mutatedPush(): i64 {
  let arr = [1, 2, 3];
  arr.push(4);
  return arr[3]!;
}

function mutatedIndex(): i64 {
  let arr = [1, 2, 3];
  arr[1] = 20;
  return arr[0]! + arr[1]! + arr[2]!;
}

function returnedArray(x: i64): i64[] {
  const arr = [x, x + 1, x + 2];
  return arr;
}

function storedInStruct(x: i64): Boxed {
  const arr = [x, x + 10];
  return { items: arr };
}

function capturedByClosure(x: i64): i64 {
  const arr = [x, x + 1, x + 2];
  const f = (): i64 => arr[1]!;
  return f();
}

function returnedToSorted(): i64[] {
  return [3, 1, 2].toSorted();
}

function returnedToReversed(): i64[] {
  return [42].toReversed();
}

function main(): void {
  const r = returnedArray(10);
  const b = storedInStruct(5);
  const s = returnedToSorted();
  const rev = returnedToReversed();
  console.log(
    \`heap:\${mutatedPush()},\${mutatedIndex()},\${r[2]!},\${b.items[1]!},\${capturedByClosure(7)},\${s[0]!},\${s[2]!},\${rev[0]!}\`,
  );
}
`;

test("mutated and escaping arrays remain heap-allocated safely", () => {
  const ir = emitIr(ESCAPING_AND_MUTATED_SRC, { release: false });
  for (const name of [
    "mutatedPush",
    "mutatedIndex",
    "returnedArray",
    "storedInStruct",
    "capturedByClosure",
    "returnedToSorted",
    "returnedToReversed",
  ]) {
    const fn = functionIr(ir, name);
    assert(
      fn.includes("@fsh_rt_array_alloc"),
      `${name} must stay heap-allocated:\n${fn}`,
    );
  }
  same(
    compileAndRun(ESCAPING_AND_MUTATED_SRC, false),
    "heap:4,24,12,15,8,1,3,42\n",
    "heap debug",
  );
  same(
    compileAndRun(ESCAPING_AND_MUTATED_SRC, true),
    "heap:4,24,12,15,8,1,3,42\n",
    "heap release",
  );
});
