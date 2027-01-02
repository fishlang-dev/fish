// Tests for reachable-only checking and compilation in build/run/test versus eager check.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build, checkProgram, compile } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import type { Session } from "../../src/compilation.fsh";
import { removed, same, scratch, text } from "./support.fsh";

function reachableSession(): Session {
  let s = cachedSession();
  s.reachableOnly = true;
  return s;
}

function eagerSession(): Session {
  let s = cachedSession();
  s.reachableOnly = false;
  return s;
}

function countDefines(ir: string): usize {
  let count: usize = 0;
  for (const line of ir.split("\n")) {
    if (line.startsWith("define ")) count++;
  }
  return count;
}

function compileToIr(
  name: string,
  src: string,
  reachableOnly: boolean,
  library: boolean = false,
): string {
  const dir = scratch(`fish-reach-${name}-`);
  const file = join(dir, `${name}.fsh`);
  try {
    writeFileSync(file, src);
  } catch (e) {
    removed(dir);
    assert(false, `can't write ${file}: ${e.message}`);
  }
  let ir = "";
  try {
    const s = reachableOnly ? reachableSession() : eagerSession();
    ir = compile(s, src, file, false, "unwind", library);
  } catch (e) {
    removed(dir);
    if (e instanceof CompileError) assert(false, formatError(e, file, src));
    else assert(false, e.message);
  }
  removed(dir);
  return ir;
}

function buildAndRun(name: string, src: string, reachableOnly: boolean): string {
  const dir = scratch(`fish-reach-run-${name}-`);
  const file = join(dir, `${name}.fsh`);
  const out = join(dir, name);
  try {
    writeFileSync(file, src);
  } catch (e) {
    removed(dir);
    assert(false, `can't write ${file}: ${e.message}`);
  }
  let s = cachedSession();
  s.reachableOnly = reachableOnly;
  try {
    build(s, file, out, false);
  } catch (e) {
    removed(dir);
    if (e instanceof CompileError) assert(false, formatError(e, file, src));
    else assert(false, e.message);
  }
  const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
  const stdout = text(ran.stdout);
  const stderr = text(ran.stderr);
  const code = ran.status ?? -1;
  removed(dir);
  assert(
    code === 0 && stderr === "",
    `${name} (reachableOnly=${reachableOnly}) failed (exit ${code}):\nstdout:\n${stdout}\nstderr:\n${stderr}`,
  );
  return stdout;
}

test("unreachable helpers and classes are not emitted in reachable-only build IR", () => {
  const src = `
function usedHelper(x: i32): i32 {
  return x + 1;
}

function deadHelperOne(x: i32): i32 {
  return x * 2 + 7;
}

function deadHelperTwo(s: string): usize {
  return s.length;
}

class DeadService {
  label: string;
  constructor(label: string) {
    this.label = label;
  }
  compute(x: i32): i32 {
    return x + (this.label.length as i32);
  }
}

function main(): void {
  console.log(usedHelper(41));
}
`;
  const reachIr = compileToIr("dead-helpers-reach", src, true);
  const eagerIr = compileToIr("dead-helpers-eager", src, false);
  assert(reachIr.includes("usedHelper"), "usedHelper emitted in reachable IR");
  assert(
    !reachIr.includes("deadHelperOne"),
    "deadHelperOne omitted from reachable IR",
  );
  assert(
    !reachIr.includes("deadHelperTwo"),
    "deadHelperTwo omitted from reachable IR",
  );
  assert(
    !reachIr.includes("DeadService"),
    "DeadService omitted from reachable IR",
  );
  assert(
    eagerIr.includes("deadHelperOne") && eagerIr.includes("DeadService"),
    "eager IR still emits unreachable helpers",
  );
  assert(
    countDefines(reachIr) < countDefines(eagerIr),
    "reachable IR has fewer defines than eager IR",
  );
});

test("unused std:http routes and std:crypto helpers are skipped, dramatically shrinking IR define count", () => {
  const httpSrc = `
import { validateHeaderName } from "std:http";

function main(): void {
  try {
    validateHeaderName("Content-Type");
    console.log("ok");
  } catch (e) {
    console.log(e.message);
  }
}
`;
  const httpReachIr = compileToIr("std-http-reach", httpSrc, true);
  const httpReachDefs = countDefines(httpReachIr);
  assert(
    !httpReachIr.includes("serveConnection"),
    "unused serveConnection omitted from reachable std:http IR",
  );
  assert(
    !httpReachIr.includes("Http2"),
    "unused Http2 omitted from reachable std:http IR",
  );
  assert(
    httpReachDefs < 300,
    `expected reachable std:http IR defines (${httpReachDefs}) to be < 300`,
  );

  const cryptoSrc = `
import { sha256 } from "std:crypto";

function main(): void {
  console.log(sha256("fish").length);
}
`;
  const cryptoReachIr = compileToIr("std-crypto-reach", cryptoSrc, true);
  const cryptoEagerIr = compileToIr("std-crypto-eager", cryptoSrc, false);
  const cryptoReachDefs = countDefines(cryptoReachIr);
  const cryptoEagerDefs = countDefines(cryptoEagerIr);
  assert(
    cryptoReachDefs * 4 < cryptoEagerDefs,
    `expected reachable std:crypto IR defines (${cryptoReachDefs}) to be < 25% of eager defines (${cryptoEagerDefs})`,
  );
});

test("Dyn, explicit implements, disposers, module consts, and @init work identically", () => {
  const src = `
interface Greeter {
  greet(): string;
}

class LoudGreeter implements Greeter {
  who: string;
  constructor(who: string) {
    this.who = who;
  }
  greet(): string {
    return "HI " + this.who;
  }
  unusedMethod(): i32 {
    return 999;
  }
}

class ScopedResource {
  tag: string;
  constructor(tag: string) {
    this.tag = tag;
    console.log("open:" + this.tag);
  }
  [Symbol.dispose](): void {
    console.log("close:" + this.tag);
  }
  unusedMethod(): void {
    console.log("never");
  }
}

function makeBanner(): string {
  console.log("startup-const");
  return "READY";
}

const BANNER = makeBanner();

@init
function initHook(): void {
  console.log("init-hook");
}

function sayHello(g: Ref<Dyn<Greeter>>): void {
  console.log(g.greet());
}

function main(): void {
  console.log(BANNER);
  const g: Dyn<Greeter> = new LoudGreeter("fish");
  sayHello(g);
  {
    const r = new ScopedResource("res1");
    console.log("using:" + r.tag);
  }
}
`;
  const reachOut = buildAndRun("lifecycle-reach", src, true);
  const eagerOut = buildAndRun("lifecycle-eager", src, false);
  same(reachOut, eagerOut, "reachable and eager binaries produce identical output");
  assert(reachOut.includes("init-hook"), "@init ran");
  assert(reachOut.includes("startup-const"), "impure startup const ran");
  assert(reachOut.includes("READY"), "startup const value available");
  assert(reachOut.includes("HI fish"), "Dyn interface dispatch worked");
  assert(reachOut.includes("open:res1"), "resource constructor ran");
  assert(reachOut.includes("close:res1"), "[Symbol.dispose] ran on drop");
});

test("library --lib exports are emitted while unexported dead helpers are skipped", () => {
  const src = `
function liveHelper(x: i32): i32 {
  return x + 10;
}

function deadInternal(x: i32): i32 {
  return x * 3;
}

export function exportedAdd(a: i32, b: i32): i32 {
  return liveHelper(a) + b;
}
`;
  const reachIr = compileToIr("lib-reach", src, true, true);
  assert(reachIr.includes("exportedAdd"), "exportedAdd emitted in --lib");
  assert(reachIr.includes("liveHelper"), "liveHelper emitted in --lib");
  assert(
    !reachIr.includes("deadInternal"),
    "deadInternal omitted from --lib reachable IR",
  );
});

test("generic definitions with nonNull/as/class methods check cleanly before instances", () => {
  const src = `
function unwrapOr<T>(v: T | null, fallback: T): T {
  if (v !== null) return v!;
  return fallback;
}

class Box<T> {
  value: T;
  constructor(value: T) {
    this.value = value;
  }
  get(): Ref<T> {
    return this.value;
  }
  unusedGenericMethod(): i32 {
    return 123;
  }
}

function main(): void {
  const a: i64 | null = 7;
  const b: i64 | null = null;
  const box = new Box<i64>(unwrapOr(a, 0) + unwrapOr(b, 35));
  console.log(box.get());
}
`;
  const reachOut = buildAndRun("generics-reach", src, true);
  const eagerOut = buildAndRun("generics-eager", src, false);
  same(reachOut, "42\n", "generic program output");
  same(reachOut, eagerOut, "generic program matches eager output");
});

test("fishc check catches errors in unreachable functions while reachable-only build skips them", () => {
  const src = `
function brokenUnreachable(): i32 {
  return "not a number";
}

function main(): void {
  console.log(123);
}
`;
  const dir = scratch("fish-reach-check-vs-build-");
  const file = join(dir, "prog.fsh");
  try {
    writeFileSync(file, src);
  } catch (e) {
    removed(dir);
    assert(false, `can't write ${file}: ${e.message}`);
  }
  let checkThrew = false;
  try {
    checkProgram(eagerSession(), file);
  } catch (e) {
    if (e instanceof CompileError) checkThrew = true;
    else {
      removed(dir);
      assert(false, `unexpected error from checkProgram: ${e.message}`);
    }
  }
  assert(checkThrew, "fishc check must report errors in unreachable functions");

  let eagerCompileThrew = false;
  try {
    compile(eagerSession(), src, file);
  } catch (e) {
    if (e instanceof CompileError) eagerCompileThrew = true;
  }
  assert(
    eagerCompileThrew,
    "eager compile (--check-all) must report errors in unreachable functions",
  );

  let reachIr = "";
  try {
    reachIr = compile(reachableSession(), src, file);
  } catch (e) {
    removed(dir);
    if (e instanceof CompileError) assert(false, formatError(e, file, src));
    else assert(false, e.message);
  }
  assert(
    !reachIr.includes("brokenUnreachable"),
    "reachable build skips brokenUnreachable",
  );
  removed(dir);
});
