import { join } from "std:path";
import {
  fnEnd,
  fnStart,
  formatFunctions,
  functionCosts,
  functionDisplayName,
  newFunctionTimings,
  newSession,
  newTimings,
  type Session,
} from "../../src/compilation.fsh";
import {
  compiledKept,
  expandTimingsArg,
  expandTimingsArgs,
} from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { FILE_SPAN } from "../../src/program.fsh";
import { removed, same, scratch, write } from "./support.fsh";

function spend(session: Mut<Session>, ms: f64): void {
  if (session.timings === undefined) return;
  session.timings.manual = (session.timings.manual ?? 0) + ms;
}

test("expandTimingsArg accepts --timings and --timings=functions and rejects unknown views", () => {
  const plain = expandTimingsArg("--timings");
  assert(plain.error === undefined, "plain --timings should succeed");
  same(JSON.stringify(plain.args), '["--timings"]', "plain --timings");

  const fns = expandTimingsArg("--timings=functions");
  assert(fns.error === undefined, "--timings=functions should succeed");
  same(
    JSON.stringify(fns.args),
    '["--timings","--timings-functions"]',
    "--timings=functions expansion",
  );

  const bad = expandTimingsArg("--timings=bogus");
  assert(bad.error !== undefined, "--timings=bogus should fail");
  same(
    bad.error!,
    "fishc: '--timings=bogus' isn't a timings view; give '--timings' or '--timings=functions'",
    "invalid timings view error",
  );

  const other = expandTimingsArg("--release");
  assert(other.error === undefined, "unrelated flag passes through");
  same(JSON.stringify(other.args), '["--release"]', "unrelated flag");
});

test("expandTimingsArgs ignores --timings=* arguments after --", () => {
  const bogusChild = expandTimingsArgs([
    "run",
    "foo.fsh",
    "--",
    "--timings=bogus",
  ]);
  assert(
    bogusChild.error === undefined,
    "--timings=bogus after -- should not fail",
  );
  same(
    JSON.stringify(bogusChild.args),
    '["run","foo.fsh","--","--timings=bogus"]',
    "child --timings=bogus preserved verbatim",
  );

  const fnChild = expandTimingsArgs([
    "run",
    "foo.fsh",
    "--",
    "--timings=functions",
  ]);
  assert(
    fnChild.error === undefined,
    "--timings=functions after -- should not fail",
  );
  same(
    JSON.stringify(fnChild.args),
    '["run","foo.fsh","--","--timings=functions"]',
    "child --timings=functions not expanded",
  );

  const both = expandTimingsArgs([
    "run",
    "--timings=functions",
    "foo.fsh",
    "--",
    "--timings=bogus",
  ]);
  assert(
    both.error === undefined,
    "compiler --timings=functions before -- and child --timings=bogus after --",
  );
  same(
    JSON.stringify(both.args),
    '["run","--timings","--timings-functions","foo.fsh","--","--timings=bogus"]',
    "expands before -- and preserves after --",
  );

  const badCompiler = expandTimingsArgs([
    "run",
    "--timings=bogus",
    "foo.fsh",
    "--",
    "--timings=functions",
  ]);
  assert(
    badCompiler.error !== undefined,
    "invalid --timings=bogus before -- still fails",
  );
});

test("functionDisplayName strips generic type arguments from class method names", () => {
  same(functionDisplayName("fib"), "fib", "plain function");
  same(functionDisplayName("Box.get"), "Box.get", "non-generic method");
  same(functionDisplayName("Box<i64>.get"), "Box.get", "single generic arg");
  same(
    functionDisplayName("Box<Map<string, i64>>.get"),
    "Box.get",
    "nested generic arg",
  );
  same(
    functionDisplayName("Box<string>.constructor"),
    "Box.constructor",
    "generic constructor",
  );
  same(
    functionDisplayName("Outer<i64>.Inner<string>.run"),
    "Outer.Inner.run",
    "multiple generic segments",
  );
});

test("fnStart and fnEnd are zero-cost no-ops when timings or timings.functions is off", () => {
  let noTimings = newSession();
  const s0 = fnStart(noTimings);
  assert(!s0.timing, "no timings -> timing is false");
  fnEnd(noTimings, 0, "main", "check", s0);
  assert(noTimings.timings === undefined, "session.timings stays undefined");

  let plainTimings = newSession();
  let t = newTimings();
  t.manual = 0;
  plainTimings.timings = t;
  const s1 = fnStart(plainTimings);
  assert(!s1.timing, "plain timings without functions -> timing is false");
  spend(plainTimings, 10);
  fnEnd(plainTimings, 0, "main", "check", s1);
  assert(
    plainTimings.timings!.functions === undefined,
    "functions collector stays undefined",
  );
  assert(functionCosts(plainTimings.timings!).length === 0, "no function costs");
  same(formatFunctions(plainTimings.timings!, 20), "", "empty formatted table");
});

test("fnStart and fnEnd record nested check, codegen, generic instances, sorting and formatting", () => {
  let t = newTimings();
  t.manual = 0;
  t.functions = newFunctionTimings();
  const lib = FILE_SPAN as usize;
  t.names.set(0, "main.fsh");
  t.names.set(lib, "lib.fsh");
  let session = newSession();
  session.timings = t;

  // Checking main triggers checking id (generic, 3 instances) and Box<T>.get (2 instances).
  const checkMain = fnStart(session);
  spend(session, 5);
  const checkId1 = fnStart(session);
  spend(session, 10);
  fnEnd(session, lib + 10, "id", "check", checkId1);
  const checkId2 = fnStart(session);
  spend(session, 8);
  fnEnd(session, lib + 10, "id", "check", checkId2);
  const checkId3 = fnStart(session);
  spend(session, 7);
  fnEnd(session, lib + 10, "id", "check", checkId3);
  const checkBox1 = fnStart(session);
  spend(session, 6);
  fnEnd(session, lib + 40, "Box<i64>.get", "check", checkBox1);
  const checkBox2 = fnStart(session);
  spend(session, 4);
  fnEnd(session, lib + 40, "Box<string>.get", "check", checkBox2);
  spend(session, 3);
  fnEnd(session, 12, "main", "check", checkMain);

  // Codegen emits each instance.
  const cgId1 = fnStart(session);
  spend(session, 2);
  fnEnd(session, lib + 10, "id", "codegen", cgId1);
  const cgId2 = fnStart(session);
  spend(session, 3);
  fnEnd(session, lib + 10, "id", "codegen", cgId2);
  const cgId3 = fnStart(session);
  spend(session, 5);
  fnEnd(session, lib + 10, "id", "codegen", cgId3);

  const cgBox1 = fnStart(session);
  spend(session, 4);
  fnEnd(session, lib + 40, "Box<i64>.get", "codegen", cgBox1);
  const cgBox2 = fnStart(session);
  spend(session, 1);
  fnEnd(session, lib + 40, "Box<string>.get", "codegen", cgBox2);

  const cgMain = fnStart(session);
  spend(session, 2);
  fnEnd(session, 12, "main", "codegen", cgMain);

  const costs = functionCosts(session.timings!);
  same(
    JSON.stringify(costs),
    JSON.stringify([
      {
        name: "id",
        file: "lib.fsh",
        check: 25,
        codegen: 10,
        total: 35,
        instances: 3,
      },
      {
        name: "Box.get",
        file: "lib.fsh",
        check: 10,
        codegen: 5,
        total: 15,
        instances: 2,
      },
      {
        name: "main",
        file: "main.fsh",
        check: 8,
        codegen: 2,
        total: 10,
        instances: 1,
      },
    ]),
    "sorted function costs with nested check time subtracted",
  );

  const table = formatFunctions(session.timings!, 2);
  assert(table.startsWith("function "), `table header: ${table}`);
  assert(table.includes("check"), `table has check column: ${table}`);
  assert(table.includes("codegen"), `table has codegen column: ${table}`);
  assert(table.includes("total"), `table has total column: ${table}`);
  assert(table.includes("instances"), `table has instances column: ${table}`);
  assert(
    table.includes("1 more functions; --timings-json <path> lists every one"),
    `table truncation note: ${table}`,
  );
  const idPos = table.indexOf("id ");
  const boxPos = table.indexOf("Box.get ");
  assert(idPos > 0 && boxPos > idPos, `id should appear before Box.get: ${table}`);
});

test("compiledKept collects per-function check, codegen and generic instance counts without altering IR", () => {
  const dir = scratch("fish-fn-timings-");
  const file = join(dir, "main.fsh");
  write(
    file,
    `function id<T>(x: T): T { return x; }
class Box<T> {
  constructor(public v: T) {}
  get(): Ref<T> { return this.v; }
}
function main() {
  const a = id(1);
  const b = id("hi");
  const c = id(true);
  const b1 = new Box<i64>(a);
  const b2 = new Box<string>(b);
  console.log(b1.get(), b2.get(), c);
}
`,
  );

  try {
    // Zero-cost run (timings off)
    let lookedOff: string[] = [];
    let sOff = cachedSession();
    sOff.checkCache = false;
    const off = compiledKept(
      sOff,
      file,
      false,
      "unwind",
      false,
      false,
      lookedOff,
      undefined,
      undefined,
    );
    assert(
      off.kept.checked.tables.session.timings === undefined,
      "zero-cost run leaves timings undefined",
    );

    // Function-timed run (--timings=functions)
    let lookedOn: string[] = [];
    let sOn = cachedSession();
    sOn.checkCache = false;
    let t = newTimings();
    t.functions = newFunctionTimings();
    sOn.timings = t;
    const on = compiledKept(
      sOn,
      file,
      false,
      "unwind",
      false,
      false,
      lookedOn,
      undefined,
      undefined,
    );

    same(
      on.ir.join("\n"),
      off.ir.join("\n"),
      "IR with --timings=functions matches zero-cost IR",
    );

    const costs = functionCosts(on.kept.checked.tables.session.timings!);
    const idCost = costs.find((c) => c.name === "id");
    assert(
      idCost !== undefined,
      `id missing from functionCosts: ${JSON.stringify(costs)}`,
    );
    assert(
      idCost!.instances === 3,
      `id instantiated ${idCost!.instances} times, expected 3`,
    );
    assert(idCost!.check >= 0 && idCost!.codegen >= 0, "id timings non-negative");

    const boxGet = costs.find((c) => c.name === "Box.get");
    assert(
      boxGet !== undefined,
      `Box.get missing from functionCosts: ${JSON.stringify(costs)}`,
    );
    assert(
      boxGet!.instances === 2,
      `Box.get instantiated ${boxGet!.instances} times, expected 2`,
    );

    const mainCost = costs.find((c) => c.name === "main");
    assert(
      mainCost !== undefined,
      `main missing from functionCosts: ${JSON.stringify(costs)}`,
    );
    assert(
      mainCost!.instances === 1,
      `main instantiated ${mainCost!.instances} times, expected 1`,
    );

    for (let i: usize = 1; i < costs.length; i++)
      assert(
        costs[i - 1]!.total >= costs[i]!.total,
        "functionCosts must be sorted descending by total time",
      );
  } catch (e) {
    assert(false, (e as { message: string }).message);
  }

  removed(dir);
});
