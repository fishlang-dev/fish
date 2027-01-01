// Function identity for std: EventEmitter.off, EventTarget.removeEventListener,
// distinct loop closures, distinct identical top-level functions, clone identity
// preservation, compile-time refusal of `===` on functions (E0112), and refusal
// of `__fnId` in user code.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { check } from "../../src/check.fsh";
import { newCompilation } from "../../src/compilation.fsh";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { parse } from "../../src/parser.fsh";
import { removed, same, scratch, text } from "./support.fsh";

function runProgram(name: string, src: string): string {
  const dir = scratch(`fish-fn-identity-${name}-`);
  const file = join(dir, `${name}.fsh`);
  const out = join(dir, name);
  try {
    writeFileSync(file, src);
  } catch (e) {
    removed(dir);
    assert(false, `can't write ${file}: ${e.message}`);
  }
  let warnings: string[] = [];
  try {
    for (const w of build(cachedSession(), file, out))
      warnings.push(formatError(w, file, src, "warning"));
  } catch (e) {
    removed(dir);
    if (e instanceof CompileError) assert(false, formatError(e, file, src));
    else assert(false, e.message);
  }
  if (warnings.length > 0) {
    removed(dir);
    same(warnings.join("\n"), "", `${name} build warnings`);
  }
  const ran = spawnSync("env", ["FISH_LEAKS=1", out]);
  const stdout = text(ran.stdout);
  const stderr = text(ran.stderr);
  const code = ran.status ?? -1;
  removed(dir);
  assert(
    code === 0 && stderr === "",
    `${name} failed (exit ${code}):\nstdout:\n${stdout}\nstderr:\n${stderr}`,
  );
  return stdout;
}

function checkSource(src: string): CompileError | undefined {
  try {
    let compilation = newCompilation(cachedSession());
    const program = parse(src, compilation.ids);
    check(compilation, program, false);
  } catch (e) {
    if (e instanceof CompileError) return e;
    return new CompileError(
      "internal",
      `an internal error: ${e.message}`,
      0,
      0,
    );
  }
  return undefined;
}

test("function === stays refused with E0112 in user code", () => {
  const errTop = checkSource(`function a(): void {}
function b(): void {}
function main(): void {
  const same = a === b;
  console.log(same);
}`);
  assert(errTop !== undefined, "expected E0112 for top-level function ===");
  same(errTop!.code, "E0112", "top-level function === code");

  const errClosure = checkSource(`function main(): void {
  const f: () => void = () => {};
  const g: () => void = () => {};
  const same = f === g;
  console.log(same);
}`);
  assert(errClosure !== undefined, "expected E0112 for callable ===");
  same(errClosure!.code, "E0112", "callable === code");
});

test("__fnId is std-only and refused in user code", () => {
  const err = checkSource(`function a(): void {}
function main(): void {
  const id = __fnId(a);
  console.log(id);
}`);
  assert(err !== undefined, "expected compile error for __fnId in user code");
  same(err!.code, "E0401", "__fnId user-code error code");
});

test("EventEmitter.off and EventTarget.removeEventListener honor function identity without leaks", () => {
  const out = runProgram(
    "events",
    `import { EventEmitter } from "std:events";

type Events = { ping: i64 };

const hits = shared({ n: new Atomic<i64>(0) });

function handlerA(x: i64): void {
  hits.n.add(x);
}

function identical1(_x: i64): void {}
function identical2(_x: i64): void {}

function onTarget(e: CustomEvent<i64>): void {
  hits.n.add(e.detail);
}

function main(): void {
  const em = new EventEmitter<Events>();
  em.on("ping", handlerA);
  em.emit("ping", 4);
  em.off("ping", handlerA);
  em.emit("ping", 10);

  em.on("ping", identical1);
  em.on("ping", identical2);
  em.off("ping", identical1);
  const remIdentical = em.listenerCount("ping");
  em.off("ping", identical2);

  let loopFns: ((x: i64) => void)[] = [];
  for (let i: i64 = 0; i < 2; i++) {
    const f = (_x: i64) => {};
    em.on("ping", f.clone());
    loopFns.push(f);
  }
  em.off("ping", loopFns[0]!.clone());
  const remLoop = em.listenerCount("ping");
  em.off("ping", loopFns[1]!.clone());

  const target = new EventTarget<Events>();
  target.addEventListener("ping", onTarget);
  target.dispatchEvent(new CustomEvent<i64>("ping", { detail: 3 }));
  target.removeEventListener("ping", onTarget);
  target.dispatchEvent(new CustomEvent<i64>("ping", { detail: 20 }));

  function nested1(_x: i64): void {}
  function nested2(_x: i64): void {}
  em.on("ping", nested1);
  em.on("ping", nested2);
  em.off("ping", nested1);
  const remNested = em.listenerCount("ping");
  em.off("ping", nested2);

  const optFn: ((x: i64) => i64) | undefined = (x: i64) => x * 2;
  const unionOut = optFn !== undefined ? optFn(6) : 0;

  console.log(String(hits.n.load()) + "," + String(remIdentical) + "," + String(remLoop) + "," + String(remNested) + "," + String(unionOut));
}`,
  );
  same(out.trim(), "7,1,1,1,12", "identity output");
});
