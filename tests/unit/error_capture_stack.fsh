// Error.stackTraceLimit and Error.captureStackTrace(e, fn?): built with the worktree's compiler
// and runtime, then run as real binaries under FISH_LEAKS=1.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { removed, same, scratch, text } from "./support.fsh";

function runProgram(name: string, source: string): string {
  const dir = scratch(`fish-${name}-`);
  try {
    const file = join(dir, `${name}.fsh`);
    const out = join(dir, name);
    try {
      writeFileSync(file, source);
    } catch (e) {
      assert(false, `write ${file}: ${e.message}`);
    }
    try {
      build(cachedSession(), file, out);
    } catch (e) {
      if (e instanceof CompileError)
        assert(false, `compile failed:\n${formatError(e, file, source)}`);
      assert(false, `build failed: ${e.message}`);
    }
    const run = spawnSync("env", ["FISH_LEAKS=1", out]);
    const err = text(run.stderr);
    assert(
      run.status === 0 && err === "",
      `${name} failed (status ${run.status ?? -1}):\nstderr:\n${err}\nstdout:\n${text(run.stdout)}`,
    );
    return text(run.stdout);
  } finally {
    removed(dir);
  }
}

function expectCompileError(name: string, source: string, needle: string): void {
  const dir = scratch(`fish-${name}-`);
  try {
    const file = join(dir, `${name}.fsh`);
    const out = join(dir, name);
    try {
      writeFileSync(file, source);
    } catch (e) {
      assert(false, `write ${file}: ${e.message}`);
    }
    let failed = "";
    try {
      build(cachedSession(), file, out);
    } catch (e) {
      failed =
        e instanceof CompileError
          ? formatError(e, file, source)
          : e.message;
    }
    assert(
      failed.includes(needle),
      `expected compile error containing '${needle}', got:\n${failed}`,
    );
  } finally {
    removed(dir);
  }
}

test(
  "Error.stackTraceLimit defaults to 10 and caps frames at 2, 1, 0, negative, and restored 10",
  () => {
    const out = runProgram(
      "stack_limit",
      `function down(n: i64): Error {
  if (n === 0) return new Error("bottom");
  const e = down(n - 1);
  return e;
}

function frameCount(e: Ref<Error>): i64 {
  return (e.stack.split("\\n").length - 1) as i64;
}

function main() {
  console.log("default", Error.stackTraceLimit, frameCount(down(20)));

  Error.stackTraceLimit = 2;
  console.log("limit2", Error.stackTraceLimit, frameCount(down(20)));

  Error.stackTraceLimit = 1;
  console.log("limit1", Error.stackTraceLimit, frameCount(down(20)));

  Error.stackTraceLimit = 0;
  const zero = down(20);
  console.log("limit0", Error.stackTraceLimit, frameCount(zero), zero.stack);

  Error.stackTraceLimit = -5;
  const neg = down(20);
  console.log("limitNeg", Error.stackTraceLimit, frameCount(neg), neg.stack);

  Error.stackTraceLimit = 10;
  console.log("restored", Error.stackTraceLimit, frameCount(down(20)));
}
`,
    );
    same(
      out,
      [
        "default 10 10",
        "limit2 2 2",
        "limit1 1 1",
        "limit0 0 0 Error: bottom",
        "limitNeg -5 0 Error: bottom",
        "restored 10 10",
        "",
      ].join("\n"),
      "stackTraceLimit output",
    );
  },
  { timeout: 120_000 },
);

test(
  "Error.captureStackTrace re-records stack and omits frames above fn",
  () => {
    const out = runProgram(
      "capture_stack",
      `function framesOf(stack: string): string {
  const lines = stack.split("\\n");
  let names: string[] = [];
  for (let i = 1; i < lines.length; i++) {
    const line = lines[i]!;
    const afterAt = line.slice(7);
    const space = afterAt.indexOf(" ");
    names.push(space < 0 ? afterAt : afterAt.slice(0, space));
  }
  return lines[0]! + "|" + names.join(",");
}

function makeHere(): Error {
  return new Error("initial");
}

function recapture(e: Mut<Error>): void {
  Error.captureStackTrace(e);
}

function innerHelper(e: Mut<Error>): void {
  Error.captureStackTrace(e, outerHelper);
}

function outerHelper(e: Mut<Error>): void {
  innerHelper(e);
}

function unrelated(): void {}

function withUnrelated(e: Mut<Error>): void {
  Error.captureStackTrace(e, unrelated);
}

function caller(): void {
  let e = makeHere();
  console.log("orig", framesOf(e.stack));

  recapture(e);
  console.log("recap", framesOf(e.stack));

  outerHelper(e);
  console.log("omitHelper", framesOf(e.stack));

  Error.stackTraceLimit = 1;
  recapture(e);
  console.log("capped", framesOf(e.stack));
  Error.stackTraceLimit = 10;

  withUnrelated(e);
  console.log("unrelated", framesOf(e.stack));
}

function main() {
  caller();
  console.log("done");
}
`,
    );
    same(
      out,
      [
        "orig Error: initial|makeHere,caller,main",
        "recap Error: initial|recapture,caller,main",
        "omitHelper Error: initial|caller,main",
        "capped Error: initial|recapture",
        "unrelated Error: initial|",
        "done",
        "",
      ].join("\n"),
      "captureStackTrace output",
    );
  },
  { timeout: 120_000 },
);

test(
  "Error.captureStackTrace works on Error subclasses and class constructors",
  () => {
    const out = runProgram(
      "capture_subclass",
      `function framesOf(stack: string): string {
  const lines = stack.split("\\n");
  let names: string[] = [];
  for (let i = 1; i < lines.length; i++) {
    const line = lines[i]!;
    const afterAt = line.slice(7);
    const space = afterAt.indexOf(" ");
    names.push(space < 0 ? afterAt : afterAt.slice(0, space));
  }
  return lines[0]! + "|" + names.join(",");
}

class MyError extends Error {
  code: i64;
  constructor(message: string, code: i64) {
    super(message);
    this.name = "MyError";
    this.code = code;
    Error.captureStackTrace(this, MyError);
  }
}

class Wrapper {
  static build(msg: string): MyError {
    let e = new MyError(msg, 500);
    Error.captureStackTrace(e, Wrapper.build);
    return e;
  }
  make(msg: string): MyError {
    let e = new MyError(msg, 502);
    Error.captureStackTrace(e, this.make);
    return e;
  }
}

function makeDirect(): MyError {
  return new MyError("bad", 400);
}

function viaWrapper(): MyError {
  return Wrapper.build("wrapped");
}

function viaMethod(): MyError {
  const w = new Wrapper();
  return w.make("method");
}

function main() {
  const direct = makeDirect();
  console.log("ctor", direct.code, framesOf(direct.stack));

  const wrapped = viaWrapper();
  console.log("static", wrapped.code, framesOf(wrapped.stack));

  const inst = viaMethod();
  console.log("method", inst.code, framesOf(inst.stack));
}
`,
    );
    same(
      out,
      [
        "ctor 400 MyError: bad|makeDirect,main",
        "static 500 MyError: wrapped|viaWrapper,main",
        "method 502 MyError: method|viaMethod,main",
        "",
      ].join("\n"),
      "subclass captureStackTrace output",
    );
  },
  { timeout: 120_000 },
);

test(
  "Error.captureStackTrace rejects non-Error targets and invalid second arguments",
  () => {
    expectCompileError(
      "bad_target",
      `function main() {
  let x = 42;
  Error.captureStackTrace(x);
}
`,
      "'Error.captureStackTrace' takes an Error",
    );
    expectCompileError(
      "bad_fn",
      `function main() {
  let e = new Error("x");
  let n = 1;
  Error.captureStackTrace(e, n);
}
`,
      "second argument to 'Error.captureStackTrace'",
    );
  },
  { timeout: 120_000 },
);
