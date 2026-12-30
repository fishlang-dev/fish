// `fishc port --converge`: restoring `todo()` skeleton bodies and applying trial-verified borrow,
// move, and mutability fixes with a step limit until each body compiles or stops improving.
import { spawnSync } from "std:child_process";
import { readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { helpOf } from "../../src/commands.fsh";
import {
  convergePort,
  DEFAULT_CONVERGE_STEPS,
  formatConverge,
  formatPort,
  skeleton,
} from "../../src/port.fsh";
import { fishc, removed, root, scratch, text, type Ran } from "./support.fsh";

function checkedAsProgram(dir: string, name: string): Ran {
  const program = join(dir, `${name.slice(0, -4)}_main.fsh`);
  try {
    writeFileSync(
      program,
      `${readFileSync(join(dir, name), "utf8")}\nfunction main() {\n}\n`,
    );
  } catch (e) {
    assert(false, `can't write ${program}: ${e.message}`);
  }
  return fishc(root(), ["check", program]);
}

const FIXABLE = `export class Bag {
  items: number[];
  constructor(items: number[]) {
    this.items = items;
  }
}

export function pushOne(xs: number[]): void {
  xs.push(1);
}

export function make(): number[] {
  const items: number[] = [1, 2];
  pushOne(items);
  return items;
}

export function pack(xs: number[]): Bag {
  return new Bag(xs);
}

export function duplicate(): number {
  const data: number[] = [1, 2, 3];
  const a = pack(data);
  const b = pack(data);
  return a.items[0]! + b.items[2]!;
}
`;

test(
  "convergePort fixes mutability and move errors in skeleton todo() bodies and produces compilable code",
  () => {
    const dir = scratch("port-converge-fixable-");
    try {
      writeFileSync(join(dir, "app.ts"), FIXABLE);

      // Plain skeleton leaves `make` (const -> let) and `duplicate` (move -> clone) as todo().
      const sk = skeleton(dir, undefined);
      const skReport = formatPort(sk);
      assert(sk.unparsed.length === 0 && sk.skeletons.length === 1, skReport);
      const before = readFileSync(join(dir, "app.fsh"), "utf8");
      assert(before.includes("todo("), `expected todo() in skeleton:\n${before}`);
      assert(
        sk.skeletons[0]!.stubbed.length >= 2,
        `expected at least 2 stubbed bodies:\n${skReport}`,
      );

      // Converging the skeleton restores both bodies and applies trial-verified fixes.
      const report = convergePort(dir, undefined, false, DEFAULT_CONVERGE_STEPS);
      const formatted = formatConverge(report);
      assert(report.unparsed.length === 0 && report.results.length === 1, formatted);
      assert(
        report.results[0]!.converged.length >= 2 &&
          report.results[0]!.remaining.length === 0,
        formatted,
      );

      const after = readFileSync(join(dir, "app.fsh"), "utf8");
      assert(!after.includes("todo("), `expected no todo() left:\n${after}`);
      assert(
        after.includes("let items"),
        `expected const -> let fix in make():\n${after}`,
      );
      assert(
        after.includes(".clone()"),
        `expected .clone() fix in duplicate():\n${after}`,
      );

      // Converged file checks cleanly and runs with expected output.
      const checked = checkedAsProgram(dir, "app.fsh");
      assert(checked.code === 0, checked.err);

      const runner = join(dir, "run_main.fsh");
      writeFileSync(
        runner,
        `import { make, duplicate } from "./app.fsh";\nfunction main() {\n  const m = make();\n  console.log(m.length, duplicate());\n}\n`,
      );
      const bin = join(dir, "app_bin");
      const built = fishc(root(), ["build", runner, "-o", bin]);
      assert(built.code === 0, `build failed:\n${built.err}`);
      const ran = spawnSync(bin, [], { cwd: dir });
      assert(
        ran.status === 0 && text(ran.stdout).trim() === "3 4",
        `unexpected runtime output: ${text(ran.stdout)}`,
      );
    } catch (e) {
      assert(false, `convergePort threw: ${e.message}`);
    } finally {
      removed(dir);
    }
  },
  { timeout: 120_000 },
);

const BORROW_TS = `export function total(xs: number[]): number {
  let sum: number = 0;
  for (const x of xs) sum += x;
  return sum;
}

export function twice(xs: number[]): number {
  const a = total(xs);
  const b = total(xs);
  return a + b;
}
`;

const BORROW_SKELETON = `export function total(xs: number[]): number {
  let sum: number = 0;
  for (const x of xs) sum += x;
  return sum;
}

export function twice(xs: number[]): number {
  todo("E0201 use of moved value");
}
`;

test(
  "convergePort upgrades callee parameter to Ref<T> borrow when converging an existing skeleton",
  () => {
    const dir = scratch("port-converge-borrow-");
    try {
      writeFileSync(join(dir, "borrow.ts"), BORROW_TS);
      writeFileSync(join(dir, "borrow.fsh"), BORROW_SKELETON);

      const report = convergePort(dir, undefined, false, DEFAULT_CONVERGE_STEPS);
      const formatted = formatConverge(report);
      assert(report.results.length === 1, formatted);
      assert(
        report.results[0]!.converged.length === 1 &&
          report.results[0]!.converged[0]!.name === "twice" &&
          report.results[0]!.remaining.length === 0,
        formatted,
      );

      const after = readFileSync(join(dir, "borrow.fsh"), "utf8");
      assert(!after.includes("todo("), after);
      assert(
        after.includes("function total(xs: Ref<number[]>): number"),
        `expected Ref<number[]> borrow on total:\n${after}`,
      );
      assert(!after.includes(".clone()"), `should prefer borrow over clone:\n${after}`);

      const checked = checkedAsProgram(dir, "borrow.fsh");
      assert(checked.code === 0, checked.err);
    } catch (e) {
      assert(false, `convergePort threw: ${e.message}`);
    } finally {
      removed(dir);
    }
  },
  { timeout: 120_000 },
);

const MIXED = `export function pushOne(xs: number[]): void {
  xs.push(1);
}

export function make(): number[] {
  const items: number[] = [1, 2];
  pushOne(items);
  return items;
}

export function later(): string {
  return eval("'x'");
}
`;

test(
  "convergePort converges fixable bodies directly from .ts and reports unfixable bodies without looping",
  () => {
    const dir = scratch("port-converge-mixed-");
    try {
      writeFileSync(join(dir, "mixed.ts"), MIXED);

      const report = convergePort(dir, undefined, false, DEFAULT_CONVERGE_STEPS);
      const formatted = formatConverge(report);
      assert(report.results.length === 1, formatted);
      assert(
        report.results[0]!.converged.length === 1 &&
          report.results[0]!.converged[0]!.name === "make",
        formatted,
      );
      assert(
        report.results[0]!.remaining.length === 1 &&
          report.results[0]!.remaining[0]!.name === "later" &&
          !report.results[0]!.remaining[0]!.hitLimit,
        formatted,
      );
      assert(
        formatted.includes("1 body converged") &&
          formatted.includes("1 body remaining") &&
          formatted.includes("stopped improving") &&
          formatted.includes("later"),
        formatted,
      );

      const after = readFileSync(join(dir, "mixed.fsh"), "utf8");
      assert(after.includes("let items"), after);
      assert(after.includes("todo("), after);
      assert(!after.includes("eval("), after);

      const checked = checkedAsProgram(dir, "mixed.fsh");
      assert(checked.code === 0, checked.err);
    } catch (e) {
      assert(false, `convergePort threw: ${e.message}`);
    } finally {
      removed(dir);
    }
  },
  { timeout: 120_000 },
);

test(
  "convergePort enforces maxSteps limit and reports step limit reached",
  () => {
    const dir = scratch("port-converge-limit-");
    try {
      writeFileSync(join(dir, "limit.ts"), MIXED);

      // With maxSteps = 0, `make` cannot apply its const -> let fix and hits the step limit.
      const limited = convergePort(dir, undefined, false, 0);
      const limitedText = formatConverge(limited);
      assert(limited.results.length === 1, limitedText);
      assert(limited.results[0]!.converged.length === 0, limitedText);
      const makeRem = limited.results[0]!.remaining.find(
        (r) => r.name === "make",
      );
      assert(
        makeRem !== undefined && makeRem!.hitLimit && makeRem!.steps === 0,
        limitedText,
      );
      assert(limitedText.includes("step limit 0 reached"), limitedText);

      // Re-running with maxSteps = 5 converges `make` while leaving `later` as todo().
      const next = convergePort(dir, undefined, false, 5);
      const nextText = formatConverge(next);
      assert(next.results.length === 1, nextText);
      assert(
        next.results[0]!.converged.length === 1 &&
          next.results[0]!.converged[0]!.name === "make" &&
          next.results[0]!.remaining.length === 1,
        nextText,
      );
    } catch (e) {
      assert(false, `convergePort threw: ${e.message}`);
    } finally {
      removed(dir);
    }
  },
  { timeout: 120_000 },
);

test("port CLI help documents --converge and --max-steps", () => {
  const help = helpOf("port") ?? "";
  assert(help.includes("--converge"), help);
  assert(help.includes("--max-steps"), help);
});
