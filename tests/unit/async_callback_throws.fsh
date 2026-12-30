// Error type inference for async callbacks (`fn: (...) => Promise<T> throws E`):
// arrow returning a throwing Promise, named async function, async arrow (inferred and
// explicit throws), boxed callable variables, non-throwing async callbacks (E = never),
// callbacks with arguments, and mixed throwing/non-throwing callbacks sharing E.
import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { analyze } from "../../src/analysis.fsh";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { same, text } from "./support.fsh";

function runCompiled(name: string, src: string): string {
  let dir = "";
  let stdout = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-async-cb-throws-"));
    const program = join(dir, `${name}.fsh`);
    writeFileSync(program, src);
    const out = join(dir, name);
    let warnings: string[] = [];
    try {
      for (const w of build(cachedSession(), program, out))
        warnings.push(formatError(w, program, src, "warning"));
    } catch (e) {
      if (e instanceof CompileError)
        assert(false, formatError(e, program, src));
      else assert(false, e.message);
    }
    same(warnings.join("\n"), "", `${name} warnings`);
    const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
    same(text(ran.stderr), "", `${name} stderr`);
    assert(ran.status === 0, `${name} exit code`);
    stdout = text(ran.stdout);
  } catch (e) {
    assert(false, e.message);
  }
  try {
    if (dir !== "") rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
  return stdout;
}

function checkFails(src: string, expectedCode: string, what: string): void {
  let code = "";
  try {
    analyze(cachedSession(), src, "test.fsh");
  } catch (e) {
    if (e instanceof CompileError) code = e.code;
    else assert(false, `${what}: unexpected error ${e.message}`);
  }
  same(code, expectedCode, what);
}

test("infers E from arrow calling async fn, named async fn, and async arrows", () => {
  const src = `
class MyErr {
  msg: string;
  constructor(msg: string) {
    this.msg = msg;
  }
}

class OtherErr {
  code: i64;
  constructor(code: i64) {
    this.code = code;
  }
}

async function retry<T, E>(
  fn: () => Promise<T> throws E,
  times: i64,
): Promise<T> throws E {
  let i: i64 = 0;
  while (true) {
    try {
      return await fn();
    } catch (e) {
      i += 1;
      if (i >= times) throw e;
    }
  }
}

async function job(): Promise<i64> throws MyErr {
  throw new MyErr("boom");
}

async function otherJob(): Promise<i64> throws OtherErr {
  throw new OtherErr(7);
}

async function main(): Promise<void> {
  // 1. Arrow calling a throwing async function (expression and block body)
  try {
    await retry(() => job(), 2);
  } catch (e) {
    console.log("arrow:" + e.msg);
  }
  try {
    await retry(() => {
      return job();
    }, 2);
  } catch (e) {
    console.log("block:" + e.msg);
  }

  // 2. Named async function passed directly
  try {
    await retry(job, 2);
  } catch (e) {
    console.log("named:" + e.msg);
  }

  // 3. Async arrow with inferred throws
  try {
    await retry(async () => {
      return await job();
    }, 2);
  } catch (e) {
    console.log("async-inferred:" + e.msg);
  }

  // 4. Async arrow throwing directly
  try {
    await retry(async () => {
      throw new MyErr("direct");
    }, 2);
  } catch (e) {
    console.log("async-direct:" + e.msg);
  }

  // 5. Async arrow with explicit Promise<T> throws MyErr
  try {
    await retry(async (): Promise<i64> throws MyErr => {
      return await job();
    }, 2);
  } catch (e) {
    console.log("async-explicit:" + e.msg);
  }

  // 6. Async arrow with union of thrown errors
  try {
    await retry(async () => {
      if (false) return await job();
      return await otherJob();
    }, 2);
  } catch (e) {
    if (e instanceof MyErr) console.log("union:" + e.msg);
    else console.log("union:" + String(e.code));
  }
}
`;
  const out = runCompiled("throwing", src);
  same(
    out,
    [
      "arrow:boom",
      "block:boom",
      "named:boom",
      "async-inferred:boom",
      "async-direct:direct",
      "async-explicit:boom",
      "union:7",
      "",
    ].join("\n"),
    "throwing callbacks output",
  );
});

test("infers E = never for non-throwing async callbacks and handles boxed callables and args", () => {
  const src = `
class MyErr {
  msg: string;
  constructor(msg: string) {
    this.msg = msg;
  }
}

async function retry<T, E>(
  fn: () => Promise<T> throws E,
  times: i64,
): Promise<T> throws E {
  let i: i64 = 0;
  while (true) {
    try {
      return await fn();
    } catch (e) {
      i += 1;
      if (i >= times) throw e;
    }
  }
}

async function applyAsync<A, T, E>(
  x: A,
  fn: (a: A) => Promise<T> throws E,
): Promise<T> throws E {
  return await fn(x);
}

async function both<T, E>(
  first: () => Promise<T> throws E,
  second: () => Promise<T> throws E,
): Promise<T> throws E {
  const _a = await first();
  const b = await second();
  return b;
}

async function okJob(): Promise<i64> {
  return 42;
}

async function failJob(): Promise<i64> throws MyErr {
  throw new MyErr("boxed");
}

async function checkPos(x: i64): Promise<i64> throws MyErr {
  if (x < 0) throw new MyErr("neg");
  return x * 2;
}

async function doubleOk(x: i64): Promise<i64> {
  return x * 2;
}

async function main(): Promise<void> {
  // Non-throwing async callbacks infer E = never (no try/catch needed)
  const a = await retry(() => okJob(), 2);
  const b = await retry(okJob, 2);
  const c = await retry(async () => 99, 2);
  console.log(a, b, c);

  // Boxed function-typed variables (both throwing and non-throwing)
  const fThrow: () => Promise<i64> throws MyErr = failJob;
  try {
    await retry(fThrow, 2);
  } catch (e) {
    console.log("boxed-throw:" + e.msg);
  }
  const fOk: () => Promise<i64> = okJob;
  const d = await retry(fOk, 2);
  console.log("boxed-ok:" + String(d));

  // Callbacks with arguments
  try {
    await applyAsync(-3, (x) => checkPos(x));
  } catch (e) {
    console.log("arg-arrow:" + e.msg);
  }
  try {
    await applyAsync(-3, checkPos);
  } catch (e) {
    console.log("arg-named:" + e.msg);
  }
  try {
    await applyAsync(-3, async (x) => {
      return await checkPos(x);
    });
  } catch (e) {
    console.log("arg-async:" + e.msg);
  }
  const eVal = await applyAsync(5, doubleOk);
  const fVal = await applyAsync(6, async (x) => x + 1);
  console.log(eVal, fVal);

  // Mixed non-throwing and throwing callbacks sharing E
  try {
    await both(async () => 1, async () => await failJob());
  } catch (e) {
    console.log("mixed-1:" + e.msg);
  }
  try {
    await both(async () => await failJob(), async () => 1);
  } catch (e) {
    console.log("mixed-2:" + e.msg);
  }
  const gVal = await both(async () => 1, async () => 2);
  console.log("mixed-ok:" + String(gVal));
}
`;
  const out = runCompiled("non_throwing_and_boxed", src);
  same(
    out,
    [
      "42 42 99",
      "boxed-throw:boxed",
      "boxed-ok:42",
      "arg-arrow:neg",
      "arg-named:neg",
      "arg-async:neg",
      "10 7",
      "mixed-1:boxed",
      "mixed-2:boxed",
      "mixed-ok:2",
      "",
    ].join("\n"),
    "non-throwing, boxed, arg, and mixed callbacks output",
  );
});

test("inferred async callback error must still be caught or declared", () => {
  const src = `
class MyErr {
  msg: string;
  constructor(msg: string) {
    this.msg = msg;
  }
}

async function retry<T, E>(fn: () => Promise<T> throws E): Promise<T> throws E {
  return await fn();
}

async function job(): Promise<i64> throws MyErr {
  throw new MyErr("boom");
}

async function main(): Promise<void> {
  await retry(() => job());
}
`;
  checkFails(src, "E0602", "unhandled inferred error from async callback");
});

test("recover with non-throwing first callback and error handler using E", () => {
  const src = `
class MyErr {
  msg: string;
  constructor(msg: string) {
    this.msg = msg;
  }
}

async function recover<T, E>(
  first: () => Promise<T> throws E,
  onError: (e: E) => Promise<T>,
): Promise<T> {
  try {
    return await first();
  } catch (e) {
    return await onError(e);
  }
}

async function failJob(): Promise<i64> throws MyErr {
  throw new MyErr("recovered");
}

async function main(): Promise<void> {
  const a = await recover(async () => 1, async (_e) => 2);
  const b = await recover(
    async () => await failJob(),
    async (e) => {
      console.log(e.msg);
      return 3;
    },
  );
  console.log(a, b);
}
`;
  const out = runCompiled("recover_callback", src);
  same(out, "recovered\n1 3\n", "recover callback output");
});

test("explicit never rejects throwing async callback and mismatched Promise throws is rejected", () => {
  const explicitNever = `
class MyErr {
  msg: string;
  constructor(msg: string) {
    this.msg = msg;
  }
}

async function retry<T, E>(fn: () => Promise<T> throws E): Promise<T> throws E {
  return await fn();
}

async function main(): Promise<void> {
  await retry<i64, never>(async () => {
    throw new MyErr("nope");
  });
}
`;
  checkFails(
    explicitNever,
    "E0602",
    "explicit <i64, never> rejects throwing async callback",
  );

  const mismatchedThrows = `
class Err1 {
  a: i64;
  constructor(a: i64) {
    this.a = a;
  }
}

class Err2 {
  b: i64;
  constructor(b: i64) {
    this.b = b;
  }
}

async function take(fn: () => Promise<i64> throws Err2): Promise<i64> throws Err2 {
  return await fn();
}

async function fail1(): Promise<i64> throws Err1 {
  throw new Err1(1);
}

async function main(): Promise<void> {
  const f1: () => Promise<i64> throws Err1 = fail1;
  try {
    await take(f1);
  } catch (_e) {}
}
`;
  checkFails(
    mismatchedThrows,
    "E0101",
    "Promise<T> throws Err1 rejected where Promise<T> throws Err2 is expected",
  );
});
