// Allocation budgets (`@budget({ bytes })`): runtime enforcement in debug builds, per-task
// accounting across `await`, zero overhead in `--release` builds, peak reporting under
// `FISH_BUDGET_REPORT=1`, and compile-time validation of invalid arguments and targets.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build, checkProgram } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { removed, same, scratch, text } from "./support.fsh";

type RunResult = {
  status: i64;
  stdout: string;
  stderr: string;
};

// Builds `source` (debug or release) and runs the resulting binary with the given `envArgs`
// (passed to `env`), returning exit status, stdout, and stderr.
function compileAndRun(
  name: string,
  source: string,
  release: boolean,
  envArgs: string[],
): RunResult {
  const dir = scratch("fish-budget-");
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
    for (const w of build(cachedSession(), program, out, release))
      warnings.push(formatError(w, program, source, "warning"));
  } catch (e) {
    removed(dir);
    if (e instanceof CompileError)
      assert(false, `build ${name} failed:\n${formatError(e, program, source)}`);
    assert(
      false,
      `build ${name} failed: ${(e as { message: string }).message}`,
    );
  }
  same(warnings.join("\n"), "", `warnings building ${name}`);
  const run = spawnSync("env", [...envArgs, out]);
  const stdout = text(run.stdout);
  const stderr = text(run.stderr);
  const status = (run.status ?? -1) as i64;
  removed(dir);
  return { status, stdout, stderr };
}

function refuses(name: string, source: string, want: string): void {
  const dir = scratch("fish-budget-err-");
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
      assert(
        false,
        `${name}: unexpected error: ${(e as { message: string }).message}`,
      );
    }
  }
  const all = formatted.join("\n");
  removed(dir);
  assert(
    count > 0 && all.includes(want),
    `${name}: expected compile error containing:\n${want}\n--- got (${count} errors):\n${all}`,
  );
}

test("sync function and class method staying within @budget succeed with zero leaks", () => {
  const res = compileAndRun(
    "within_budget",
    `
@budget({ bytes: 4096 })
function smallWork(): i64 {
  let xs: i64[] = [];
  for (let i: i64 = 0; i < 10; i++) xs.push(i);
  return xs.length as i64;
}

class Worker {
  @budget({ bytes: 4096 })
  run(): i64 {
    let s = "hello" + " " + "world";
    return s.length as i64;
  }
}

@budget({ bytes: 4096 })
function nestedOuter(): i64 {
  return smallWork();
}

function main(): void {
  const a = smallWork();
  const w = new Worker();
  const b = w.run();
  const c = nestedOuter();
  console.log(\`\${a},\${b},\${c}\`);
}
main();
`,
    false,
    ["FISH_LEAKS=1"],
  );
  same(res.stderr, "", "stderr should be empty (no leaks or panics)");
  assert(res.status === 0, `expected exit 0, got ${res.status}`);
  same(res.stdout, "10,11,10\n", "stdout");
});

test("debug build panics with budget limit and allocation site when @budget is exceeded", () => {
  const res = compileAndRun(
    "exceeds_budget",
    `
@budget({ bytes: 64 })
function blowBudget(): i64 {
  let xs: i64[] = [];
  for (let i: i64 = 0; i < 64; i++) xs.push(i);
  return xs.length as i64;
}

function main(): void {
  console.log(blowBudget());
}
main();
`,
    false,
    [],
  );
  assert(res.status !== 0, `expected panic exit, got ${res.status}`);
  assert(
    res.stderr.includes("allocation budget exceeded in 'blowBudget'"),
    `expected function name in panic:\n${res.stderr}`,
  );
  assert(
    res.stderr.includes("limit 64 bytes"),
    `expected budget limit in panic:\n${res.stderr}`,
  );
  assert(
    res.stderr.includes("exceeds_budget.fsh:"),
    `expected allocation site file:line in panic:\n${res.stderr}`,
  );
});

test("async @budget counts per task across await without interference from concurrent tasks", () => {
  const res = compileAndRun(
    "async_isolated",
    `
@budget({ bytes: 4096 })
async function budgetedTask(): Promise<i64> {
  let a: i64[] = [1, 2, 3, 4];
  await yieldNow();
  let b: i64[] = [5, 6, 7, 8];
  await yieldNow();
  return (a.length + b.length) as i64;
}

async function noisyTask(): Promise<i64> {
  let big: i64[] = [];
  for (let i: i64 = 0; i < 5000; i++) big.push(i);
  await yieldNow();
  let big2: i64[] = [];
  for (let i: i64 = 0; i < 5000; i++) big2.push(i);
  return (big.length + big2.length) as i64;
}

async function main(): Promise<void> {
  const h1 = spawn(budgetedTask());
  const h2 = spawn(noisyTask());
  const r1 = await h1;
  const r2 = await h2;
  console.log(\`\${r1},\${r2}\`);
}
await main();
`,
    false,
    ["FISH_LEAKS=1"],
  );
  same(res.stderr, "", "stderr should be empty (no leaks or panics)");
  assert(res.status === 0, `expected exit 0, got ${res.status}`);
  same(res.stdout, "8,10000\n", "stdout");
});

test("async @budget panics when its own task exceeds budget across await", () => {
  const res = compileAndRun(
    "async_exceeds",
    `
@budget({ bytes: 256 })
async function overAcrossAwait(): Promise<i64> {
  let before: i64[] = [];
  for (let i: i64 = 0; i < 16; i++) before.push(i);
  await yieldNow();
  let after: i64[] = [];
  for (let i: i64 = 0; i < 64; i++) after.push(i);
  return (before.length + after.length) as i64;
}

async function main(): Promise<void> {
  const n = await overAcrossAwait();
  console.log(n);
}
await main();
`,
    false,
    [],
  );
  assert(res.status !== 0, `expected panic exit, got ${res.status}`);
  assert(
    res.stderr.includes("allocation budget exceeded in 'overAcrossAwait'"),
    `expected async function name in panic:\n${res.stderr}`,
  );
  assert(
    res.stderr.includes("limit 256 bytes"),
    `expected budget limit in panic:\n${res.stderr}`,
  );
  assert(
    res.stderr.includes("async_exceeds.fsh:"),
    `expected allocation site in panic:\n${res.stderr}`,
  );
});

test("release build has zero budget enforcement overhead and does not panic", () => {
  const res = compileAndRun(
    "release_no_panic",
    `
@budget({ bytes: 64 })
function bigInRelease(): i64 {
  let xs: i64[] = [];
  for (let i: i64 = 0; i < 128; i++) xs.push(i);
  return xs.length as i64;
}

function main(): void {
  console.log(bigInRelease());
}
main();
`,
    true,
    ["FISH_LEAKS=1", "FISH_BUDGET_REPORT=1"],
  );
  same(res.stderr, "", "release build should emit no panic or budget report");
  assert(res.status === 0, `expected exit 0, got ${res.status}`);
  same(res.stdout, "128\n", "stdout");
});

test("FISH_BUDGET_REPORT=1 reports each budgeted function peak bytes and limit", () => {
  const res = compileAndRun(
    "budget_report",
    `
@budget({ bytes: 4096 })
function tracked(): i64 {
  let xs: i64[] = [];
  for (let i: i64 = 0; i < 16; i++) xs.push(i);
  return xs.length as i64;
}

function main(): void {
  console.log(tracked());
}
main();
`,
    false,
    ["FISH_BUDGET_REPORT=1"],
  );
  assert(res.status === 0, `expected exit 0, got ${res.status}`);
  same(res.stdout, "16\n", "stdout");
  assert(
    res.stderr.includes("fish: budget tracked peak ") &&
      res.stderr.includes(" / 4096 bytes"),
    `expected peak report line in stderr, got:\n${res.stderr}`,
  );
});

test("compile errors for invalid @budget arguments and non-function targets", () => {
  refuses(
    "neg_bytes",
    `
@budget({ bytes: -1 })
function f(): void {}
`,
    "@budget",
  );
  refuses(
    "missing_bytes",
    `
@budget({})
function f(): void {}
`,
    "@budget",
  );
  refuses(
    "non_int_bytes",
    `
@budget({ bytes: "64" })
function f(): void {}
`,
    "@budget",
  );
  refuses(
    "float_bytes",
    `
@budget({ bytes: 64.5 })
function f(): void {}
`,
    "@budget",
  );
  refuses(
    "on_class",
    `
@budget({ bytes: 64 })
class C {}
`,
    "@budget",
  );
  refuses(
    "on_field",
    `
class C {
  @budget({ bytes: 64 })
  x: i64 = 0;
}
`,
    "@budget",
  );
  refuses(
    "on_type_alias",
    `
@budget({ bytes: 64 })
type T = i64;
`,
    "@budget",
  );
  refuses(
    "on_generator",
    `
@budget({ bytes: 64 })
function* gen(): Generator<i64> {
  yield 1;
}
`,
    "@budget",
  );
});

test("temporary alloc and free loop does not drain live bytes below actual usage", () => {
  const res = compileAndRun(
    "temp_churn_no_drift",
    `
@budget({ bytes: 512 })
function churnAndHold(): i64 {
  let held: i64[] = [];
  for (let i: i64 = 0; i < 40; i++) held.push(i);
  for (let j: i64 = 0; j < 200; j++) {
    let tmp = "a" + "b";
    if (tmp.length === 0) return 0;
  }
  let more: i64[] = [];
  for (let k: i64 = 0; k < 40; k++) more.push(k);
  return (held.length + more.length) as i64;
}

function main(): void {
  console.log(churnAndHold());
}
main();
`,
    false,
    [],
  );
  assert(res.status !== 0, `expected panic exit, got ${res.status}`);
  assert(
    res.stderr.includes("allocation budget exceeded in 'churnAndHold'"),
    `expected function name in panic:\n${res.stderr}`,
  );
  assert(
    res.stderr.includes("limit 512 bytes"),
    `expected budget limit in panic:\n${res.stderr}`,
  );
});

test("cancelled async @budget sub-future in Promise.race cleans up with zero leaks", () => {
  const res = compileAndRun(
    "async_race_cancel",
    `
@budget({ bytes: 4096 })
async function slowBudgeted(): Promise<i64> {
  let xs: i64[] = [1, 2, 3, 4];
  await sleep(500);
  return xs.length as i64;
}

async function fast(): Promise<i64> {
  await yieldNow();
  return 42;
}

async function main(): Promise<void> {
  const won = await Promise.race([slowBudgeted(), fast()]);
  console.log(won);
}
await main();
`,
    false,
    ["FISH_LEAKS=1", "FISH_BUDGET_REPORT=1"],
  );
  assert(res.status === 0, `expected exit 0, got ${res.status}\nstderr:\n${res.stderr}`);
  same(res.stdout, "42\n", "stdout");
  assert(
    !res.stderr.includes("fish: leaked"),
    `expected no leaks, got:\n${res.stderr}`,
  );
  assert(
    res.stderr.includes("fish: budget slowBudgeted peak ") &&
      res.stderr.includes(" / 4096 bytes"),
    `expected cancelled sub-future budget peak report, got:\n${res.stderr}`,
  );
});
