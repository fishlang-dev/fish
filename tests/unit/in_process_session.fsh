// Verifies the shared in-process compiler session: std section caching across sequential
// compile, check, and analyze calls, full per-compile isolation of errors, warnings, and
// build flags, and multi-file project compilation with temp-dir cleanup.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import {
  analyzeInProcess,
  checkInProcess,
  compileInProcess,
  compileProjectInProcess,
  InProcessSession,
  resetSharedSession,
  sharedStdParses,
} from "./inprocess.fsh";
import { removed, scratch } from "./support.fsh";

test("sequential compile and analyze calls share kept std without re-parsing", () => {
  let session = new InProcessSession();
  assert(session.stdParses() === 0, "fresh session starts with 0 std parses");
  assert(
    session.stdKeptSections() === 0,
    "fresh session starts with 0 kept std sections",
  );

  const first = session.compile(
    `function main() {\n  console.log("one");\n}\n`,
  );
  assert(first.ok, `first compile failed:\n${first.errorText}`);
  assert(
    first.ir.includes('define internal void @"fsh.main"()'),
    "expected fsh.main in first IR",
  );
  assert(
    first.stdParsesDelta > 0,
    `expected first compile to parse std, got delta ${first.stdParsesDelta}`,
  );
  const afterFirst = session.stdParses();
  assert(
    session.stdKeptSections() > 0,
    "expected eager std cache to keep parsed sections after first compile",
  );

  const second = session.compile(
    `function add(a: i64, b: i64): i64 {\n  return a + b;\n}\nfunction main() {\n  console.log(add(2, 3));\n}\n`,
  );
  assert(second.ok, `second compile failed:\n${second.errorText}`);
  assert(
    second.ir.includes('define internal i64 @"fsh.add"'),
    "expected fsh.add in second IR",
  );
  assert(
    second.stdParsesDelta === 0,
    `expected 0 std parses on second compile, got ${second.stdParsesDelta}`,
  );
  assert(
    session.stdParses() === afterFirst,
    `expected total std parses to stay ${afterFirst}, got ${session.stdParses()}`,
  );

  const third = session.analyze(
    `export function greet(name: string): string {\n  return "hi " + name;\n}\n`,
  );
  assert(third.ok, `analyze failed:\n${third.errorText}`);
  assert(third.checked !== undefined, "expected checked result from analyze");
  assert(
    third.stdParsesDelta === 0,
    `expected 0 std parses on analyze after compile, got ${third.stdParsesDelta}`,
  );

  const fourth = session.check(
    `function main() {\n  console.log(42);\n}\n`,
  );
  assert(fourth.ok, `check failed:\n${fourth.errorText}`);
  assert(
    fourth.stdParsesDelta === 0,
    `expected 0 std parses on check after compile, got ${fourth.stdParsesDelta}`,
  );
});

test("errors, warnings, and per-call build flags do not leak between sequential compiles", () => {
  let session = new InProcessSession();

  // Warm std first.
  const warm = session.check(`function main() {\n  console.log(1);\n}\n`);
  assert(warm.ok, warm.errorText);
  const warmParses = session.stdParses();

  // Failing compile should report an error and not corrupt subsequent compiles.
  const bad = session.compile(
    `function main() {\n  const x: i64 = "not a number";\n  console.log(x);\n}\n`,
  );
  assert(!bad.ok, "expected type error to fail compile");
  assert(bad.error !== undefined, "expected CompileError object");
  assert(bad.errorText.includes("error["), bad.errorText);

  // Clean compile after error succeeds with zero errors, zero warnings, and warm std.
  const clean = session.compile(`function main() {\n  console.log(2);\n}\n`);
  assert(clean.ok, `clean compile after error failed:\n${clean.errorText}`);
  assert(
    clean.warnings.length === 0,
    `unexpected warnings after error:\n${clean.warningText}`,
  );
  assert(
    session.stdParses() === warmParses,
    "std cache should remain warm across failing compiles",
  );

  // Warning-producing check does not leak warnings into the next check.
  const warned = session.check(
    `function main() {\n  let unused = 123;\n  console.log(3);\n}\n`,
  );
  assert(warned.ok, warned.errorText);
  assert(
    warned.warnings.length > 0 && warned.warningText.includes("warning["),
    `expected warning for unused local, got:\n${warned.warningText}`,
  );

  const afterWarn = session.check(`function main() {\n  console.log(4);\n}\n`);
  assert(afterWarn.ok, afterWarn.errorText);
  assert(
    afterWarn.warnings.length === 0 && afterWarn.warningText === "",
    `warnings leaked into subsequent check:\n${afterWarn.warningText}`,
  );

  // Per-call build flags (std:build) do not leak from one compile to the next.
  const flagSrc = `import { flags, target } from "std:build";
function main() {
  if (comptime flags.has("featureA") && target.release) {
    console.log("enabled");
  } else {
    console.log("disabled");
  }
}
`;
  const withFlag = session.compile(flagSrc, {
    release: true,
    flags: [{ name: "featureA", value: null }],
  });
  assert(withFlag.ok, `flag compile failed:\n${withFlag.errorText}`);
  assert(
    withFlag.ir.includes("enabled") && !withFlag.ir.includes("disabled"),
    "expected enabled branch when featureA + release set",
  );

  const withoutFlag = session.compile(flagSrc);
  assert(withoutFlag.ok, `default compile failed:\n${withoutFlag.errorText}`);
  assert(
    withoutFlag.ir.includes("disabled") && !withoutFlag.ir.includes("enabled"),
    "expected disabled branch when flags are reset",
  );
});

test("multi-file project compilation and module-level shared helpers reuse std", () => {
  resetSharedSession();
  const res = compileProjectInProcess([
    [
      "lib/math.fsh",
      `export function square(n: i64): i64 {\n  return n * n;\n}\n`,
    ],
    [
      "main.fsh",
      `import { square } from "./lib/math.fsh";\nfunction main() {\n  console.log(square(7));\n}\n`,
    ],
  ]);
  assert(res.ok, `project compile failed:\n${res.errorText}`);
  assert(
    res.ir.includes('define internal i64 @"fsh.square"') ||
      res.ir.includes("fsh.square"),
    "expected square function in multi-file IR",
  );
  const afterProject = sharedStdParses();
  assert(afterProject > 0, "expected shared session to have parsed std");

  const next = compileInProcess(`function main() {\n  console.log(99);\n}\n`);
  assert(next.ok, next.errorText);
  assert(
    next.stdParsesDelta === 0,
    `expected 0 std parses in shared helper, got ${next.stdParsesDelta}`,
  );

  const dir = scratch("fish-inproc-analyze-");
  try {
    const depPath = join(dir, "dep.fsh");
    try {
      writeFileSync(
        depPath,
        `export function helper(): string {\n  return "on disk";\n}\n`,
      );
    } catch (e) {
      assert(false, `can't write ${depPath}: ${e.message}`);
    }
    const analyzed = analyzeInProcess(
      `import { helper } from "./dep.fsh";\nexport function run(): i64 {\n  return helper();\n}\n`,
      { file: join(dir, "main.fsh") },
      (path) =>
        path.endsWith("dep.fsh")
          ? `export function helper(): i64 {\n  return 11;\n}\n`
          : undefined,
    );
    assert(analyzed.ok, `virtual analyze failed:\n${analyzed.errorText}`);
    assert(
      analyzed.stdParsesDelta === 0,
      `expected 0 std parses in virtual analyze, got ${analyzed.stdParsesDelta}`,
    );
  } finally {
    removed(dir);
  }

  const checked = checkInProcess(`function main() {\n  console.log(0);\n}\n`);
  assert(checked.ok, checked.errorText);
  assert(
    checked.stdParsesDelta === 0,
    `expected 0 std parses in shared check, got ${checked.stdParsesDelta}`,
  );
});
