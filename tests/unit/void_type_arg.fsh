// Generic type parameters standing for `void`, inferred or explicit, across sync/async wrappers,
// std:async withTimeout, std:async_hooks AsyncLocalStorage, and std:util deprecate.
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
    dir = mkdtempSync(join(tmpdir(), "fish-void-type-arg-"));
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

test("sync and async generic wrappers with void type argument run with zero leaks", () => {
  const src = `
class MyErr extends Error {
  constructor(m: string) {
    super(m);
  }
}

function syncNamed(): void {
  console.log("syncNamed");
}

function runSync<T>(fn: () => T): T {
  const x = fn();
  let y: T = x;
  return y;
}

function runSyncThrows<T, E>(fn: () => T throws E): T throws E {
  return fn();
}

async function asyncWork(label: string): Promise<void> {
  await sleep(1);
  console.log(label);
}

async function runAsync<T>(fn: () => Promise<T>): Promise<T> {
  return await fn();
}

async function runAsyncThrows<T, E>(fn: () => Promise<T> throws E): Promise<T> throws E {
  return await fn();
}

async function holdAcrossAwait<T>(fn: () => Promise<T>): Promise<T> {
  const v: T = await fn();
  await sleep(1);
  return v;
}

async function main(): Promise<void> {
  runSync(syncNamed);
  runSync<void>(syncNamed);
  runSync(() => console.log("arrow"));
  runSyncThrows(() => {
    console.log("sync void never");
  });

  const owned = "captured " + String(7);
  runSync(move () => {
    console.log(owned);
  });

  await runAsync(() => asyncWork("async inferred"));
  await runAsync<void>(() => asyncWork("async explicit"));
  await runAsyncThrows(async () => {
    await sleep(1);
    console.log("async void never");
  });
  await holdAcrossAwait(() => asyncWork("held across await"));

  try {
    await runAsyncThrows(async (): Promise<void> throws MyErr => {
      await sleep(1);
      throw new MyErr("boom");
    });
  } catch (e) {
    console.log("caught " + e.message);
  }

  console.log(runSync(() => 42));
}
`;
  const out = runCompiled("sync_async_void", src);
  same(
    out,
    [
      "syncNamed",
      "syncNamed",
      "arrow",
      "sync void never",
      "captured 7",
      "async inferred",
      "async explicit",
      "async void never",
      "held across await",
      "caught boom",
      "42",
      "",
    ].join("\n"),
    "sync and async void generic stdout",
  );
});

test("std:async withTimeout accepts Promise<void> directly and keeps withTimeoutVoid alias", () => {
  const src = `
import { withTimeout, withTimeoutVoid, TimeoutError } from "std:async";

async function work(ms: i64): Promise<void> {
  await sleep(ms);
  console.log("work", ms);
}

async function main(): Promise<void> {
  try {
    await withTimeout(work(5), 1000);
    await withTimeout<void>(work(5), 1000);
    await withTimeout(work(300), 20);
  } catch (e) {
    console.log("timeout1", e instanceof TimeoutError);
  }
  try {
    await withTimeoutVoid(work(5), 1000);
    await withTimeoutVoid(work(300), 20);
  } catch (e) {
    console.log("timeout2", e instanceof TimeoutError);
  }
  await sleep(350);
  console.log("done");
}
`;
  const out = runCompiled("with_timeout_void", src);
  same(
    out,
    ["work 5", "work 5", "timeout1 true", "work 5", "timeout2 true", "done", ""].join("\n"),
    "withTimeout void stdout",
  );
});

test("std:async_hooks AsyncLocalStorage.run and std:util deprecate handle void via generic helpers", () => {
  const src = `
import { AsyncLocalStorage } from "std:async_hooks";
import { deprecate, deprecateVoid } from "std:util";

const storage = new AsyncLocalStorage<string>();

async function main(): Promise<void> {
  await storage.run("req-1", async () => {
    await sleep(1);
    console.log("store", storage.getStore());
  });

  const count = shared({ n: new Atomic<i64>(0) });
  const c1 = count.clone();
  const c2 = count.clone();
  const wrapped = deprecate(move () => {
    c1.n.add(1);
  }, "msg1", "DEP_VOID_1");
  const wrappedAlias = deprecateVoid(move () => {
    c2.n.add(10);
  }, "msg2", "DEP_VOID_1");
  wrapped();
  wrappedAlias();
  console.log("count", count.n.load());
}
`;
  // deprecate emits a DeprecationWarning on stderr once, so verify exit code and leak-free run directly.
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-void-std-"));
    const program = join(dir, "std_void.fsh");
    writeFileSync(program, src);
    const out = join(dir, "std_void");
    for (const w of build(cachedSession(), program, out))
      assert(false, formatError(w, program, src, "warning"));
    const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
    assert(ran.status === 0, "std_void exit code");
    const stderr = text(ran.stderr);
    assert(!stderr.includes("leak"), `unexpected leak in stderr: ${stderr}`);
    same(
      text(ran.stdout),
      ["store req-1", "count 11", ""].join("\n"),
      "std_void stdout",
    );
  } catch (e) {
    assert(false, e.message);
  }
  try {
    if (dir !== "") rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
});

test("negative: non-generic void functions and void value bindings are still rejected", () => {
  checkFails(
    `
function f(): void {
  return 42;
}
function main(): void {
  f();
}
`,
    "E0101",
    "returning i64 from void function",
  );

  checkFails(
    `
async function f(): Promise<void> {
  return 42;
}
async function main(): Promise<void> {
  await f();
}
`,
    "E0101",
    "returning i64 from async Promise<void> function",
  );

  checkFails(
    `
function syncVoid(): void {}
function run<T>(fn: () => T): T {
  return fn();
}
function main(): void {
  const x = run(syncVoid);
}
`,
    "E0118",
    "binding void result outside generic",
  );

  checkFails(
    `
async function asyncVoid(): Promise<void> {}
async function run<T>(fn: () => Promise<T>): Promise<T> {
  return await fn();
}
async function main(): Promise<void> {
  const x = await run(asyncVoid);
}
`,
    "E0305",
    "binding awaited Promise<void> outside generic",
  );
});
