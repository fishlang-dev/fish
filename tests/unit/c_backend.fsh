// End-to-end tests for the portable ISO C11 backend (`--emit-c`):
// compiles real Fish programs through `emitC`, compiles the emitted C with
// `clang -std=c11 -Wall -Wextra -Werror` (requiring zero warnings), runs the
// resulting native binary, and asserts exact stdout and exit-code parity with
// `fishc build` native output.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { sourced } from "../../src/analysis.fsh";
import { cIdent, cStringLit, emitC } from "../../src/cgen.fsh";
import { flagsOf, usageOf } from "../../src/commands.fsh";
import { newCompilation, newSession } from "../../src/compilation.fsh";
import { CompileError, copyNames } from "../../src/diag.fsh";
import { checkedSource } from "../../src/queries.fsh";
import { fishc, removed, same, scratch, text } from "./support.fsh";

type RunResult = {
  code: i64;
  out: string;
  err: string;
};

function runBinary(cwd: string, bin: string): RunResult {
  const r = spawnSync(bin, [], { cwd });
  return {
    code: r.status ?? -1,
    out: text(r.stdout),
    err: text(r.stderr),
  };
}

function emitCToString(
  file: string,
  src: string,
  release: boolean = false,
  overflowChecks: boolean = true,
): string throws CompileError | Error | IoError {
  let session = newSession();
  let compilation = newCompilation(session);
  let looked: string[] = [];
  let made = checkedSource(compilation, file, src, false, looked);
  const sources = [...made.loaded.sources];
  const names = copyNames(made.checked.tables.names);
  try {
    const mod = emitC(made.checked, {
      src,
      file,
      sources: [...sources],
      release,
      overflowChecks,
    });
    return mod.c;
  } catch (e) {
    throw sourced(e, names, sources);
  }
}

function assertParity(
  name: string,
  src: string,
  release: boolean = false,
  overflowChecks: boolean = true,
): { cText: string; cRun: RunResult; nativeRun: RunResult } {
  const dir = scratch(`fish-cgen-${name}-`);
  try {
    const fshPath = join(dir, "main.fsh");
    const cPath = join(dir, "out.c");
    const cBin = join(dir, "out_c");
    const nativeBin = join(dir, "out_native");

    try {
      writeFileSync(fshPath, src);
    } catch (e) {
      assert(false, `failed to write ${fshPath}: ${e.message}`);
    }

    let cText = "";
    try {
      cText = emitCToString(fshPath, src, release, overflowChecks);
    } catch (e) {
      assert(false, `emitC failed for ${name}: ${e.message}`);
    }

    try {
      writeFileSync(cPath, cText);
    } catch (e) {
      assert(false, `failed to write ${cPath}: ${e.message}`);
    }

    // Compile emitted C with strict C11 + -Wall -Wextra -Werror + UBSan (zero warnings, zero UB).
    const cc = spawnSync(
      "clang",
      [
        "-std=c11",
        "-Wall",
        "-Wextra",
        "-Werror",
        "-fsanitize=undefined",
        "-fno-sanitize-recover=undefined",
        cPath,
        "-o",
        cBin,
      ],
      { cwd: dir },
    );
    const ccErr = text(cc.stderr);
    same(ccErr, "", `clang warnings/errors for ${name}:\n${cText}`);
    assert(
      (cc.status ?? -1) === 0,
      `clang exited with ${cc.status ?? -1} for ${name}:\n${ccErr}`,
    );

    // Compile native binary with fishc build.
    let buildArgs: string[] = ["build", fshPath, "-o", nativeBin];
    if (release) buildArgs.push("--release");
    if (overflowChecks && release) buildArgs.push("--overflow-checks");
    const built = fishc(dir, buildArgs);
    assert(
      built.code === 0,
      `fishc build failed for ${name} (code ${built.code}):\n${built.err}`,
    );

    const cRun = runBinary(dir, cBin);
    const nativeRun = runBinary(dir, nativeBin);

    same(cRun.out, nativeRun.out, `stdout parity for ${name}`);
    assert(
      cRun.code === nativeRun.code,
      `exit code parity for ${name}: C=${cRun.code}, native=${nativeRun.code}\nC stderr: ${cRun.err}\nnative stderr: ${nativeRun.err}`,
    );
    return { cText, cRun, nativeRun };
  } finally {
    removed(dir);
  }
}

test("cIdent and cStringLit produce safe C11 identifiers and literals", () => {
  same(cIdent("foo"), "foo", "plain identifier");
  same(cIdent("int"), "v_int", "reserved C keyword");
  same(cIdent("v_int"), "v_v_int", "v_ prefix avoids collision with keyword");
  assert(cIdent("int") !== cIdent("v_int"), "no collision between int and v_int");
  same(cIdent("fsh_x"), "v_fsh_x", "fsh_ prefix avoided");
  const lit = cStringLit('hi\n"there"\\');
  same(lit.lit, '"hi\\n\\"there\\"\\\\"', "escaped string literal");
  assert(lit.byteLen === 11, "byte length matches UTF-8 bytes");
  const trigraph = cStringLit("a??/b??!c");
  same(trigraph.lit, '"a\\?\\?/b\\?\\?!c"', "trigraph question marks escaped");
});

test("CLI command metadata exposes --emit-c on build", () => {
  const buildFlags = flagsOf("build");
  assert(buildFlags.includes("--emit-c"), "build flags include --emit-c");
  assert(
    usageOf("build").includes("--emit-c"),
    "build usage includes --emit-c",
  );
});

test("sized integers, floats, booleans, and bitwise ops match native output", () => {
  const src = `function main() {
  const a: i8 = -12;
  const b: i16 = 300;
  const c: i32 = -100000;
  const d: i64 = 1000000000;
  const e: isize = -42;
  const u1: u8 = 250;
  const u2: u16 = 60000;
  const u3: u32 = 4000000000;
  const u4: u64 = 9000000000000;
  const u5: usize = 12345;
  const f1: f32 = 1.5;
  const f2: f64 = 2.25;
  const ok: boolean = true;
  console.log(a, b, c, d, e);
  console.log(u1, u2, u3, u4, u5);
  console.log(f1 + 0.5, f2 * 2.0, ok, !ok);
  console.log((15 & 6), (8 | 3), (15 ^ 5), (1 << 4), (-16 >> 2), (16 >>> 2));
  console.log(7 / 2, -7 % 3, 2 ** 10);
}
`;
  const res = assertParity("primitives", src);
  assert(res.cText.includes("#include <stdint.h>"), "emits stdint.h");
  assert(res.cText.includes("#include <stdbool.h>"), "emits stdbool.h");
  assert(res.cText.includes("#include <stddef.h>"), "emits stddef.h");
  assert(res.cText.includes("#include <stdio.h>"), "emits stdio.h");
  assert(res.cText.includes("#include <stdlib.h>"), "emits stdlib.h");
  assert(res.cText.includes("#include <string.h>"), "emits string.h");
});

test("strings and template literals match native output", () => {
  const src = `function main() {
  const s = "  Hello, Fish!  ";
  const t = s.trim();
  const n: i64 = 42;
  console.log(t, t.length);
  console.log(t.toUpperCase(), t.toLowerCase());
  console.log(t.slice(0, 5), t.charAt(7), t.indexOf("Fish"));
  console.log(t.includes("Fish"), t.startsWith("Hello"), t.endsWith("!"));
  console.log("ab".repeat(3));
  console.log(\`answer=\${n} ok=\${true} msg=\${t.slice(7, 11)}\`);
  const a: string = "abc";
  const b: string = "def";
  console.log(a === "abc", a !== b, a < "abd");
}
`;
  assertParity("strings", src);
});

test("structs, tuples, classes, inheritance, and accessors match native output", () => {
  const src = `type Point = { x: i64; y: i64 };

class Animal {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  describe(): string {
    return \`animal:\${this.name}\`;
  }
}

class Dog extends Animal {
  legs: i64;
  constructor(name: string, legs: i64) {
    super(name);
    this.legs = legs;
  }
  get summary(): string {
    return \`\${this.describe()}:\${this.legs}\`;
  }
  bump(this: Mut<this>, by: i64): void {
    this.legs += by;
  }
}

function addPoint(p: Point): i64 {
  return p.x + p.y;
}

function main() {
  const p: Point = { x: 10, y: 25 };
  const pair: [i64, string] = [7, "seven"];
  const [n, label] = pair;
  const { x, y } = p;
  let d = new Dog("Rex", 4);
  d.bump(1);
  console.log(addPoint(p), x, y, n, label);
  console.log(d.name, d.legs, d.summary);
}
`;
  assertParity("structs_classes", src);
});

test("enums, tagged unions, options, and match expressions match native output", () => {
  const src = `enum Color {
  Red = 1,
  Green = 2,
  Blue = 3,
}

enum Shape {
  Circle(f64),
  Rect(f64, f64),
  Point,
}

function area(s: Shape): f64 {
  return match (s) {
    case Shape.Circle(r) => 3.0 * r * r,
    case Shape.Rect(w, h) => w * h,
    case Shape.Point => 0.0,
  };
}

function classify(n: i64): string {
  return match (n) {
    case 0 => "zero",
    case 1..=9 => "small",
    case v if v > 100 => "huge",
    case _ => "medium",
  };
}

function unwrapOr(x: i64 | null, fallback: i64): i64 {
  return x ?? fallback;
}

function main() {
  const c = Color.Green;
  const a1 = area(Shape.Circle(2.0));
  const a2 = area(Shape.Rect(3.0, 4.0));
  const a3 = area(Shape.Point);
  const opt1: i64 | null = 99;
  const opt2: i64 | null = null;
  console.log(c, a1, a2, a3);
  console.log(classify(0), classify(5), classify(50), classify(200));
  console.log(unwrapOr(opt1, -1), unwrapOr(opt2, -1), opt1!);
}
`;
  assertParity("enums_unions_match", src);
});

test("arrays, fixed arrays, and control flow match native output", () => {
  const src = `function sumLoop(n: i64): i64 {
  let total: i64 = 0;
  let i: i64 = 0;
  while (i < n) {
    i++;
    if (i % 2 === 0) continue;
    total += i;
  }
  return total;
}

function switchWord(s: string): i64 {
  switch (s) {
    case "one":
      return 1;
    case "two":
      return 2;
    default:
      return 0;
  }
}

function main() {
  let xs: i64[] = [1, 2, 3];
  xs.push(4);
  xs.push(5);
  const popped = xs.pop();
  let sum: i64 = 0;
  for (const v of xs) {
    sum += v;
  }
  const doubled = xs.map((x: i64): i64 => x * 2);
  const evens = xs.filter((x: i64): boolean => x % 2 === 0);
  const reduced = xs.reduce((acc: i64, x: i64): i64 => acc + x, 10);

  let found: i64 = 0;
  outer: for (let r: i64 = 0; r < 4; r++) {
    for (let c: i64 = 0; c < 4; c++) {
      if (r === 2 && c === 1) {
        found = r * 10 + c;
        break outer;
      }
    }
  }

  console.log(sumLoop(10), switchWord("two"), switchWord("other"));
  console.log(sum, popped ?? -1, doubled.join(","), evens.join(","), reduced);
  console.log(found, xs[0], xs[3]);
}
`;
  assertParity("arrays_control_flow", src);
});

test("generics, closures, and higher-order functions match native output", () => {
  const src = `function apply<T>(x: T, f: (v: T) => T): T {
  return f(x);
}

function main() {
  const factor: i64 = 3;
  const mul = (n: i64): i64 => n * factor;
  let acc: i64 = 10;
  const addTo = (delta: i64): i64 => {
    acc += delta;
    return acc;
  };
  console.log(apply(7, mul));
  console.log(addTo(5), addTo(8), acc);
}
`;
  assertParity("generics_closures", src);
});

test("overflow and bounds checks trap in debug mode and wrap safely in release mode", () => {
  const overflowSrc = `function bump(x: i8): i8 {
  return x + 1;
}

function main() {
  const max: i8 = 127;
  console.log(bump(max));
}
`;
  // Checked mode: both C and native must panic with non-zero exit code.
  const checked = assertParity("overflow_checked", overflowSrc, false, true);
  assert(checked.cRun.code !== 0, "checked overflow must exit non-zero");

  // Release mode (wrapping): both C and native wrap cleanly to -128 without UB!
  const wrapped = assertParity("overflow_wrap", overflowSrc, true, false);
  same(wrapped.cRun.out, "-128\n", "release wrapping produces -128");

  const boundsSrc = `function readAt(xs: Ref<i64[]>, idx: usize): i64 {
  return xs[idx];
}

function main() {
  const xs: i64[] = [10, 20];
  console.log(readAt(xs, 5));
}
`;
  const oob = assertParity("bounds_check", boundsSrc, false, true);
  assert(oob.cRun.code !== 0, "out-of-bounds index must exit non-zero");
});

test("unsupported constructs emit clear compile-time diagnostics with E0804", () => {
  const dir = scratch("fish-cgen-diag-");
  try {
    const fshPath = join(dir, "main.fsh");
    const src = `async function fetchVal(): Promise<i64> {
  return 1;
}

function main() {
  const p = fetchVal();
  console.log(1);
}
`;
    try {
      writeFileSync(fshPath, src);
    } catch (e) {
      assert(false, `failed to write ${fshPath}: ${e.message}`);
    }
    let failed = false;
    let errCode = "";
    let errMsg = "";
    try {
      const _c = emitCToString(fshPath, src);
      assert(_c.length === 0, "should have thrown");
    } catch (e) {
      failed = true;
      if (e instanceof CompileError) {
        errCode = e.code;
        errMsg = e.message;
      } else {
        errMsg = (e as { message: string }).message;
      }
    }
    assert(failed, "async function must be rejected by C backend");
    same(errCode, "E0804", "error code is E0804");
    assert(
      errMsg.includes("C backend does not support"),
      `unexpected error message: ${errMsg}`,
    );
  } finally {
    removed(dir);
  }
});

test("escaping closures and Ref<T> + mutable captures pass UBSan", () => {
  const src = `function makeAdder(base: i64) {
  return move (x: i64): i64 => base + x;
}

function accumulate(step: Ref<i64>, times: i64): i64 {
  let total: i64 = 0;
  const bump = (): void => {
    total += step;
  };
  for (let i: i64 = 0; i < times; i++) {
    bump();
  }
  return total;
}

function main() {
  const add10 = makeAdder(10);
  const add100 = makeAdder(100);
  const s: i64 = 7;
  console.log(add10(5), add100(23), accumulate(s, 4));
}
`;
  assertParity("escaping_closure", src);
});

test("i8/i16 negative shifts, i16/u16 release multiply, and Math edge cases pass UBSan", () => {
  const shiftAndMathSrc = `function main() {
  const a: i8 = -16;
  const b: i16 = -256;
  const s8: i8 = a >> 2;
  const s16: i16 = b >> 3;
  const big: f64 = 1e20;
  console.log(s8, s16);
  console.log(Math.floor(-2.3), Math.ceil(-2.3), Math.trunc(-2.7));
  console.log(Math.floor(big) === big, Math.ceil(big) === big, Math.trunc(big) === big);
  console.log(Math.abs(-42), Math.abs(-3.5));
}
`;
  assertParity("shifts_math_edge", shiftAndMathSrc, false, true);

  const mulWrapSrc = `function mulI16(a: i16, b: i16): i16 {
  return a * b;
}

function mulU16(a: u16, b: u16): u16 {
  return a * b;
}

function main() {
  const x: i16 = 30000;
  const y: i16 = 30000;
  const u: u16 = 65535;
  const v: u16 = 65535;
  console.log(mulI16(x, y), mulU16(u, v));
}
`;
  assertParity("mul16_release_wrap", mulWrapSrc, true, false);
});

test("trigraphs, substring semantics, side-effect single evaluation, and multi-member unions match native", () => {
  const src = `type A = { kind: "a"; val: i64 };
type B = { kind: "b"; val: i64 };

function pickVal(x: A | B | null): i64 {
  return x?.val ?? -1;
}

function pickUnion(x: i64 | string | null): i64 | string {
  return x ?? "none";
}

function main() {
  const tri = "a??/b??!c??=d";
  const sub = "abcdef";
  console.log(tri, sub.substring(4, 1), sub.substring(-5, 3));

  let calls: i64 = 0;
  let arr: i64[] = [10, 20, 30];
  const nextIdx = (): usize => {
    const idx = calls as usize;
    calls += 1;
    return idx;
  };
  const prev = arr[nextIdx()]++;
  arr[nextIdx()] += 5;

  const makeStr = (): string => {
    calls += 1;
    return "hello";
  };
  const sliced = makeStr().slice(2);
  console.log(prev, arr[0], arr[1], calls, sliced);

  const a: A | B | null = { kind: "a", val: 7 };
  const b: A | B | null = { kind: "b", val: 9 };
  const n: A | B | null = null;
  console.log(pickVal(a), pickVal(b), pickVal(n));

  const u1: i64 | string | null = 42;
  const u2: i64 | string | null = "hi";
  const u3: i64 | string | null = null;
  console.log(pickUnion(u1), pickUnion(u2), pickUnion(u3));
}
`;
  assertParity("edge_semantics", src);
});
