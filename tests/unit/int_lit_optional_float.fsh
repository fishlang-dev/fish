// Whole-number literals (including signed -/+ literals) adopting optional or nullable float types.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { analyze, build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { removed, same, scratch } from "./support.fsh";

function decode(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

function runProgram(name: string, src: string): string {
  const dir = scratch(`fish-int-lit-opt-float-${name}-`);
  try {
    const file = join(dir, `${name}.fsh`);
    const out = join(dir, name);
    try {
      writeFileSync(file, src);
    } catch (e) {
      assert(false, `write ${file}: ${e.message}`);
    }
    try {
      build(cachedSession(), file, out);
    } catch (e) {
      if (e instanceof CompileError) {
        assert(false, `build ${name}:\n${formatError(e, file, src)}`);
      }
      assert(false, `build ${name}: ${e.message}`);
    }
    const ran = spawnSync(out, [], { env: { FISH_LEAKS: "1" } });
    const err = decode(ran.stderr);
    assert(
      ran.status === 0,
      `${name} exited with ${ran.status ?? -1}:\n${err}`,
    );
    same(err, "", `${name} stderr`);
    return decode(ran.stdout);
  } finally {
    removed(dir);
  }
}

function expectError(name: string, src: string, code: string): void {
  const dir = scratch(`fish-int-lit-opt-float-err-${name}-`);
  try {
    const file = join(dir, `${name}.fsh`);
    try {
      writeFileSync(file, src);
    } catch (e) {
      assert(false, `write ${file}: ${e.message}`);
    }
    let gotCode = "";
    let gotMsg = "";
    try {
      analyze(cachedSession(), src, file);
    } catch (e) {
      if (e instanceof CompileError) {
        gotCode = e.code;
        gotMsg = e.message;
      } else {
        gotMsg = e.message;
      }
    }
    assert(
      gotCode !== "",
      `${name}: expected compile error ${code}, but succeeded`,
    );
    same(gotCode, code, `${name} error code (message: ${gotMsg})`);
  } finally {
    removed(dir);
  }
}

test("optional float fields, Option<number>, signed literals, and optional params execute as real floats", () => {
  const out = runProgram(
    "fields_and_params",
    `
interface TopOpts {
  top?: number;
}

function topWords(text: string, opts: { top?: number }): number {
  const n = opts.top ?? 0.0;
  return n + 0.5;
}

function withOptionField(opts: { top: Option<number>; small?: f32; exact?: f64 }): number {
  const a = opts.top ?? 0.0;
  const b = (opts.small ?? (0.0 as f32)) as f64;
  const c = opts.exact ?? 0.0;
  return a + b + c;
}

function withIface(opts: TopOpts): number {
  return (opts.top ?? 0.0) * 2.0;
}

function withOptIface(opts?: TopOpts): number {
  return (opts?.top ?? 0.0) * 2.0;
}

function withRefOpts(opts: Ref<{ top?: number }>): number {
  return (opts.top ?? 0.0) + 0.25;
}

function withOptParam(x?: number, y?: f64, z?: f32): number {
  return (x ?? 0.0) + (y ?? 0.0) + ((z ?? (0.0 as f32)) as f64);
}

function withOptionParam(x: Option<number>): number {
  return (x ?? 0.0) + 0.5;
}

function withUnions(opts: {
  a: number | null;
  b: f64 | undefined;
  c: number | null | undefined;
  d: f32 | null;
}): number {
  return (
    (opts.a ?? 0.0) +
    (opts.b ?? 0.0) +
    (opts.c ?? 0.0) +
    ((opts.d ?? (0.0 as f32)) as f64)
  );
}

function main() {
  console.log(topWords("hello world", { top: 1 }));
  console.log(topWords("hello", { top: -5 }));
  console.log(topWords("hello", { top: +3 }));
  console.log(topWords("hello", { top: 0 }));
  console.log(topWords("hello", { top: +-1 }));
  console.log(topWords("hello", { top: -+1 }));

  const negZero: { top?: number } = { top: -0 };
  console.log(1.0 / (negZero.top ?? 1.0) < 0.0);

  console.log(withOptionField({ top: 10, small: -2, exact: +4 }));
  console.log(withIface({ top: 7 }));
  console.log(withOptIface({ top: -3 }));
  console.log(withRefOpts({ top: 2 }));
  console.log(withOptParam(1, -2, +3));
  console.log(withOptParam());
  console.log(withOptionParam(-4));
  console.log(withOptionParam(+6));
  console.log(withUnions({ a: 1, b: -2, c: +5, d: 3 }));

  const u1: number | null = 4;
  const u2: f64 | undefined = -3;
  const u3: number | null | undefined = +2;
  console.log((u1 ?? 0.0) + (u2 ?? 0.0) + (u3 ?? 0.0));

  const n: i64 = 9;
  console.log(topWords("as-ok", { top: n as number }));
}
`,
  );
  same(
    out,
    "1.5\n-4.5\n3.5\n0.5\n-0.5\n-0.5\ntrue\n12\n14\n-6\n2.25\n2\n0\n-3.5\n6.5\n7\n3\n9.5\n",
    "fields_and_params stdout",
  );
});

test("nested objects, arrays, nullish fallbacks, conditionals, and generics", () => {
  const out = runProgram(
    "nested_and_arrays",
    `
function sumNested(opts?: { a?: { b?: number; xs?: number[]; ys?: (number | null)[] } }): number {
  const a = opts?.a;
  if (a === null) return -1.0;
  let total = a.b ?? 0.0;
  const xs = a.xs;
  if (xs !== null) {
    for (const x of xs) total += x;
  }
  const ys = a.ys;
  if (ys !== null) {
    for (const y of ys) total += y ?? 0.0;
  }
  return total;
}

function wrap<T>(x: { top: T }): T {
  return x.top;
}

function main() {
  console.log(sumNested({ a: { b: 1, xs: [2, -3, +4], ys: [5, null, -1, +2] } }));

  const arr1: (number | null)[] = [1, null, -2, +3, 0];
  let s1 = 0.0;
  for (const v of arr1) s1 += v ?? 0.0;
  console.log(s1);

  const arr2: Option<number>[] = [10, null, -4, +1];
  let s2 = 0.0;
  for (const v of arr2) s2 += v ?? 0.0;
  console.log(s2);

  const objs: { top?: number }[] = [{ top: 1 }, { top: -2 }, { top: +5 }, {}];
  let s3 = 0.0;
  for (const o of objs) s3 += o.top ?? 0.0;
  console.log(s3);

  const optObjs: ({ top?: number } | null)[] = [{ top: 3 }, null, { top: -1 }];
  let s4 = 0.0;
  for (const o of optObjs) {
    if (o !== null) s4 += o.top ?? 0.0;
  }
  console.log(s4);

  const flag = true;
  const cond1: { top?: number } = { top: flag ? 1 : -2 };
  const cond2: { top?: number } = { top: flag ? +4 : null };
  console.log((cond1.top ?? 0.0) + (cond2.top ?? 0.0));

  const maybe: { top?: number } | null = null;
  const fallback = maybe ?? { top: 8 };
  console.log(fallback.top ?? 0.0);

  const wrapped = wrap<Option<number>>({ top: 12 });
  console.log((wrapped ?? 0.0) + 0.5);

  // Integer literal in i64 | f64 stays i64 rather than silently turning into f64.
  const mixed: { v: i64 | f64 } = { v: 7 };
  const isInt = match (mixed.v) {
    case x: i64 => x === 7,
    case _: f64 => false,
  };
  console.log(isInt);
}
`,
  );
  same(
    out,
    "10\n2\n7\n4\n2\n5\n8\n12.5\ntrue\n",
    "nested_and_arrays stdout",
  );
});

test("typed integer variables are still refused with E0101 in optional and nullable float positions", () => {
  expectError(
    "i64_var_optional_field",
    `
function f(opts: { top?: number }): number { return opts.top ?? 0.0; }
function main() {
  const n: i64 = 1;
  f({ top: n });
}
`,
    "E0101",
  );

  expectError(
    "inferred_i64_var_optional_field",
    `
function f(opts: { top?: number }): number { return opts.top ?? 0.0; }
function main() {
  const n = 1;
  f({ top: n });
}
`,
    "E0101",
  );

  expectError(
    "i64_var_option_field",
    `
function main() {
  const n: i64 = 1;
  const o: { top: Option<number> } = { top: n };
  console.log(o.top ?? 0.0);
}
`,
    "E0101",
  );

  expectError(
    "i64_var_nullable_number",
    `
function main() {
  const n: i64 = 1;
  const x: number | null = n;
  console.log(x ?? 0.0);
}
`,
    "E0101",
  );

  expectError(
    "i32_var_optional_field",
    `
function f(opts: { top?: number }): number { return opts.top ?? 0.0; }
function main() {
  const n: i32 = 1;
  f({ top: n });
}
`,
    "E0101",
  );

  expectError(
    "i64_var_in_nullable_array",
    `
function main() {
  const n: i64 = 1;
  const xs: (number | null)[] = [n];
  console.log(xs.length);
}
`,
    "E0101",
  );

  expectError(
    "ambiguous_numeric_union_field",
    `
function main() {
  const o: { v: i32 | f64 } = { v: 1 };
  console.log(o.v);
}
`,
    "E0101",
  );

  expectError(
    "unary_plus_bigint_refused",
    `
function main() {
  const x = +1n;
  console.log(x);
}
`,
    "E0103",
  );

  expectError(
    "unary_plus_string_refused",
    `
function main() {
  const x = +"42";
  console.log(x);
}
`,
    "E0103",
  );

  expectError(
    "negated_plus_i8_min_out_of_range",
    `
function main() {
  const x: i8 = -+128;
  console.log(x);
}
`,
    "E0110",
  );
});
