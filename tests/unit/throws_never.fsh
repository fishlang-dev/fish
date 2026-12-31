// Error type inference for non-throwing sync and async callbacks (`E = never`) and
// `throws never` normalization to non-throwing functions.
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
    dir = mkdtempSync(join(tmpdir(), "fish-throws-never-"));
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

test("sync generic infers E = never for non-throwing callbacks and runs natively", () => {
  const src = `
class MyErr {
  msg: string;
  constructor(msg: string) {
    this.msg = msg;
  }
}

function run<T, E>(fn: () => T throws E): T throws E {
  return fn();
}

function apply<A, T, E>(x: A, fn: (a: A) => T throws E): T throws E {
  return fn(x);
}

function recover<T, E>(fn: () => T throws E, onError: (e: E) => T): T {
  let ran: i64 = 0;
  try {
    return fn();
  } catch (e) {
    return onError(e);
  } finally {
    ran += 1;
    if (ran === 0) console.log("unreachable");
  }
}

function plain(): i64 {
  return 10;
}

function doubleIt(x: i64): i64 {
  return x * 2;
}

function failIo(): i64 throws MyErr {
  throw new MyErr("disk");
}

function callerWithThrows(fail: boolean): i64 throws MyErr {
  const a = run(() => 7);
  if (fail) throw new MyErr("cond");
  return a + 1;
}

function main(): void {
  const a = run(() => 42);
  const b = run(plain);
  const boxed: () => i64 = plain;
  const c = run(boxed);
  const d = apply(5, (x) => x + 3);
  const e = apply(6, doubleIt);
  const f = recover(() => 99, (_err) => 0);
  const g = recover(() => failIo(), (err) => {
    console.log("recovered:" + err.msg);
    return 100;
  });
  let h: i64 = -1;
  try {
    h = callerWithThrows(false);
  } catch (_err) {
    console.log("unexpected");
  }
  console.log(a, b, c, d, e, f, g, h);
}
`;
  const out = runCompiled("sync_infer_never", src);
  same(
    out,
    ["recovered:disk", "42 10 10 8 12 99 100 8", ""].join("\n"),
    "sync infer never output",
  );
});

test("async generic infers E = never for non-throwing async callbacks", () => {
  const src = `
async function runAsync<T, E>(fn: () => Promise<T> throws E): Promise<T> throws E {
  return await fn();
}

async function plainAsync(): Promise<i64> {
  return 21;
}

async function main(): Promise<void> {
  const a = await runAsync(async () => 42);
  const b = await runAsync(plainAsync);
  const c = await runAsync(() => plainAsync());
  console.log(a, b, c);
}
`;
  const out = runCompiled("async_infer_never", src);
  same(out, "42 21 21\n", "async infer never output");
});

test("explicit throws never on sync, async, type args, arrows, and interface impls", () => {
  const src = `
interface Worker {
  work(): i64;
}

class PureWorker {
  work(): i64 throws never {
    return 11;
  }
}

function exactSync(): i64 throws never {
  return 33;
}

async function exactAsync(): Promise<i64> throws never {
  return 44;
}

function run<T, E>(fn: () => T throws E): T throws E {
  return fn();
}

async function runAsync<T, E>(fn: () => Promise<T> throws E): Promise<T> throws E {
  return await fn();
}

function useWorker(w: Worker): i64 {
  return w.work();
}

async function main(): Promise<void> {
  const a = exactSync();
  const b = await exactAsync();
  const c = run<i64, never>(() => 55);
  const d = await runAsync<i64, never>(async () => 66);
  const arrow: () => i64 = (): i64 throws never => 77;
  const e = arrow();
  const w = new PureWorker();
  const f = useWorker(w);
  console.log(a, b, c, d, e, f);
}
`;
  const out = runCompiled("explicit_throws_never", src);
  same(out, "33 44 55 66 77 11\n", "explicit throws never output");
});

test("mixed throwing and non-throwing callbacks simplify never | MyErr to MyErr", () => {
  const src = `
class MyErr {
  msg: string;
  constructor(msg: string) {
    this.msg = msg;
  }
}

function bothSync<T, E>(
  a: () => T throws E,
  b: () => T throws E,
): T throws E {
  const _x = a();
  return b();
}

async function bothAsync<T, E>(
  a: () => Promise<T> throws E,
  b: () => Promise<T> throws E,
): Promise<T> throws E {
  const _x = await a();
  return await b();
}

function failSync(): i64 throws MyErr {
  throw new MyErr("sync-io");
}

async function failAsync(): Promise<i64> throws MyErr {
  throw new MyErr("async-io");
}

async function main(): Promise<void> {
  try {
    bothSync(() => 1, () => failSync());
  } catch (e) {
    console.log("s1:" + e.msg);
  }
  try {
    bothSync(() => failSync(), () => 1);
  } catch (e) {
    console.log("s2:" + e.msg);
  }
  const s3 = bothSync(() => 1, () => 2);
  console.log("s3:" + String(s3));

  try {
    await bothAsync(async () => 1, async () => await failAsync());
  } catch (e) {
    console.log("a1:" + e.msg);
  }
  try {
    await bothAsync(async () => await failAsync(), async () => 1);
  } catch (e) {
    console.log("a2:" + e.msg);
  }
  const a3 = await bothAsync(async () => 1, async () => 2);
  console.log("a3:" + String(a3));
}
`;
  const out = runCompiled("mixed_never_and_error", src);
  same(
    out,
    [
      "s1:sync-io",
      "s2:sync-io",
      "s3:2",
      "a1:async-io",
      "a2:async-io",
      "a3:2",
      "",
    ].join("\n"),
    "mixed never and MyErr output",
  );
});

test("throwing inside throws never or passing throwing callback to explicit never is refused with E0602", () => {
  const throwInSyncNever = `
class MyErr {
  msg: string;
  constructor(msg: string) {
    this.msg = msg;
  }
}

function bad(): i64 throws never {
  throw new MyErr("nope");
}

function main(): void {
  bad();
}
`;
  checkFails(
    throwInSyncNever,
    "E0602",
    "throwing inside sync throws never function",
  );

  const throwInAsyncNever = `
class MyErr {
  msg: string;
  constructor(msg: string) {
    this.msg = msg;
  }
}

async function badAsync(): Promise<i64> throws never {
  throw new MyErr("nope");
}

async function main(): Promise<void> {
  await badAsync();
}
`;
  checkFails(
    throwInAsyncNever,
    "E0602",
    "throwing inside async throws never function",
  );

  const explicitSyncNeverRejectsThrow = `
class MyErr {
  msg: string;
  constructor(msg: string) {
    this.msg = msg;
  }
}

function run<T, E>(fn: () => T throws E): T throws E {
  return fn();
}

function main(): void {
  run<i64, never>(() => {
    throw new MyErr("nope");
  });
}
`;
  checkFails(
    explicitSyncNeverRejectsThrow,
    "E0602",
    "explicit <i64, never> rejects throwing sync callback",
  );

  const unhandledSyncError = `
class MyErr {
  msg: string;
  constructor(msg: string) {
    this.msg = msg;
  }
}

function run<T, E>(fn: () => T throws E): T throws E {
  return fn();
}

function failIo(): i64 throws MyErr {
  throw new MyErr("boom");
}

function main(): void {
  run(() => failIo());
}
`;
  checkFails(
    unhandledSyncError,
    "E0602",
    "unhandled inferred error from sync callback",
  );
});
