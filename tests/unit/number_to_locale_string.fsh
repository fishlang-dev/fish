// Number.prototype.toLocaleString(locale?, options?) on integers and floats through
// Intl.NumberFormat: en-US parity with Bun, no-locale English default, currency/percent/digit
// options, unsupported locale panics, and compile-time checks.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build, checkProgram } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { removed, same, scratch, text } from "./support.fsh";

function runClean(name: string, source: string, wantStdout: string): void {
  const dir = scratch("fish-num-locale-");
  const program = join(dir, `${name}.fsh`);
  const out = join(dir, name);
  try {
    writeFileSync(program, source);
  } catch (e) {
    removed(dir);
    assert(false, `can't write ${program}: ${e.message}`);
  }
  let warnings: string[] = [];
  try {
    for (const w of build(cachedSession(), program, out))
      warnings.push(formatError(w, program, source, "warning"));
  } catch (e) {
    removed(dir);
    if (e instanceof CompileError)
      assert(false, `build ${name} failed:\n${formatError(e, program, source)}`);
    assert(false, `build ${name} failed: ${(e as { message: string }).message}`);
  }
  same(warnings.join("\n"), "", `warnings building ${name}`);
  const run = spawnSync("env", ["FISH_LEAKS=1", out]);
  const stdout = text(run.stdout);
  const stderr = text(run.stderr);
  const status = run.status ?? -1;
  removed(dir);
  same(stderr, "", `${name} stderr (leaks or panics)`);
  assert(status === 0, `${name} exited with ${status}\nstdout:\n${stdout}`);
  same(stdout, wantStdout, `${name} stdout`);
}

function runPanics(name: string, source: string, wantPanic: string): void {
  const dir = scratch("fish-num-locale-panic-");
  const program = join(dir, `${name}.fsh`);
  const out = join(dir, name);
  try {
    writeFileSync(program, source);
  } catch (e) {
    removed(dir);
    assert(false, `can't write ${program}: ${e.message}`);
  }
  try {
    build(cachedSession(), program, out);
  } catch (e) {
    removed(dir);
    if (e instanceof CompileError)
      assert(false, `build ${name} failed:\n${formatError(e, program, source)}`);
    assert(false, `build ${name} failed: ${(e as { message: string }).message}`);
  }
  const run = spawnSync(out, []);
  const stderr = text(run.stderr);
  const status = run.status ?? 0;
  removed(dir);
  assert(status !== 0, `${name}: expected panic, exited 0`);
  assert(
    stderr.includes(wantPanic),
    `${name}: expected panic containing:\n${wantPanic}\n--- got stderr:\n${stderr}`,
  );
}

function refuses(name: string, source: string, want: string): void {
  const dir = scratch("fish-num-locale-err-");
  const program = join(dir, `${name}.fsh`);
  try {
    writeFileSync(program, source);
  } catch (e) {
    removed(dir);
    assert(false, `can't write ${program}: ${e.message}`);
  }
  let formatted: string[] = [];
  let count: usize = 0;
  try {
    const errors = checkProgram(cachedSession(), program);
    count = errors.length;
    for (const e of errors) formatted.push(formatError(e, program, source));
  } catch (e) {
    if (e instanceof CompileError) {
      count = 1;
      formatted.push(formatError(e, program, source));
    } else {
      removed(dir);
      assert(false, `${name}: unexpected error: ${(e as { message: string }).message}`);
    }
  }
  const all = formatted.join("\n");
  removed(dir);
  assert(
    count > 0 && all.includes(want),
    `${name}: expected compile error containing:\n${want}\n--- got (${count} errors):\n${all}`,
  );
}

test("toLocaleString on all integer and float types with default English locale", () => {
  runClean(
    "all_numeric_types",
    `function fmtRef(r: Ref<f64>, n: Ref<i64>): string {
  return r.toLocaleString() + " | " + n.toLocaleString();
}

function main(): void {
  const a: i8 = -128;
  const b: i16 = -12345;
  const c: i32 = 1234567;
  const d: i64 = -9007199254740991;
  const e: isize = 42000;
  const f: i128 = 1000000;
  const g: u8 = 255;
  const h: u16 = 65535;
  const i: u32 = 4000000;
  const j: u64 = 9007199254740991;
  const k: usize = 9999;
  const l: u128 = 2500000;
  const m: f32 = 1234.5;
  const n: f64 = -1234567.891;
  console.log((0).toLocaleString(), (-0.0).toLocaleString(), (42).toLocaleString());
  console.log(a.toLocaleString(), b.toLocaleString(), c.toLocaleString());
  console.log(d.toLocaleString(), e.toLocaleString(), f.toLocaleString());
  console.log(g.toLocaleString(), h.toLocaleString(), i.toLocaleString());
  console.log(j.toLocaleString(), k.toLocaleString(), l.toLocaleString());
  console.log(m.toLocaleString(), n.toLocaleString());
  console.log(Number.NaN.toLocaleString(), Number.POSITIVE_INFINITY.toLocaleString(), Number.NEGATIVE_INFINITY.toLocaleString());
  console.log(fmtRef(n, c as i64));
}
`,
    [
      "0 -0 42",
      "-128 -12,345 1,234,567",
      "-9,007,199,254,740,991 42,000 1,000,000",
      "255 65,535 4,000,000",
      "9,007,199,254,740,991 9,999 2,500,000",
      "1,234.5 -1,234,567.891",
      "NaN ∞ -∞",
      "-1,234,567.891 | 1,234,567",
      "",
    ].join("\n"),
  );
});

test("toLocaleString with en-US, currency, percent, and digit options matching Bun", () => {
  runClean(
    "options_en_us",
    `function main(): void {
  console.log((1234.5).toLocaleString("en-US"));
  console.log((1234.5).toLocaleString("en-US", { style: "currency", currency: "USD" }));
  console.log((-0.005).toLocaleString("en-US", { style: "currency", currency: "EUR" }));
  console.log((1234.5).toLocaleString("en-US", { style: "currency", currency: "JPY" }));
  console.log((1).toLocaleString("en-US", { style: "currency", currency: "CHF" }));
  console.log((1).toLocaleString("en-US", { style: "currency", currency: "USD", currencyDisplay: "code" }));
  console.log((1).toLocaleString("en-US", { style: "currency", currency: "BHD" }));
  console.log((1.5).toLocaleString("en-US", { style: "currency", currency: "USD", minimumFractionDigits: 0 }));
  console.log((0.256).toLocaleString(undefined, { style: "percent" }));
  console.log((-0.5).toLocaleString("en-US", { style: "percent", minimumFractionDigits: 1 }));
  console.log((1234.5).toLocaleString("en-US", { useGrouping: false }));
  console.log((5).toLocaleString("en-US", { minimumIntegerDigits: 3 }));
  console.log((1.005).toLocaleString("en", { maximumFractionDigits: 2 }));
  console.log((12.3).toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 }));
  console.log((99.999).toLocaleString(["en-US", "de"], { minimumFractionDigits: 2 }));
  const opts: Intl.NumberFormatOptions = { style: "currency", currency: "USD" };
  console.log((2500).toLocaleString("en-US", opts));
}
`,
    [
      "1,234.5",
      "$1,234.50",
      "-€0.01",
      "¥1,235",
      "CHF\u00a01.00",
      "USD\u00a01.00",
      "BHD\u00a01.000",
      "$1.5",
      "26%",
      "-50.0%",
      "1234.5",
      "005",
      "1.01",
      "12.30",
      "99.999",
      "$2,500.00",
      "",
    ].join("\n"),
  );
});

test("toLocaleString works alongside a user-defined Intl namespace", () => {
  runClean(
    "own_intl_namespace",
    `namespace Intl {
  export class NumberFormat {
    format(_n: f64): string {
      return "mine";
    }
  }
}

function main(): void {
  console.log(new Intl.NumberFormat().format(1));
  console.log((1234567).toLocaleString("en-US"));
}
`,
    "mine\n1,234,567\n",
  );
});

test("toLocaleString refuses unsupported locales and invalid digit options as Intl.NumberFormat does", () => {
  runPanics(
    "other_locale_string",
    `function main(): void {
  console.log((1).toLocaleString("de-DE"));
}
`,
    'Intl.NumberFormat formats English only, "en" or "en-US"; "de-DE" isn\'t supported',
  );
  runPanics(
    "other_locale_array",
    `function main(): void {
  console.log((1).toLocaleString(["fr-FR"]));
}
`,
    'Intl.NumberFormat formats English only, "en" or "en-US"; "fr-FR" isn\'t supported',
  );
  runPanics(
    "digit_range",
    `function main(): void {
  console.log((1).toLocaleString("en", { minimumFractionDigits: 3, maximumFractionDigits: 1 }));
}
`,
    "Intl.NumberFormat's minimumFractionDigits 3 is more than its maximumFractionDigits 1",
  );
});

test("toLocaleString compile-time argument and optional-chain checks", () => {
  refuses(
    "too_many_args",
    `function main(): void {
  console.log((1).toLocaleString("en-US", {}, "extra"));
}
`,
    "'toLocaleString' takes an optional locale",
  );
  refuses(
    "type_args",
    `function main(): void {
  console.log((1).toLocaleString<string>());
}
`,
    "takes no type argument",
  );
  refuses(
    "optional_chain",
    `function main(): void {
  const x: Option<i64> = 1;
  console.log(x?.toLocaleString());
}
`,
    "'toLocaleString' can't be called through an optional chain yet",
  );
});
