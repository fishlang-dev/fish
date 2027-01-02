// End-to-end native-vs-JS behavioral parity tests and portable-subset diagnostics.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import {
  checkPortableSubset,
  compareTargetRuns,
  extractPanicReason,
  nodeAvailable,
  runJsModuleText,
  type TargetRun,
} from "../../src/parity.fsh";
import { same } from "./support.fsh";

function decode(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

// Compiles `src` to both a native binary and a JS module, runs both, and asserts identical
// stdout, exit code, and panic reason. Always removes its temporary directory in `finally`.
function assertParity(
  name: string,
  src: string,
  expectedCode: i64 = 0,
  release: boolean = false,
): { nativeRun: TargetRun; jsRun: TargetRun; js: string } {
  const portable = checkPortableSubset(src, `${name}.fsh`, release);
  assert(
    portable.portable,
    `${name}: expected portable JS emission, got ${portable.code}: ${portable.message}`,
  );
  let dir = "";
  let nativeRun: TargetRun = { code: -1, stdout: "", stderr: "" };
  try {
    dir = mkdtempSync(join(tmpdir(), `fish-parity-${name}-`));
    const file = join(dir, `${name}.fsh`);
    const bin = join(dir, name);
    writeFileSync(file, src);
    try {
      build(cachedSession(), file, bin, release);
    } catch (e) {
      if (e instanceof CompileError)
        assert(false, `${name} native build failed:\n${formatError(e, file, src)}`);
      else assert(false, `${name} native build failed: ${e.message}`);
    }
    const run = spawnSync(bin, [], { cwd: dir });
    nativeRun = {
      code: run.status ?? -1,
      stdout: decode(run.stdout),
      stderr: decode(run.stderr),
    };
  } catch (e) {
    assert(false, `${name}: ${e.message}`);
  } finally {
    try {
      if (dir !== "") rmSync(dir, { recursive: true, force: true });
    } catch (_e) {}
  }
  const jsRun = runJsModuleText(portable.js);
  assert(
    nativeRun.code === expectedCode,
    `${name}: native exited with ${nativeRun.code}, expected ${expectedCode}\nstderr:\n${nativeRun.stderr}`,
  );
  const diff = compareTargetRuns(nativeRun, jsRun);
  assert(
    diff.matched,
    `${name}: native vs js diverged (${diff.reason})\n--- native (code ${diff.nativeCode})\nstdout:\n${diff.nativeOut}\nstderr:\n${nativeRun.stderr}\n--- js (code ${diff.jsCode})\nstdout:\n${diff.jsOut}\nstderr:\n${jsRun.stderr}`,
  );
  return { nativeRun, jsRun, js: portable.js };
}

test("compareTargetRuns and extractPanicReason report matches and divergences", () => {
  same(
    extractPanicReason(
      "panicked at main.fsh:4:15:\nDivision by zero\nstack backtrace:\n  0: main\n",
    ),
    "Division by zero",
    "extracts panic reason before backtrace",
  );
  const ok = compareTargetRuns(
    {
      code: 101,
      stdout: "",
      stderr: "panicked at a.fsh:2:3:\nDivision by zero\nstack backtrace:\n",
    },
    {
      code: 101,
      stdout: "",
      stderr: "panicked at a.fsh:2:3:\nDivision by zero\n",
    },
  );
  assert(ok.matched, "same panic reason matches despite backtrace lines");

  const codeDiff = compareTargetRuns(
    { code: 101, stdout: "", stderr: "panicked at a.fsh:1:1:\nboom\n" },
    { code: 1, stdout: "", stderr: "RangeError: boom\n" },
  );
  assert(!codeDiff.matched, "exit code mismatch detected");

  const outDiff = compareTargetRuns(
    { code: 0, stdout: "0.1\n", stderr: "" },
    { code: 0, stdout: "0.10000000149011612\n", stderr: "" },
  );
  assert(!outDiff.matched, "stdout mismatch detected");
  same(outDiff.reason, "stdout mismatch", "stdout mismatch reason");

  const errDiff = compareTargetRuns(
    { code: 0, stdout: "ok\n", stderr: "warn\n" },
    { code: 0, stdout: "ok\n", stderr: "" },
  );
  assert(!errDiff.matched, "stderr mismatch on exit 0 detected");
  same(errDiff.reason, "stderr mismatch", "stderr mismatch reason");
});

test("portable-subset diagnostics flag non-portable forms with E0803", () => {
  const ok = checkPortableSubset(`function main() { console.log(1 + 2); }\n`);
  assert(ok.portable, "pure arithmetic program is portable");
  same(ok.code, "", "no error code for portable program");

  const matchCheck = checkPortableSubset(`function main() {
  const n: i64 = 2;
  const s = match (n) {
    case 1 => "one",
    case _ => "many",
  };
  console.log(s);
}
`);
  assert(!matchCheck.portable, "match expression is outside portable subset");
  same(matchCheck.code, "E0803", "match refusal code");

  const unsafeCheck = checkPortableSubset(`function main() {
  let x: i64 = 1;
  unsafe { x = 2; }
  console.log(x);
}
`);
  assert(!unsafeCheck.portable, "unsafe block is outside portable subset");
  same(unsafeCheck.code, "E0803", "unsafe refusal code");

  const cellCheck = checkPortableSubset(`function main() {
  const a = new Atomic<i64>(1);
  console.log(a.load());
}
`);
  assert(!cellCheck.portable, "Atomic is outside portable subset");
  same(cellCheck.code, "E0803", "Atomic refusal code");
});

test("native vs js parity: float toString across f32 and f64 radices", () => {
  if (!nodeAvailable()) skip("node is required for parity execution");
  const { nativeRun } = assertParity(
    "float_tostring",
    `function main() {
  const nan: f64 = 0.0 / 0.0;
  const inf: f64 = 1.0 / 0.0;
  const zero: f64 = -0.0;
  const q: f32 = 0.1;
  const r10: i64 = 10;
  console.log((3.5).toString(), (-3.75).toString(16), nan.toString(2), inf.toString(16), (-inf).toString(36), zero.toString(2));
  console.log(q.toString(), q.toString(2), q.toString(10), q.toString(r10));
}
`,
  );
  assert(
    nativeRun.stdout.includes("0.1 0.000110011001100110011001101 0.1 0.1"),
    `f32 toString output:\n${nativeRun.stdout}`,
  );
});

test("native vs js parity: toPrecision and toExponential values and range panics", () => {
  if (!nodeAvailable()) skip("node is required for parity execution");
  assertParity(
    "to_precision_values",
    `function main() {
  const n = 123456;
  const f: f32 = 0.1;
  console.log((123.456).toPrecision(4), (0.000123).toPrecision(2), n.toPrecision(2), (123.456).toPrecision());
  console.log((123.456).toExponential(2), (0.0).toExponential(), (-1.5e-10).toExponential(3));
  console.log(Number.NaN.toPrecision(200), Number.POSITIVE_INFINITY.toExponential(-1), Number.NEGATIVE_INFINITY.toPrecision(2));
  console.log(f.toPrecision(10));
}
`,
  );
  assertParity(
    "to_precision_range",
    `function main() {
  const digits = 0;
  console.log((1.5).toPrecision(digits));
}
`,
    101,
  );
  assertParity(
    "to_exponential_range",
    `function main() {
  console.log((1.5).toExponential(101));
}
`,
    101,
  );
});

test("native vs js parity: Math.imul and Math.clz32 across integer widths", () => {
  if (!nodeAvailable()) skip("node is required for parity execution");
  const { nativeRun } = assertParity(
    "math_imul_clz32",
    `function main() {
  console.log(Math.imul(3, 4), Math.imul(-5, 12), Math.imul(0xffffffff, 5), Math.imul(0x7fffffff, 2), Math.imul(65536, 65536));
  const a: u32 = 0xffffffff;
  const b: u32 = 2;
  const c: i8 = -3;
  const d: i8 = 100;
  const big: u64 = 4294967299;
  const three: u64 = 3;
  console.log(Math.imul(a, b), Math.imul(c, d), Math.imul(big, 5), Math.imul(three, 0xffffffff));
  console.log(Math.clz32(1), Math.clz32(0), Math.clz32(big), Math.clz32(a));
}
`,
  );
  assert(
    nativeRun.stdout.includes("4294967294 -44 15 4294967293"),
    `Math.imul output:\n${nativeRun.stdout}`,
  );
});

test("native vs js parity: BigInt.asIntN, BigInt.asUintN, and bigint div/rem by zero", () => {
  if (!nodeAvailable()) skip("node is required for parity execution");
  assertParity(
    "bigint_as_n",
    `function main() {
  console.log(BigInt.asIntN(8, 255n), BigInt.asIntN(8, 127n), BigInt.asIntN(8, 128n));
  console.log(BigInt.asUintN(8, -1n), BigInt.asUintN(64, -1n), BigInt.asUintN(0, 5n));
}
`,
  );
  assertParity(
    "bigint_as_int_n_neg",
    `function main() {
  const bits = -1;
  console.log(BigInt.asIntN(bits, 1n));
}
`,
    101,
  );
  assertParity(
    "bigint_div_zero",
    `function main() {
  const zero = 0n;
  console.log(5n / zero);
}
`,
    101,
  );
  assertParity(
    "bigint_rem_zero",
    `function main() {
  const zero = 0n;
  console.log(5n % zero);
}
`,
    101,
  );
});

test("native vs js parity: Error.stack has frames and Error printing stays compact", () => {
  if (!nodeAvailable()) skip("node is required for parity execution");
  const { nativeRun } = assertParity(
    "error_stack",
    `function inner(): void throws Error {
  throw new Error("boom");
}
function main() {
  try {
    inner();
  } catch (e) {
    console.log(e.name, e.message, e.stack.startsWith("Error: boom"), e.stack.split("\\n").length > 1);
  }
  console.log(new Error("compact"));
  console.log(new Error("line1\\nline2"));
}
`,
  );
  assert(
    nativeRun.stdout.startsWith("Error boom true true\n"),
    `Error.stack output:\n${nativeRun.stdout}`,
  );
  assert(
    nativeRun.stdout.includes("line1\nline2"),
    `multi-line Error.message preserved:\n${nativeRun.stdout}`,
  );
});

test("native vs js parity: integers, overflow methods, conversions, and division", () => {
  if (!nodeAvailable()) skip("node is required for parity execution");
  assertParity(
    "int_methods_conv",
    `function main() {
  const a: u8 = 250;
  const b: u8 = 10;
  const s: i8 = -128;
  console.log(a.wrappingAdd(b), a.saturatingAdd(b), a.checkedAdd(b), a.checkedAdd(5));
  console.log(s.wrappingSub(1), s.saturatingSub(1), s.checkedSub(1), s.wrappingNeg(), s.checkedNeg());
  const ov = a.overflowingAdd(b);
  console.log(ov[0], ov[1]);
  console.log((2 as u8).wrappingPow(10), (2 as u8).checkedPow(8), (2 as u8).saturatingPow(8));
  console.log((10 as i32).checkedDiv(0), (10 as i32).checkedDiv(3));
  console.log(u8.from(255), u8.from(256), u8.from(-1), u8.saturate(300), u8.saturate(-5));
  console.log(i8.from(127), i8.from(128), i8.saturate(200), i8.saturate(-200));
  console.log(7 / 2, -7 / 2, 7 % 2, -7 % 3);
}
`,
  );
  assertParity(
    "int_div_zero",
    `function main() {
  const z: i64 = 0;
  console.log(10 / z);
}
`,
    101,
  );
});

test("native vs js parity: release i64 loop uses monomorphic safe-integer helpers", () => {
  if (!nodeAvailable()) skip("node is required for parity execution");
  const rel = assertParity(
    "int_release_loop",
    `function main() {
  let acc: i64 = 0;
  for (let i: i64 = 0; i < 10000; i++) {
    acc += (i * 3 + 1) - (i / 2);
  }
  const neg: i64 = 0 - 5;
  const zero: i64 = 0;
  const prod: i64 = neg * zero;
  console.log(acc, prod, 1.0 / (prod as f64) === Number.POSITIVE_INFINITY);
}
`,
    0,
    true,
  );
  assert(
    rel.nativeRun.stdout.includes(" 0 true\n"),
    `release negative zero normalized:\n${rel.nativeRun.stdout}`,
  );
  assert(
    rel.js.includes("$fsh.sadd(") && rel.js.includes("$fsh.smul("),
    "release JS uses monomorphic safe-integer arithmetic helpers",
  );
  assert(
    !rel.js.includes("$fsh.ar("),
    "release i64 loop avoids megamorphic $fsh.ar dispatch",
  );
});

test("native vs js parity: strings UTF-16, sorting, JSON, and Map/Set structural keys", () => {
  if (!nodeAvailable()) skip("node is required for parity execution");
  assertParity(
    "strings_sort_json_collections",
    `type Item = { id: i64; score: f32; tag?: string };
function main() {
  // UTF-16 indexing on surrogate pairs
  const emoji = "a\\u{1F600}b";
  console.log(emoji.length, emoji.slice(0, 2), emoji.charCodeAt(1));

  // Sorting with custom comparator
  let nums: i64[] = [5, 1, 4, 2, 3, 2];
  let calls: i64 = 0;
  const sorted = nums.toSorted((a, b) => {
    calls++;
    return a - b;
  });
  console.log(sorted.join(","), calls);

  // JSON parse & stringify with f32 and optional field
  const raw = '{"id":7,"score":0.1}';
  try {
    const parsed = JSON.parse<Item>(raw);
    console.log(parsed.id, parsed.score, parsed.tag, JSON.stringify(parsed));
  } catch (e) {
    console.log("err", e.message);
  }

  // Structural tuple keys in Map and Set
  let m = new Map<[i64, string], i64>();
  m.set([1, "a"], 10);
  m.set([2, "b"], 20);
  m.set([1, "a"], 30);
  console.log(m.size, m.get([1, "a"]), m.has([2, "b"]), m.has([3, "c"]));
  let s = new Set<[i64, i64]>();
  s.add([1, 2]);
  s.add([1, 2]);
  s.add([3, 4]);
  console.log(s.size, s.has([1, 2]));
}
`,
  );
});
