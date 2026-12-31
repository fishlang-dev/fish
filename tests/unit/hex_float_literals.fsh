// Hexadecimal float literals: exact IEEE-754 parsing, f32 contextual typing, comptime and native
// runtime execution, formatter and JS emission, malformed literal diagnostics, and TS-compat refusal.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { check } from "../../src/check.fsh";
import { newCompilation } from "../../src/compilation.fsh";
import { CompileError, formatError } from "../../src/diag.fsh";
import { jsModule } from "../../src/jsgen.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { parse, type Expr, type Stmt } from "../../src/parser.fsh";
import { portableIn } from "../../src/portable.fsh";
import { format } from "../../src/printer.fsh";
import { removed, same, scratch } from "./support.fsh";

function decode(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

function f64Hex(v: f64): string {
  let view = new DataView(new ArrayBuffer(8));
  view.setFloat64(0, v, false);
  const hi = view.getUint32(0, false);
  const lo = view.getUint32(4, false);
  return `${hi.toString(16).padStart(8, "0")}${lo.toString(16).padStart(8, "0")}`;
}

function parsedFloat(lit: string): f64 {
  let ids: { last: usize } = { last: 0 };
  let stmts: Stmt[] = [];
  try {
    stmts = parse(`const x = ${lit};\n`, ids);
  } catch (e) {
    assert(false, `parse ${lit} failed: ${e.message}`);
  }
  const s: Ref<Stmt> = stmts[0]!;
  assert(s.kind === "let", `expected let statement for ${lit}`);
  if (s.kind === "let") {
    const init: Ref<Expr> = s.declarations[0]!.init!;
    if (init.kind === "float") return init.value;
    if (
      init.kind === "unary" &&
      init.op === "-" &&
      init.operand.kind === "float"
    )
      return -init.operand.value;
  }
  assert(false, `expected float literal for ${lit}`);
  return 0.0;
}

function expectParseError(
  name: string,
  src: string,
  wantCode: string,
  wantKey: string,
  tsCompat: boolean = false,
): void {
  let ids: { last: usize } = { last: 0 };
  let gotCode = "";
  let gotKey = "";
  let gotMsg = "";
  try {
    parse(src, ids, tsCompat);
  } catch (e) {
    if (e instanceof CompileError) {
      gotCode = e.code;
      gotKey = e.key;
      gotMsg = e.message;
    } else {
      gotMsg = e.message;
    }
  }
  assert(
    gotCode !== "",
    `${name}: expected error ${wantCode}/${wantKey}, but parsed cleanly`,
  );
  same(gotCode, wantCode, `${name} code (${gotMsg})`);
  same(gotKey, wantKey, `${name} key (${gotMsg})`);
}

function runProgram(name: string, src: string): string {
  const dir = scratch(`fish-hex-float-${name}-`);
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

test("hex float literals parse to exact IEEE-754 binary64 bit patterns", () => {
  same(
    f64Hex(parsedFloat("0x1.921fb54442d18p+1")),
    f64Hex(Math.PI),
    "pi hex float matches Math.PI",
  );
  same(
    f64Hex(parsedFloat("0x1p-1022")),
    "0010000000000000",
    "minimum normal f64",
  );
  same(
    f64Hex(parsedFloat("0x0.0000000000001p-1022")),
    "0000000000000001",
    "minimum subnormal f64",
  );
  same(
    f64Hex(parsedFloat("0x0.fffffffffffffp-1022")),
    "000fffffffffffff",
    "maximum subnormal f64",
  );
  same(
    f64Hex(parsedFloat("0x1.fffffffffffffp+1023")),
    "7fefffffffffffff",
    "maximum finite f64",
  );
  same(f64Hex(parsedFloat("0x1.8p0")), f64Hex(1.5), "0x1.8p0");
  same(f64Hex(parsedFloat("-0x1.8p+2")), f64Hex(-6.0), "-0x1.8p+2");
  same(f64Hex(parsedFloat("0x.8p+1")), f64Hex(1.0), "0x.8p+1");
  same(f64Hex(parsedFloat("0X1.0P0")), f64Hex(1.0), "0X1.0P0");
  same(f64Hex(parsedFloat("0X1.8P-1")), f64Hex(0.75), "0X1.8P-1");
  same(f64Hex(parsedFloat("0x1.p+3")), f64Hex(8.0), "0x1.p+3");
  same(
    f64Hex(parsedFloat("0x1_0.8_0p+1_0")),
    f64Hex(16896.0),
    "underscores in hex float",
  );
  same(f64Hex(parsedFloat("0x0p0")), "0000000000000000", "zero");
  same(
    f64Hex(parsedFloat("0x0.0p+999999")),
    "0000000000000000",
    "zero with huge positive exponent",
  );
  same(
    f64Hex(parsedFloat("0x0p-999999")),
    "0000000000000000",
    "zero with huge negative exponent",
  );
  same(f64Hex(parsedFloat("-0x0p0")), "8000000000000000", "negative zero");
});

test("hex float literals follow IEEE-754 round-to-nearest-even and overflow/underflow", () => {
  // Normal ties-to-even and sticky bit
  same(
    f64Hex(parsedFloat("0x1.00000000000008p0")),
    "3ff0000000000000",
    "tie to even rounds down when LSB is 0",
  );
  same(
    f64Hex(parsedFloat("0x1.00000000000018p0")),
    "3ff0000000000002",
    "tie to even rounds up when LSB is 1",
  );
  same(
    f64Hex(parsedFloat("0x1.000000000000080000000001p0")),
    "3ff0000000000001",
    "sticky bit breaks tie upward",
  );
  // Subnormal ties-to-even and rounding up to min normal
  same(
    f64Hex(parsedFloat("0x0.00000000000008p-1022")),
    "0000000000000000",
    "exact half of min subnormal ties to 0",
  );
  same(
    f64Hex(parsedFloat("0x0.000000000000080000001p-1022")),
    "0000000000000001",
    "above half of min subnormal rounds up to min subnormal",
  );
  same(
    f64Hex(parsedFloat("0x0.fffffffffffff8p-1022")),
    "0010000000000000",
    "max subnormal tie rounds up to min normal",
  );
  // Overflow to Infinity and underflow to 0
  same(
    f64Hex(parsedFloat("0x1p+1024")),
    "7ff0000000000000",
    "overflow to Infinity",
  );
  same(
    f64Hex(parsedFloat("0x1.fffffffffffff8p+1023")),
    "7ff0000000000000",
    "rounding overflow to Infinity",
  );
  same(
    f64Hex(parsedFloat("0x1p+999999999999")),
    "7ff0000000000000",
    "huge exponent overflows to Infinity",
  );
  same(
    f64Hex(parsedFloat("0x1p-2000")),
    "0000000000000000",
    "underflow to 0",
  );
});

test("hex float literals compile and execute natively with exact f64, f32, and comptime bits", () => {
  const out = runProgram(
    "runtime",
    `
function f64Hex(v: f64): string {
  let arr = new Float64Array(1);
  arr[0] = v;
  const view = new DataView(arr.buffer);
  const hi = view.getUint32(4, true);
  const lo = view.getUint32(0, true);
  return hi.toString(16).padStart(8, "0") + lo.toString(16).padStart(8, "0");
}

function f32Hex(v: f32): string {
  let view = new DataView(new ArrayBuffer(4));
  view.setFloat32(0, v as number, false);
  return view.getUint32(0, false).toString(16).padStart(8, "0");
}

const CT_PI: f64 = comptime 0x1.921fb54442d18p+1;
const CT_HALF_PI: f64 = comptime 0x1.921fb54442d18p+1 * 0x1p-1;
const CT_F32_MAX: f32 = comptime 0x1.fffffep+127;

export function main() {
  const pi: f64 = 0x1.921fb54442d18p+1;
  const minNorm: f64 = 0x1p-1022;
  const minSub: f64 = 0x0.0000000000001p-1022;
  const maxFin: f64 = 0x1.fffffffffffffp+1023;
  const neg: f64 = -0x1.8p+2;
  const leadDot: f64 = 0x.8p+1;
  const upper: f64 = 0X1.0P0;
  const sep: f64 = 0x1_0.8_0p+1_0;
  const f32Max: f32 = 0x1.fffffep+127;
  const f32MinNorm: f32 = 0x1p-126;
  const f32MinSub: f32 = 0x1p-149;
  const f32Neg: f32 = -0x1.8p+1;

  // Plain hex integers and ranges continue working as integers.
  const hexInt: i64 = 0x123;
  const inRange: boolean = match (hexInt) {
    case 0x100..=0x200 => true,
    case _ => false,
  };

  console.log(pi === Math.PI, f64Hex(pi));
  console.log(f64Hex(minNorm), f64Hex(minSub), f64Hex(maxFin));
  console.log(neg, leadDot, upper, sep);
  console.log(f32Hex(f32Max), f32Hex(f32MinNorm), f32Hex(f32MinSub), f32Hex(f32Neg));
  console.log(f64Hex(CT_PI), f64Hex(CT_HALF_PI), f32Hex(CT_F32_MAX));
  console.log(hexInt, inRange);
}
`,
  );
  const want = [
    "true 400921fb54442d18",
    "0010000000000000 0000000000000001 7fefffffffffffff",
    "-6 1 1 16896",
    "7f7fffff 00800000 00000001 c0400000",
    "400921fb54442d18 3ff921fb54442d18 7f7fffff",
    "291 true",
    "",
  ].join("\n");
  same(out, want, "native execution output");
});

test("malformed hex floats are rejected cleanly", () => {
  expectParseError(
    "missing p exponent",
    "const x = 0x1.5;\n",
    "E0002",
    "lexer.hexFloatExponent",
  );
  expectParseError(
    "leading dot missing p exponent",
    "const x = 0x.5;\n",
    "E0002",
    "lexer.hexFloatExponent",
  );
  expectParseError(
    "missing exponent digits",
    "const x = 0x1p;\n",
    "E0002",
    "lexer.digit",
  );
  expectParseError(
    "missing exponent digits after sign",
    "const x = 0x1p+;\n",
    "E0002",
    "lexer.digit",
  );
  expectParseError(
    "no hex digits before or after dot",
    "const x = 0x.p0;\n",
    "E0002",
    "lexer.hexDigit",
  );
  expectParseError(
    "lone 0x.",
    "const x = 0x.;\n",
    "E0002",
    "lexer.hexDigit",
  );
  expectParseError(
    "trailing underscore before dot",
    "const x = 0x1_.8p0;\n",
    "E0002",
    "lexer.separatorHere",
  );
  expectParseError(
    "leading underscore after dot",
    "const x = 0x1._8p0;\n",
    "E0002",
    "lexer.separatorHere",
  );
  expectParseError(
    "trailing underscore before p",
    "const x = 0x1.8_p0;\n",
    "E0002",
    "lexer.separatorHere",
  );
  expectParseError(
    "trailing underscore in exponent",
    "const x = 0x1p0_;\n",
    "E0002",
    "lexer.separatorHere",
  );
});

test("hex float literals are refused in TS-compat edition and portable mode", () => {
  expectParseError(
    "directive ts-compat",
    "// @fish-edition ts-compat\nconst x = 0x1.921fb54442d18p+1;\n",
    "E0004",
    "lexer.hexFloatCompat",
  );
  expectParseError(
    "package ts-compat",
    "const x = 0x1.8p+1;\n",
    "E0004",
    "lexer.hexFloatCompat",
    true,
  );
  let portableKeys = "";
  try {
    const found = portableIn(
      "// @fish-edition native\nconst x = 0x1.921fb54442d18p+1;\n",
      true,
      new Set<string>(),
    );
    portableKeys = found.errors.map((e) => `${e.code}:${e.key}`).join(" ");
  } catch (e) {
    assert(false, `portableIn threw: ${e.message}`);
  }
  same(portableKeys, "E0007:portable.hexFloat", "portable check refusal");
});

test("formatter preserves hex floats and JS codegen emits valid decimal numbers", () => {
  let formatted = "";
  try {
    formatted = format(
      "const a = 0x1p-1022;\nconst b = 0X1.8P-1;\nconst c = 0x1.ep+0;\nconst d = 0x1.e0p+1;\nconst e = 0x1.10ep+0;\nconst f = 0x1.00ep+0;\n",
    );
  } catch (e) {
    assert(false, `format threw: ${e.message}`);
  }
  same(
    formatted,
    "const a = 0x1p-1022;\nconst b = 0x1.8p-1;\nconst c = 0x1.ep+0;\nconst d = 0x1.e0p+1;\nconst e = 0x1.10ep+0;\nconst f = 0x1.00ep+0;\n",
    "formatted hex floats",
  );

  const src =
    "export function pi(): f64 {\n  return 0x1.921fb54442d18p+1;\n}\nexport function main() {\n  console.log(pi());\n}\n";
  let js = "";
  try {
    let compilation = newCompilation(cachedSession());
    const program = parse(src, compilation.ids);
    const checked = check(compilation, program, false);
    js = jsModule(checked, {
      src,
      file: "hex_float_js.fsh",
      sources: [],
      release: false,
      library: false,
    }).js;
  } catch (e) {
    assert(false, `jsModule failed: ${e.message}`);
  }
  assert(
    !js.includes("0x1.921fb54442d18p+1"),
    `JS output should not contain raw hex float:\n${js}`,
  );
  assert(
    js.includes("3.141592653589793"),
    `JS output should contain exact decimal value:\n${js}`,
  );
});
