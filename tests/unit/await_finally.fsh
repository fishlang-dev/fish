import { spawnSync } from "std:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build, checkProgram } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { same } from "./support.fsh";

function text(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

function runProgram(name: string, src: string, expectedStdout: string): void {
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-await-finally-"));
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
    same(warnings.join("\n"), "", `${name}: warnings`);
    const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
    same(text(ran.stderr), "", `${name}: stderr`);
    same(text(ran.stdout), expectedStdout, `${name}: stdout`);
  } catch (e) {
    assert(false, `${name}: ${e.message}`);
  }
  try {
    if (dir !== "") rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
}

function expectCheckError(
  name: string,
  src: string,
  substrings: string[],
): void {
  let dir = "";
  let caught = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-await-finally-err-"));
    const program = join(dir, `${name}.fsh`);
    writeFileSync(program, src);
    try {
      checkProgram(cachedSession(), program);
    } catch (e) {
      if (e instanceof CompileError) caught = e.message;
      else caught = e.message;
    }
  } catch (e) {
    assert(false, `${name}: setup failed: ${e.message}`);
  }
  try {
    if (dir !== "") rmSync(dir, { recursive: true, force: true });
  } catch (_e) {}
  assert(caught !== "", `${name}: expected compile error, but check succeeded`);
  for (const sub of substrings) {
    assert(
      caught.includes(sub),
      `${name}: expected error containing '${sub}', got: ${caught}`,
    );
  }
}

test("await in finally on normal exit, return, and return override", () => {
  runProgram(
    "await_finally_normal_and_return",
    `
async function step(log: Mut<string[]>, tag: string): Promise<void> {
  log.push(\`start:\${tag}\`);
  await sleep(1);
  log.push(\`end:\${tag}\`);
}

async function normalExit(log: Mut<string[]>): Promise<void> {
  try {
    log.push("try");
    await step(log, "work");
  } finally {
    await step(log, "fin");
  }
  log.push("after");
}

async function returnSaved(log: Mut<string[]>): Promise<string> {
  let label = "before";
  try {
    label = "computed";
    return \`val:\${label}\`;
  } finally {
    label = "mutated";
    await step(log, "ret-fin");
    log.push(\`label:\${label}\`);
  }
}

async function returnOverridden(log: Mut<string[]>): Promise<string> {
  try {
    return \`old-\${log.length}\`;
  } finally {
    await step(log, "override-fin");
    return "from-finally";
  }
}

async function main(): Promise<void> {
  let log: string[] = [];
  await normalExit(log);
  const r1 = await returnSaved(log);
  const r2 = await returnOverridden(log);
  console.log(\`r1:\${r1}\`);
  console.log(\`r2:\${r2}\`);
  console.log(\`log:\${log.join("|")}\`);
}
`,
    "r1:val:computed\n" +
      "r2:from-finally\n" +
      "log:try|start:work|end:work|start:fin|end:fin|after|start:ret-fin|end:ret-fin|label:mutated|start:override-fin|end:override-fin\n",
  );
});

test("await in finally on throw, catch/rethrow, and override", () => {
  runProgram(
    "await_finally_throw",
    `
class Boom {
  msg: string;
  constructor(msg: string) {
    this.msg = msg;
  }
}

async function step(log: Mut<string[]>, tag: string): Promise<void> {
  log.push(tag);
  await sleep(1);
}

async function rethrowThroughFinally(log: Mut<string[]>): Promise<string> throws Boom {
  try {
    await step(log, "try");
    throw new Boom("orig");
  } finally {
    await step(log, "fin-rethrow");
  }
}

async function catchAndFinally(log: Mut<string[]>): Promise<string> throws Boom {
  try {
    throw new Boom("first");
  } catch (e) {
    await step(log, \`catch:\${e.msg}\`);
    throw new Boom("second");
  } finally {
    await step(log, "fin-after-catch");
  }
}

async function overrideWithThrow(log: Mut<string[]>): Promise<string> throws Boom {
  try {
    throw new Boom("masked");
  } finally {
    await step(log, "fin-new-throw");
    throw new Boom("replacement");
  }
}

async function overrideThrowWithReturn(log: Mut<string[]>): Promise<string> throws Boom {
  try {
    throw new Boom("swallowed");
  } finally {
    await step(log, "fin-swallow");
    return "recovered";
  }
}

async function main(): Promise<void> {
  let log: string[] = [];

  try {
    await rethrowThroughFinally(log);
  } catch (e) {
    log.push(\`caught1:\${e.msg}\`);
  }

  try {
    await catchAndFinally(log);
  } catch (e) {
    log.push(\`caught2:\${e.msg}\`);
  }

  try {
    await overrideWithThrow(log);
  } catch (e) {
    log.push(\`caught3:\${e.msg}\`);
  }

  try {
    const r = await overrideThrowWithReturn(log);
    log.push(\`res4:\${r}\`);
  } catch (e) {
    log.push(\`caught4:\${e.msg}\`);
  }

  console.log(log.join("|"));
}
`,
    "try|fin-rethrow|caught1:orig|catch:first|fin-after-catch|caught2:second|fin-new-throw|caught3:replacement|fin-swallow|res4:recovered\n",
  );
});

test("await in finally on break, continue, and labeled loops", () => {
  runProgram(
    "await_finally_break_continue",
    `
async function note(log: Mut<string[]>, tag: string): Promise<void> {
  await sleep(1);
  log.push(tag);
}

async function main(): Promise<void> {
  let log: string[] = [];
  for (let i = 0; i < 4; i++) {
    try {
      log.push(\`i:\${i}\`);
      if (i === 1) continue;
      if (i === 2) break;
      log.push(\`body:\${i}\`);
    } finally {
      await note(log, \`fin:\${i}\`);
    }
  }

  outer: for (let r = 0; r < 3; r++) {
    for (let c = 0; c < 3; c++) {
      try {
        if (r === 0 && c === 1) continue outer;
        if (r === 1 && c === 0) break outer;
        log.push(\`\${r}-\${c}\`);
      } finally {
        await note(log, \`lf:\${r}-\${c}\`);
      }
    }
  }

  console.log(log.join("|"));
}
`,
    "i:0|body:0|fin:0|i:1|fin:1|i:2|fin:2|0-0|lf:0-0|lf:0-1|lf:1-0\n",
  );
});

test("nested try/finally with await", () => {
  runProgram(
    "await_finally_nested",
    `
async function note(log: Mut<string[]>, tag: string): Promise<void> {
  await sleep(1);
  log.push(tag);
}

async function nestedReturn(log: Mut<string[]>): Promise<string> {
  try {
    try {
      log.push("inner-try");
      return "kept";
    } finally {
      await note(log, "inner-fin");
    }
  } finally {
    try {
      await note(log, "outer-fin-try");
    } finally {
      await note(log, "outer-fin-fin");
    }
  }
}

async function main(): Promise<void> {
  let log: string[] = [];
  const v = await nestedReturn(log);
  console.log(\`v:\${v}\`);
  console.log(log.join("|"));
}
`,
    "v:kept\ninner-try|inner-fin|outer-fin-try|outer-fin-fin\n",
  );
});

test("for await inside try/finally and inside finally", () => {
  runProgram(
    "for_await_in_try_finally",
    `
class Err {
  msg: string;
  constructor(msg: string) {
    this.msg = msg;
  }
}

async function note(log: Mut<string[]>, tag: string): Promise<void> {
  await sleep(1);
  log.push(tag);
}

async function* gen(log: Mut<string[]>, tag: string): AsyncGenerator<i64> {
  try {
    await sleep(1);
    yield 1;
    await sleep(1);
    yield 2;
    await sleep(1);
    yield 3;
  } finally {
    await note(log, \`gen-fin:\${tag}\`);
  }
}

async function runBreak(log: Mut<string[]>): Promise<void> {
  try {
    for await (const x of gen(log, "brk")) {
      await note(log, \`item:\${x}\`);
      if (x === 2) break;
    }
  } finally {
    await note(log, "try-fin:brk");
  }
}

async function runReturn(log: Mut<string[]>): Promise<string> {
  try {
    for await (const x of gen(log, "ret")) {
      log.push(\`r:\${x}\`);
      if (x === 1) return "early";
    }
    return "late";
  } finally {
    await note(log, "try-fin:ret");
  }
}

async function runThrow(log: Mut<string[]>): Promise<void> throws Err {
  try {
    for await (const x of gen(log, "thr")) {
      log.push(\`t:\${x}\`);
      if (x === 1) throw new Err("boom");
    }
  } finally {
    for await (const y of gen(log, "in-fin")) {
      log.push(\`fy:\${y}\`);
      if (y === 1) break;
    }
  }
}

async function main(): Promise<void> {
  let log: string[] = [];
  await runBreak(log);
  const r = await runReturn(log);
  log.push(\`ret:\${r}\`);
  try {
    await runThrow(log);
  } catch (e) {
    log.push(\`err:\${e.msg}\`);
  }
  console.log(log.join("|"));
}
`,
    "item:1|item:2|gen-fin:brk|try-fin:brk|r:1|gen-fin:ret|try-fin:ret|ret:early|t:1|gen-fin:thr|fy:1|gen-fin:in-fin|err:boom\n",
  );
});

test("cancelled future skips async finally while running sync finally and Symbol.dispose", () => {
  runProgram(
    "await_finally_cancelled",
    `
class Guard {
  log: Mut<string[]>;
  tag: string;
  constructor(log: Mut<string[]>, tag: string) {
    this.log = log;
    this.tag = tag;
  }
  [Symbol.dispose](): void {
    this.log.push(\`dispose:\${this.tag}\`);
  }
}

async function slowWorker(log: Mut<string[]>): Promise<void> {
  try {
    try {
      const g = new Guard(log, "inner");
      log.push("worker-start");
      await sleep(500);
      log.push(\`unreachable:\${g.tag}\`);
    } finally {
      log.push("async-fin-should-skip");
      await sleep(5);
    }
  } finally {
    log.push("outer-sync-fin");
  }
}

async function fast(): Promise<void> {
  await sleep(10);
}

async function main(): Promise<void> {
  let log: string[] = [];
  await Promise.race([slowWorker(log), fast()]);
  console.log(log.join("|"));
}
`,
    "worker-start|dispose:inner|outer-sync-fin\n",
  );
});

test("borrow and move checking across await in finally", () => {
  expectCheckError(
    "borrow_temp_in_finally_await",
    `
class Box {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
}
async function readBox(b: Ref<Box>): Promise<i64> {
  await sleep(1);
  return b.v;
}
async function main(): Promise<void> {
  try {
    await sleep(1);
  } finally {
    const x = await readBox(new Box(1));
    console.log(x);
  }
}
`,
    ["the awaited Promise would keep borrowing this temporary"],
  );

  expectCheckError(
    "move_before_throw_used_in_finally_await",
    `
class Item {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
}
function take(x: Item): void {
  console.log(x.v);
}
async function fail(): Promise<void> throws i64 {
  await sleep(1);
  throw 1;
}
async function useItem(x: Ref<Item>): Promise<void> {
  await sleep(1);
  console.log(x.v);
}
async function main(): Promise<void> throws i64 {
  let x = new Item(7);
  try {
    take(x);
    await fail();
    x = new Item(9);
  } finally {
    await useItem(x);
  }
}
`,
    ["was moved"],
  );

  expectCheckError(
    "mutate_while_borrowed_across_finally_await",
    `
class Box {
  v: i64;
  constructor(v: i64) {
    this.v = v;
  }
}
async function change(f: () => void): Promise<void> {
  await sleep(1);
  f();
}
async function main(): Promise<void> {
  let b = new Box(1);
  try {
    await sleep(1);
  } finally {
    const r: Ref<Box> = b;
    await change(() => { b.v = 2; });
    console.log(r.v);
  }
}
`,
    ["borrow"],
  );
});
