// Tests for std:test's fn(impl?), MockFn, call matchers, task safety, and port --tests rewriting.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { analyze, build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { portSuite } from "../../src/suites.fsh";
import { removed, same, scratch } from "./support.fsh";

function decode(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

function runProgram(name: string, src: string): string {
  const dir = scratch(`fish-mock-fn-${name}-`);
  try {
    const file = join(dir, `${name}.fsh`);
    const out = join(dir, name);
    try {
      writeFileSync(file, src);
    } catch (e) {
      assert(false, `write ${file}: ${e.message}`);
    }
    try {
      build(cachedSession(), file, out);
    } catch (e) {
      if (e instanceof CompileError) {
        assert(false, `build ${name}:\n${formatError(e, file, src)}`);
      }
      assert(false, `build ${name}: ${e.message}`);
    }
    const ran = spawnSync(out, [], { env: { FISH_LEAKS: "1" } });
    const err = decode(ran.stderr);
    assert(
      ran.status === 0,
      `${name} exited with ${ran.status ?? -1}:\n${err}`,
    );
    same(err, "", `${name} stderr`);
    return decode(ran.stdout);
  } finally {
    removed(dir);
  }
}

function runExpectPanic(name: string, src: string): string {
  const dir = scratch(`fish-mock-fn-panic-${name}-`);
  try {
    const file = join(dir, `${name}.fsh`);
    const out = join(dir, name);
    try {
      writeFileSync(file, src);
    } catch (e) {
      assert(false, `write ${file}: ${e.message}`);
    }
    try {
      build(cachedSession(), file, out);
    } catch (e) {
      if (e instanceof CompileError) {
        assert(false, `build ${name}:\n${formatError(e, file, src)}`);
      }
      assert(false, `build ${name}: ${e.message}`);
    }
    const ran = spawnSync(out, []);
    assert(ran.status !== 0, `${name} should have panicked`);
    return decode(ran.stderr);
  } finally {
    removed(dir);
  }
}

function expectCompileError(name: string, src: string): string {
  const dir = scratch(`fish-mock-fn-err-${name}-`);
  try {
    const file = join(dir, `${name}.fsh`);
    try {
      writeFileSync(file, src);
    } catch (e) {
      assert(false, `write ${file}: ${e.message}`);
    }
    try {
      analyze(cachedSession(), src, file);
    } catch (e) {
      if (e instanceof CompileError) return `${e.code}: ${e.message}`;
      return e.message;
    }
    assert(false, `${name}: expected compile error, but succeeded`);
    return "";
  } finally {
    removed(dir);
  }
}

test(
  "fn(impl?) records calls and results, supports closures/Dyn, matchers, and mock helpers with zero leaks",
  () => {
    const out = runProgram(
      "basic_and_dyn",
      `import { expect, fn } from "std:test";

function applyOne(cb: (x: i64) => i64, v: i64): i64 {
  return cb(v);
}

function applyPair(cb: (s: string, n: i64) => string, s: string, n: i64): string {
  return cb(s, n);
}

class Runner {
  cb: (x: i64) => i64;
  constructor(cb: (x: i64) => i64) {
    this.cb = cb;
  }
  run(x: i64): i64 {
    return this.cb(x);
  }
}

function main() {
  // 0-arg void mock
  const ping = fn();
  expect(ping).not.toHaveBeenCalled();
  expect(ping).toHaveBeenCalledTimes(0);
  ping();
  ping();
  expect(ping).toHaveBeenCalled();
  expect(ping).toHaveBeenCalledTimes(2);
  expect(ping).toHaveBeenCalledWith();
  expect(ping.mock.calls.length).toBe(2);

  // Typed void mock with no impl
  const log = fn<[string, i64]>();
  log("a", 1);
  log("b", 2);
  expect(log).toHaveBeenCalledTimes(2);
  expect(log).toHaveBeenCalledWith("a", 1);
  expect(log).toHaveBeenCalledWith("b", 2);
  expect(log).not.toHaveBeenCalledWith("c", 3);
  const expectedLogCalls: [string, i64][] = [["a", 1], ["b", 2]];
  expect(log.mock.calls).toEqual(expectedLogCalls);

  // 1-arg mock with implementation, direct call, closure param, stored callable Dyn, array, class field
  const dbl = fn((x: i64) => x * 2);
  expect(dbl(3)).toBe(6);
  expect(applyOne(dbl, 5)).toBe(10);
  const stored: (x: i64) => i64 = dbl;
  expect(stored(7)).toBe(14);
  const opt: ((x: i64) => i64) | undefined = dbl;
  if (opt !== undefined) expect(opt(9)).toBe(18);
  const runner = new Runner(dbl);
  expect(runner.run(11)).toBe(22);

  expect(dbl).toHaveBeenCalled();
  expect(dbl).toHaveBeenCalledTimes(5);
  expect(dbl).toHaveBeenCalledWith(3);
  expect(dbl).toHaveBeenCalledWith(11);
  expect(dbl).not.toHaveBeenCalledWith(99);
  const expectedDblCalls: [i64][] = [[3], [5], [7], [9], [11]];
  expect(dbl.mock.calls).toEqual(expectedDblCalls);
  expect(dbl.mock.results).toEqual([6, 10, 14, 18, 22]);

  // mockClear keeps implementation
  dbl.mockClear();
  expect(dbl).not.toHaveBeenCalled();
  expect(dbl.mock.calls.length).toBe(0);
  expect(dbl.mock.results.length).toBe(0);
  expect(dbl(4)).toBe(8);
  expect(dbl).toHaveBeenCalledTimes(1);

  // mockReturnValue and mockImplementation
  const stub = fn<[i64], string>();
  stub.mockReturnValue("fixed");
  expect(stub(1)).toBe("fixed");
  stub.mockImplementation((n: i64) => \`n=\${n}\`);
  expect(stub(2)).toBe("n=2");
  expect(stub.mock.results).toEqual(["fixed", "n=2"]);

  // 2-arg mock passed where a closure is expected
  const fmt = fn((s: string, n: i64) => \`\${s}:\${n}\`);
  expect(applyPair(fmt, "ok", 42)).toBe("ok:42");
  expect(fmt).toHaveBeenCalledWith("ok", 42);
  expect(fmt.mock.results).toEqual(["ok:42"]);

  console.log("ok");
}
`,
    );
    same(out.trim(), "ok", "basic_and_dyn stdout");
  },
  { timeout: 60_000 },
);

test(
  "MockFn is safe across concurrent spawned tasks with zero leaks",
  () => {
    const out = runProgram(
      "concurrent_tasks",
      `import { expect, fn } from "std:test";

async function worker(cb: (x: i64) => i64, start: i64, count: i64): Promise<i64> {
  let sum: i64 = 0;
  for (let i: i64 = 0; i < count; i++) {
    sum += cb(start + i);
    if (i % 10 === 0) await yieldNow();
  }
  return sum;
}

async function main(): Promise<void> {
  const m = fn((x: i64) => x + 1);
  let handles: JoinHandle<i64>[] = [];
  for (let t: i64 = 0; t < 4; t++) {
    const cb: (x: i64) => i64 = m;
    handles.push(spawn(worker(cb, t * 50, 50)));
  }
  let total: i64 = 0;
  while (handles.length > 0) {
    total += await handles.pop()!;
  }
  expect(m).toHaveBeenCalled();
  expect(m).toHaveBeenCalledTimes(200);
  expect(m).toHaveBeenCalledWith(0);
  expect(m).toHaveBeenCalledWith(199);
  expect(m.mock.calls.length).toBe(200);
  expect(m.mock.results.length).toBe(200);
  // sum of (i + 1) for i in 0..199 = 200 * 201 / 2 = 20100
  expect(total).toBe(20100);
  console.log("concurrent-ok", total, m.mock.calls.length);
}
`,
    );
    same(out.trim(), "concurrent-ok 20100 200", "concurrent_tasks stdout");
  },
  { timeout: 60_000 },
);

test(
  "call matchers report clear failures for positive and negated assertions",
  () => {
    const err1 = runExpectPanic(
      "fail_called",
      `import { expect, fn } from "std:test";
function main() {
  const m = fn();
  expect(m).toHaveBeenCalled();
}
`,
    );
    assert(
      err1.includes("expect(received).toHaveBeenCalled()") &&
        err1.includes("Expected number of calls: >= 1") &&
        err1.includes("Received number of calls: 0"),
      err1,
    );

    const err2 = runExpectPanic(
      "fail_not_called_times",
      `import { expect, fn } from "std:test";
function main() {
  const m = fn();
  m();
  expect(m).not.toHaveBeenCalledTimes(1);
}
`,
    );
    assert(
      err2.includes("expect(received).not.toHaveBeenCalledTimes(expected)") &&
        err2.includes("Expected number of calls: not 1") &&
        err2.includes("Received number of calls: 1"),
      err2,
    );

    const err3 = runExpectPanic(
      "fail_called_with",
      `import { expect, fn } from "std:test";
function main() {
  const m = fn((x: i64) => x);
  m(1);
  expect(m).toHaveBeenCalledWith(2);
}
`,
    );
    assert(
      err3.includes("expect(received).toHaveBeenCalledWith(expected)") &&
        err3.includes("Expected: [ 2 ]") &&
        err3.includes("Received calls:"),
      err3,
    );
  },
  { timeout: 60_000 },
);

test("MockFn rejects wrong argument types at compile time", () => {
  const errCall = expectCompileError(
    "wrong_call_arg",
    `import { fn } from "std:test";
function main() {
  const m = fn((x: i64) => x * 2);
  m("bad");
}
`,
  );
  assert(errCall.includes("E0101"), errCall);

  const errMatcher = expectCompileError(
    "wrong_matcher_arg",
    `import { expect, fn } from "std:test";
function main() {
  const m = fn((x: i64) => x * 2);
  m(1);
  expect(m).toHaveBeenCalledWith("bad");
}
`,
  );
  assert(errMatcher.includes("E0101"), errMatcher);
});

test("portSuite rewrites vi.fn and jest.fn to fn from std:test while keeping vi.mock guided", () => {
  const vitest = `import { describe, it, expect, vi } from "vitest";
vi.mock("./db");
describe("ops", () => {
  it("records", () => {
    const cb = vi.fn((x: number) => x + 1);
    cb(2);
    expect(cb).toHaveBeenCalled();
    expect(cb).toHaveBeenCalledTimes(1);
    expect(cb).toHaveBeenCalledWith(2);
    expect(cb.mock.calls.length).toBe(1);
    cb.mockClear();
  });
});
`;
  try {
    const r1 = portSuite(vitest);
    assert(
      r1.text.startsWith(`import { expect, fn } from "std:test";\n`),
      r1.text,
    );
    assert(r1.text.includes("const cb = fn((x: number) => x + 1);"), r1.text);
    assert(r1.text.includes("// port: a module mock:"), r1.text);
    assert(!r1.text.includes("// port: a mock function:"), r1.text);
    assert(!r1.text.includes("// port: a mock's calls:"), r1.text);
    assert(!r1.text.includes("// port: a mock's result:"), r1.text);
    assert(r1.guided === 1, `expected 1 guide (vi.mock), got ${r1.guided}`);

    // When a local variable is named `fn`, alias the import to `mockFn` to avoid shadowing.
    const jest = `import { test, expect, jest } from "@jest/globals";
test("shadowed", () => {
  const fn = jest.fn();
  fn();
  expect(fn).toHaveBeenCalled();
});
`;
    const r2 = portSuite(jest);
    assert(
      r2.text.startsWith(`import { expect, fn as mockFn } from "std:test";\n`),
      r2.text,
    );
    assert(r2.text.includes("const fn = mockFn();"), r2.text);
    assert(r2.guided === 0, `expected 0 guides, got ${r2.guided}`);
  } catch (e) {
    assert(false, `portSuite threw: ${e.message}`);
  }
});
