// Program execution in the comptime interpreter (`fishc run --interpret`): pure Fish, std
// pure parts, sync I/O, simple async/await, native fallback signaling, and CLI flag validation.
import { existsSync, rmSync } from "std:fs";
import { join } from "std:path";
import { analyze } from "../../src/analysis.fsh";
import type { InstanceId } from "../../src/arenas.fsh";
import { flagsOf, usageOf } from "../../src/commands.fsh";
import { newSession, type Tables } from "../../src/compilation.fsh";
import {
  display,
  runProgram,
  type InterpretOptions,
  type OutputLine,
  type ProgramRun,
} from "../../src/comptime.fsh";
import { MEMORY } from "../../src/modules.fsh";
import { shown } from "../../src/repl.fsh";
import { same, scratch } from "./support.fsh";

class TestHost {
  tables: Tables;
  constructor(tables: Tables) {
    this.tables = tables;
  }
  ensureChecked(this: Mut<this>, _id: InstanceId): boolean {
    return true;
  }
}

function formatLines(
  typing: Ref<Tables["typing"]>,
  lines: Ref<OutputLine[]>,
  stream: "stdout" | "stderr",
): string {
  let out: string[] = [];
  for (const line of lines) {
    if (line.stream !== stream) continue;
    let parts: string[] = [];
    for (const [v, t] of line.args)
      parts.push(shown(typing, v, t, false) ?? display(v, t));
    out.push(parts.join(" "));
  }
  return out.join("\n");
}

function interpret(
  src: string,
  options: InterpretOptions = { argv: ["/virtual/main.fsh"] },
): { run: ProgramRun; stdout: string; stderr: string } throws Error {
  let made: ReturnType<typeof analyze>;
  try {
    made = analyze(newSession(), src, `${MEMORY}main.fsh`);
  } catch (e) {
    throw new Error(e.message);
  }
  let mainId: InstanceId | undefined = undefined;
  for (const id of made.checked.instances)
    if (made.checked.tables.arenas.instanceOf(id).symbol === "main")
      mainId = id;
  if (mainId === undefined) throw new Error("test program has no main()");
  let host = new TestHost(made.checked.tables);
  const run = runProgram(host, mainId!, options);
  if (run.kind === "exited") {
    return {
      run,
      stdout: formatLines(host.tables.typing, run.output, "stdout"),
      stderr: formatLines(host.tables.typing, run.output, "stderr"),
    };
  }
  if (run.kind === "failed") {
    return {
      run,
      stdout: formatLines(host.tables.typing, run.output, "stdout"),
      stderr: formatLines(host.tables.typing, run.output, "stderr"),
    };
  }
  return { run, stdout: "", stderr: "" };
}

test("pure Fish program runs directly in interpreter with arithmetic, records, classes, closures, Map, Set, Math, and JSON", () => {
  const src = `
type Point = { x: i64; y: i64 };

class Counter {
  value: i64;
  constructor(start: i64) {
    this.value = start;
  }
  inc(this: Mut<this>, by: i64): i64 {
    this.value = this.value + by;
    return this.value;
  }
}

function makeAdder(base: i64): (x: i64) => i64 {
  return (x: i64) => base + x;
}

function main() {
  const p: Point = { x: 3, y: 4 };
  let c = new Counter(10);
  const next = c.inc(5);
  const add7 = makeAdder(7);
  let m = new Map<string, i64>();
  m.set("a", 1);
  m.set("b", 2);
  let s = new Set<string>(["x", "y", "x"]);
  const hyp = Math.sqrt((p.x * p.x + p.y * p.y) as f64);
  const encoded = JSON.stringify(p);
  const decoded = JSON.parse<Point>(encoded);
  assert(decoded.x === 3 && decoded.y === 4);
  console.log("sum", next + add7(3));
  console.log("collections", m.size, s.size, Math.max(p.x, p.y));
  console.log("json", encoded, hyp);
  console.error("warn-line");
}
`;
  const res = interpret(src);
  assert(res.run.kind === "exited", "expected exited");
  if (res.run.kind === "exited") same(res.run.exitCode, 0, "exit code");
  same(
    res.stdout,
    'sum 25\ncollections 2 2 4\njson {"x":3,"y":4} 5',
    "stdout lines",
  );
  same(res.stderr, "warn-line", "stderr lines");
});

test("process.argv, process.exitCode, and process.exit work in interpreter mode", () => {
  const argvRes = interpret(
    `
function main() {
  const args = process.argv;
  console.log(args.length, args[0]!, args[1]!, args[2]!);
  process.exitCode = 42;
}
`,
    { argv: ["prog.fsh", "hello", "world"] },
  );
  assert(argvRes.run.kind === "exited", "expected exited");
  if (argvRes.run.kind === "exited")
    same(argvRes.run.exitCode, 42, "exitCode preserved");
  same(argvRes.stdout, "3 prog.fsh hello world", "argv printed");

  const earlyExit = interpret(`
function main() {
  console.log("before");
  process.exit(7);
  console.log("after");
}
`);
  assert(earlyExit.run.kind === "exited", "expected exited on process.exit");
  if (earlyExit.run.kind === "exited")
    same(earlyExit.run.exitCode, 7, "early exit code");
  same(earlyExit.stdout, "before", "stopped before second log");
});

test("sync std:fs, std:path, and process.env work in interpreter mode", () => {
  const dir = scratch("fish-interp-fs-");
  const target = join(dir, "hello.txt");
  try {
    let env = new Map<string, string>();
    env.set("FISH_TEST_GREETING", "ahoy");
    const src = `
import { existsSync, readFileSyncText, writeFileSync } from "std:fs";
import { basename, join } from "std:path";

function main() throws IoError {
  const file = join(${JSON.stringify(dir)}, "hello.txt");
  const greeting = process.env["FISH_TEST_GREETING"] ?? "none";
  writeFileSync(file, greeting + " fish");
  const ok = existsSync(file);
  const text = readFileSyncText(file);
  console.log(ok, basename(file), text);
}
`;
    const res = interpret(src, { argv: ["fs.fsh"], env, cwd: dir });
    assert(res.run.kind === "exited", "expected fs program to exit cleanly");
    same(res.stdout, "true hello.txt ahoy fish", "fs/path/env output");
    assert(existsSync(target), "file was written to disk");
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("simple async/await and Promise.resolve work in interpreter mode", () => {
  const src = `
async function compute(n: i64): Promise<i64> {
  const base = await Promise.resolve(n * 2);
  return base + 1;
}

async function main(): Promise<void> {
  const v = await compute(20);
  console.log("async", v);
}
`;
  const res = interpret(src);
  assert(res.run.kind === "exited", "expected async program to exit cleanly");
  same(res.stdout, "async 41", "async result");
});

test("unsafe blocks and C FFI declarations signal native fallback cleanly", () => {
  const unsafeRes = interpret(`
function main() {
  const x: i64 = 1;
  const p = unsafe { ptrOf(x) };
  console.log(p);
}
`);
  assert(
    unsafeRes.run.kind === "fallback",
    `expected fallback for unsafe, got ${unsafeRes.run.kind}`,
  );

  const ffiRes = interpret(`
declare function c_external_helper(x: i64): i64;
function main() {
  const y = unsafe { c_external_helper(1) };
  console.log(y);
}
`);
  assert(
    ffiRes.run.kind === "fallback",
    `expected fallback for C FFI, got ${ffiRes.run.kind}`,
  );
});

test("assertion failure reports failed rather than native fallback", () => {
  const res = interpret(`
function main() {
  assert(1 === 2, "math broke");
}
`);
  assert(
    res.run.kind === "failed",
    `expected failed for assert, got ${res.run.kind}`,
  );
});

test("side-effecting writeFileSync before unsafe refuses native fallback to prevent double execution", () => {
  const dir = scratch("fish-interp-sidefx-");
  try {
    const src = `
import { writeFileSync } from "std:fs";
import { join } from "std:path";

function main() throws IoError {
  writeFileSync(join(${JSON.stringify(dir)}, "written.txt"), "once");
  const x: i64 = 1;
  const p = unsafe { ptrOf(x) };
  console.log(p);
}
`;
    const res = interpret(src, { argv: ["sidefx.fsh"], cwd: dir });
    assert(
      res.run.kind === "failed",
      `expected failed after side effects, got ${res.run.kind}`,
    );
    if (res.run.kind === "failed") {
      same(res.run.label, "stopped", "stopped label");
      assert(
        res.run.error.message.includes(
          "cannot fall back to native after external side effects",
        ),
        `expected side-effect message, got ${res.run.error.message}`,
      );
    }
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("@init functions run before main() in interpreter mode", () => {
  const src = `
@init
function setup() {
  console.log("init-ran");
}

function main() {
  console.log("main-ran");
}
`;
  const res = interpret(src);
  assert(res.run.kind === "exited", "expected exited");
  same(res.stdout, "init-ran\nmain-ran", "@init ran before main");
});

test("main() integer return value sets exitCode when process.exitCode is unset", () => {
  const res = interpret(`
function main(): i32 {
  return 5;
}
`);
  assert(res.run.kind === "exited", "expected exited");
  if (res.run.kind === "exited")
    same(res.run.exitCode, 5, "exitCode from main return");
});

test("CLI --interpret flag is registered on run and rejected on non-run/non-test commands", () => {
  const runFlags = flagsOf("run");
  assert(runFlags.includes("--interpret"), "run accepts --interpret");
  assert(
    usageOf("run").includes("--interpret"),
    "run usage documents --interpret",
  );
  assert(
    !flagsOf("build").includes("--interpret"),
    "build does not accept --interpret",
  );
  assert(
    !flagsOf("check").includes("--interpret"),
    "check does not accept --interpret",
  );
  assert(
    !flagsOf("fmt").includes("--interpret"),
    "fmt does not accept --interpret",
  );
});
