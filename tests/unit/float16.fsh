// Float16Array, DataView float16 accessors, and Math.f16round: verifies both the emitted LLVM IR
// (elements stored as LLVM `half` with software conversion helpers) and native execution behavior.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { spawnSync } from "std:child_process";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build, compile } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { removed, same, scratch, text } from "./support.fsh";

function compiledIr(dir: string, name: string, src: string): string {
  const file = join(dir, `${name}.fsh`);
  try {
    writeFileSync(file, src);
    return compile(cachedSession(), src, file);
  } catch (e) {
    if (e instanceof CompileError) assert(false, formatError(e, file, src));
    else assert(false, (e as { message: string }).message);
    return "";
  }
}

function ran(dir: string, name: string, src: string): string {
  const file = join(dir, `${name}.fsh`);
  try {
    writeFileSync(file, src);
    build(cachedSession(), file, join(dir, name));
  } catch (e) {
    if (e instanceof CompileError) assert(false, formatError(e, file, src));
    else assert(false, (e as { message: string }).message);
    return "";
  }
  const run = spawnSync("env", ["FISH_LEAKS=1", join(dir, name)]);
  assert(
    run.status === 0,
    `${name} exited ${run.status ?? -1}: ${text(run.stderr)}`,
  );
  assert(
    !text(run.stderr).includes("fish: leaked"),
    `${name} leaked: ${text(run.stderr)}`,
  );
  return text(run.stdout);
}

test("Float16Array stores elements as LLVM half with software conversions", () => {
  const dir = scratch("fish-f16-ir-");
  const ir = compiledIr(
    dir,
    "ir",
    `function main() {
  let a = new Float16Array([1.5, 2.5]);
  a[0] = Math.f16round(0.1);
  console.log(a[0], a[1]);
}
`,
  );
  assert(ir.includes("getelementptr half,"), "expected getelementptr half in IR");
  assert(ir.includes("store half "), "expected store half in IR");
  assert(ir.includes("load half,"), "expected load half in IR");
  assert(ir.includes("@fsh_rt_f64_to_f16"), "expected @fsh_rt_f64_to_f16 in IR");
  assert(ir.includes("@fsh_rt_f16_to_f64"), "expected @fsh_rt_f16_to_f64 in IR");
  assert(ir.includes("@fsh_rt_f16round"), "expected @fsh_rt_f16round in IR");
  assert(!ir.includes("fptrunc double "), "must not emit hardware fptrunc to half");
  assert(!ir.includes("fpext half "), "must not emit hardware fpext from half");
  removed(dir);
});

test("Math.f16round matches IEEE 754 binary16 round-to-nearest ties-to-even", () => {
  const dir = scratch("fish-f16-round-");
  const out = ran(
    dir,
    "f16round",
    `function main() {
  console.log(Math.f16round(0), 1 / Math.f16round(-0), Math.f16round(1), Math.f16round(-1.5));
  console.log(Math.f16round(1.337), Math.f16round(0.1));
  // Ties-to-even at 1.0: midpoint 1 + 2^-11 stays 1, midpoint 1 + 2^-10 + 2^-11 rounds up.
  console.log(Math.f16round(1.00048828125), Math.f16round(1.00146484375));
  // No double-rounding through f32: slightly above 1 + 2^-11 rounds up to 1 + 2^-10.
  console.log(Math.f16round(1.0004882812500002));
  // Overflow boundary: max finite is 65504, midpoint 65520 ties to even (Infinity).
  console.log(Math.f16round(65504), Math.f16round(65519), Math.f16round(65519.99999999999), Math.f16round(65520), Math.f16round(-65520));
  // Subnormals and underflow.
  const minNormal = 0.00006103515625;
  const minSub = 5.960464477539063e-8;
  const halfSub = 2.9802322387695312e-8;
  console.log(Math.f16round(minNormal) === minNormal, Math.f16round(minSub) === minSub);
  console.log(Math.f16round(halfSub), Math.f16round(halfSub * 1.0000001) === minSub, 1 / Math.f16round(-1e-20));
  // Specials.
  console.log(Number.isNaN(Math.f16round(Number.NaN)), Math.f16round(Number.POSITIVE_INFINITY), Math.f16round(Number.NEGATIVE_INFINITY));
}
`,
  );
  const want = [
    "0 -Infinity 1 -1.5",
    "1.3369140625 0.0999755859375",
    "1 1.001953125",
    "1.0009765625",
    "65504 65504 65504 Infinity -Infinity",
    "true true",
    "0 true -Infinity",
    "true Infinity -Infinity",
    "",
  ].join("\n");
  same(out, want, "Math.f16round output");
  removed(dir);
});

test("Float16Array constructors, indexing, methods, buffer, and DataView float16", () => {
  const dir = scratch("fish-f16-array-");
  const out = ran(
    dir,
    "f16array",
    `function main() {
  console.log(Float16Array.BYTES_PER_ELEMENT);
  const z = new Float16Array(3);
  console.log(z.length, z.byteLength, z.byteOffset, z.BYTES_PER_ELEMENT, z);
  let a = new Float16Array([1.5, 0.1, 65504, 65520]);
  console.log(a);
  a[1] = -2.0;
  a[0] += 0.5;
  console.log(a[0], a[1], a.at(-1));
  // Raw little-endian IEEE 754 binary16 bytes: 2.0 -> 0x4000, -2.0 -> 0xc000, 65504 -> 0x7bff, Inf -> 0x7c00.
  const buf = a.buffer;
  console.log(buf.byteLength, buf[0], buf[1], buf[2], buf[3], buf[4], buf[5], buf[6], buf[7]);
  const fromBuf = new Float16Array(buf, 2, 2);
  console.log(fromBuf);
  // subarray, slice, set, fill, copyWithin, map, forEach, for-of
  let b = new Float16Array(5);
  b.fill(1.5, 1, 4);
  b.set(Float16Array.of(3.0, 4.0), 0);
  console.log(b, b.subarray(1, 4), b.slice(-2));
  b.copyWithin(2, 0, 2);
  console.log(b);
  const doubled = b.map((x) => x * 2);
  let sum: f64 = 0;
  b.forEach((x) => { sum += x; });
  let loopSum: f64 = 0;
  for (const x of b) loopSum += x;
  console.log(doubled.length, sum, loopSum);
  // Float16Array.from with mapper and from f64[]
  const src: f64[] = [1.0, 2.0, 3.0];
  const fromArr = new Float16Array(src);
  const mapped = Float16Array.from(src, (x) => x + 0.5);
  console.log(fromArr, mapped);
  // DataView getFloat16 / setFloat16 (big-endian and little-endian)
  let dv = new DataView(new ArrayBuffer(6));
  dv.setFloat16(0, 1.5);
  dv.setFloat16(2, -2.0, true);
  dv.setFloat16(4, 0.1, true);
  console.log(dv.getUint16(0), dv.getFloat16(0), dv.getUint16(2, true), dv.getFloat16(2, true), dv.getFloat16(4, true));
}
`,
  );
  const want = [
    "2",
    "3 6 0 2 Float16Array(3) [ 0, 0, 0 ]",
    "Float16Array(4) [ 1.5, 0.0999755859375, 65504, Infinity ]",
    "2 -2 Infinity",
    "8 0 64 0 192 255 123 0 124",
    "Float16Array(2) [ -2, 65504 ]",
    "Float16Array(5) [ 3, 4, 1.5, 1.5, 0 ] Float16Array(3) [ 4, 1.5, 1.5 ] Float16Array(2) [ 1.5, 0 ]",
    "Float16Array(5) [ 3, 4, 3, 4, 0 ]",
    "5 14 14",
    "Float16Array(3) [ 1, 2, 3 ] Float16Array(3) [ 1.5, 2.5, 3.5 ]",
    "15872 1.5 49152 -2 0.0999755859375",
    "",
  ].join("\n");
  same(out, want, "Float16Array and DataView float16 output");
  removed(dir);
});

function compileErr(dir: string, name: string, src: string): string {
  const file = join(dir, `${name}.fsh`);
  try {
    writeFileSync(file, src);
    compile(cachedSession(), src, file);
  } catch (e) {
    if (e instanceof CompileError) return formatError(e, file, src);
    return (e as { message: string }).message;
  }
  return "";
}

test("Float16Array spread push/unshift, match, destructuring, sort, and union distinctness", () => {
  const dir = scratch("fish-f16-reg-");
  const out = ran(
    dir,
    "f16reg",
    `function main() {
  // push(...xs) and unshift(...xs) from f64[] and from Float16Array
  let a = new Float16Array([2.0]);
  const plain: f64[] = [0.1, 3.5];
  const other = new Float16Array([-1.5, 4.0]);
  a.push(...plain);
  a.unshift(...other);
  console.log(a);
  // sort with comparator and default sort
  let s = new Float16Array([3.0, -1.5, 0.5, 2.0]);
  s.sort((x, y) => y - x);
  console.log(s);
  s.sort();
  console.log(s);
  // match array pattern and destructuring
  const pair = new Float16Array([1.5, 0.1]);
  const matched = match (pair) {
    case [x, y] => x + y,
    case _ => -1.0,
  };
  const [dx, dy] = pair;
  console.log(matched, dx, dy);
  // Float16Array | f64[] union stays distinct
  const u1: Float16Array | f64[] = new Float16Array([0.1]);
  const u2: Float16Array | f64[] = [0.1];
  console.log(u1, u2);
}
`,
  );
  const want = [
    "Float16Array(5) [ -1.5, 4, 2, 0.0999755859375, 3.5 ]",
    "Float16Array(4) [ 3, 2, 0.5, -1.5 ]",
    "Float16Array(4) [ -1.5, 0.5, 2, 3 ]",
    "1.5999755859375 1.5 0.0999755859375",
    "Float16Array(1) [ 0.0999755859375 ] [ 0.1 ]",
    "",
  ].join("\n");
  same(out, want, "Float16Array regression tests output");
  removed(dir);
});

test("Float16Array rejects f64[] aliasing and Ref/Mut element borrows", () => {
  const dir = scratch("fish-f16-err-");
  const errAlias = compileErr(
    dir,
    "alias",
    `function take(xs: f64[]): f64 { return xs[0]; }
function main() {
  const a = new Float16Array([1.0]);
  console.log(take(a));
}
`,
  );
  assert(errAlias !== "", "expected compile error passing Float16Array to f64[]");

  const errMut = compileErr(
    dir,
    "mutborrow",
    `function bump(x: Mut<f64>): void { x += 1; }
function main() {
  let a = new Float16Array([1.0]);
  bump(a[0]);
}
`,
  );
  assert(
    errMut.includes("cannot borrow an element of 'Float16Array'"),
    `expected Float16Array Mut borrow error, got: ${errMut}`,
  );

  const errRef = compileErr(
    dir,
    "refborrow",
    `function peek(x: Ref<f64>): f64 { return x; }
function main() {
  const a = new Float16Array([1.0]);
  console.log(peek(a[0]));
}
`,
  );
  assert(
    errRef.includes("cannot borrow an element of 'Float16Array'"),
    `expected Float16Array Ref borrow error, got: ${errRef}`,
  );

  const errSatMut = compileErr(
    dir,
    "satmut",
    `function bump(x: Mut<f64>): void { x += 1; }
function main() {
  let a = new Float16Array([1.0]);
  bump(a[0] satisfies f64);
}
`,
  );
  assert(
    errSatMut.includes("cannot borrow an element of 'Float16Array'"),
    `expected Float16Array satisfies Mut borrow error, got: ${errSatMut}`,
  );

  const errSatRef = compileErr(
    dir,
    "satref",
    `function peek(x: Ref<f64>): f64 { return x; }
function main() {
  const a = new Float16Array([1.0]);
  console.log(peek(a[0] satisfies f64));
}
`,
  );
  assert(
    errSatRef.includes("cannot borrow an element of 'Float16Array'"),
    `expected Float16Array satisfies Ref borrow error, got: ${errSatRef}`,
  );

  const errForMut = compileErr(
    dir,
    "formut",
    `function main() {
  let a = new Float16Array([1.0, 2.0]);
  for (const x of mut a) x += 1;
}
`,
  );
  assert(
    errForMut.includes("cannot mutably iterate over 'Float16Array'"),
    `expected Float16Array mut iteration error, got: ${errForMut}`,
  );
  removed(dir);
});

