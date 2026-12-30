// `fishc port --equiv`: opt-in equivalence tests running each ported pure function alongside its
// TypeScript original under Bun with deterministic generated inputs, reporting the first
// disagreeing input and passing over functions with I/O or side effects.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { helpOf } from "../../src/commands.fsh";
import {
  DEFAULT_EQUIV_SAMPLES,
  DEFAULT_EQUIV_SEED,
  equivPassed,
  equivPort,
  formatEquiv,
} from "../../src/port_equiv.fsh";
import { fishcPath, removed, scratch } from "./support.fsh";

const PURE_TS = `export type Point = {
  x: number;
  y: number;
};

export function add(a: number, b: number): number {
  return a + b;
}

export function clamp(val: number, lo: number, hi: number): number {
  const low = lo <= hi ? lo : hi;
  const high = lo <= hi ? hi : lo;
  if (val < low) return low;
  if (val > high) return high;
  return val;
}

export function greet(name: string, excited: boolean): string {
  const trimmed = name.trim();
  const who = trimmed.length === 0 ? "world" : trimmed;
  return excited ? "Hello, " + who + "!" : "Hello, " + who;
}

export function sumArray(xs: number[]): number {
  let total = 0;
  for (const x of xs) total += x;
  return total;
}

export function shiftPoint(p: Point, dx: number, dy: number): Point {
  return { x: p.x + dx, y: p.y + dy };
}

export function labelOrDefault(s: string | null): string {
  return s === null ? "none" : "[" + s + "]";
}
`;

const PURE_FSH = `export type Point = {
  x: number;
  y: number;
};

export function add(a: number, b: number): number {
  return a + b;
}

export function clamp(val: number, lo: number, hi: number): number {
  const low = lo <= hi ? lo : hi;
  const high = lo <= hi ? hi : lo;
  if (val < low) return low;
  if (val > high) return high;
  return val;
}

export function greet(name: Ref<string>, excited: boolean): string {
  const trimmed = name.trim();
  const who = trimmed.length === 0 ? "world" : trimmed;
  return excited ? "Hello, " + who + "!" : "Hello, " + who;
}

export function sumArray(xs: Ref<number[]>): number {
  let total: number = 0;
  for (const x of xs) total += x;
  return total;
}

export function shiftPoint(p: Ref<Point>, dx: number, dy: number): Point {
  return { x: p.x + dx, y: p.y + dy };
}

export function labelOrDefault(s: string | null): string {
  return s === null ? "none" : "[" + s! + "]";
}
`;

test(
  "equivPort passes matching pure functions across primitives, strings, arrays, objects, and nullables",
  () => {
    const dir = scratch("port-equiv-pure-");
    try {
      writeFileSync(join(dir, "math.ts"), PURE_TS);
      writeFileSync(join(dir, "math.fsh"), PURE_FSH);

      const report = equivPort(dir, undefined, fishcPath(), {
        samples: DEFAULT_EQUIV_SAMPLES,
        seed: DEFAULT_EQUIV_SEED,
      });
      const text = formatEquiv(report);
      assert(equivPassed(report), text);
      assert(report.results.length === 1, text);
      const fns = report.results[0]!.functions.clone();
      assert(fns.length === 6, text);
      for (const fn of fns) {
        assert(
          fn.status === "pass" && fn.tested === DEFAULT_EQUIV_SAMPLES,
          `${fn.name} failed:\n${text}`,
        );
      }
      assert(text.includes("6 passed, 0 failed, 0 passed over"), text);
    } catch (e) {
      assert(false, `equivPort threw: ${e.message}`);
    } finally {
      removed(dir);
    }
  },
  { timeout: 120_000 },
);

const DISAGREE_TS = `export function same(x: number): number {
  return x * 2;
}

export function bump(x: number): number {
  return x + 2;
}

export function firstOrZero(xs: number[]): number {
  return xs.length === 0 ? 0 : xs[0]! + 1;
}
`;

const DISAGREE_FSH = `export function same(x: number): number {
  return x * 2;
}

export function bump(x: number): number {
  return x + 1;
}

export function firstOrZero(xs: Ref<number[]>): number {
  return xs.length === 0 ? 0 : xs[0]! + 2;
}
`;

test(
  "equivPort reports the first disagreeing input, TS output, and Fish output",
  () => {
    const dir = scratch("port-equiv-disagree-");
    try {
      writeFileSync(join(dir, "diff.ts"), DISAGREE_TS);
      writeFileSync(join(dir, "diff.fsh"), DISAGREE_FSH);

      const report = equivPort(dir, undefined, fishcPath(), {
        samples: 12,
        seed: 7,
      });
      const text = formatEquiv(report);
      assert(!equivPassed(report), text);
      assert(report.results.length === 1, text);
      const fns = report.results[0]!.functions.clone();
      assert(fns.length === 3, text);

      const sameFn = fns.find((f) => f.name === "same");
      assert(
        sameFn !== undefined && sameFn!.status === "pass" && sameFn!.tested === 12,
        text,
      );

      // `bump` disagrees immediately on input #1: (0) -> TS 2 vs Fish 1.
      const bumpFn = fns.find((f) => f.name === "bump");
      assert(bumpFn !== undefined && bumpFn!.status === "fail", text);
      assert(bumpFn!.tested === 1, text);
      assert(bumpFn!.failingInput === "(0)", text);
      assert(bumpFn!.tsOutput === "2", text);
      assert(bumpFn!.fishOutput === "1", text);

      // `firstOrZero` agrees on input #1 ([]) -> 0, and disagrees on input #2 ([-1]).
      const firstFn = fns.find((f) => f.name === "firstOrZero");
      assert(firstFn !== undefined && firstFn!.status === "fail", text);
      assert(firstFn!.tested === 2, text);
      assert(firstFn!.failingInput === "([-1])", text);
      assert(firstFn!.tsOutput === "0", text);
      assert(firstFn!.fishOutput === "1", text);

      assert(text.includes("FAIL bump"), text);
      assert(text.includes("input:  (0)"), text);
      assert(text.includes("ts/bun: 2"), text);
      assert(text.includes("fish:   1"), text);
    } catch (e) {
      assert(false, `equivPort threw: ${e.message}`);
    } finally {
      removed(dir);
    }
  },
  { timeout: 120_000 },
);

const EFFECTS_TS = `import { readFileSync } from "fs";

let counter = 0;

function helperLog(x: number): number {
  console.log(x);
  return x;
}

export function pureDouble(x: number): number {
  return x + x;
}

export function logAndAdd(x: number): number {
  console.log(x);
  return x + 1;
}

export async function fetchLater(x: number): Promise<number> {
  return x + 1;
}

export function nowPlus(x: number): number {
  return (Date.now() as number) + x;
}

export function readLen(path: string): number {
  return readFileSync(path, "utf8").length;
}

export function nextCount(step: number): number {
  counter += step;
  return counter;
}

export function randomScale(x: number): number {
  return x * Math.random();
}

export function indirectLog(x: number): number {
  return helperLog(x) + 1;
}

export function pushInPlace(xs: number[]): number {
  xs.push(1);
  return xs.length;
}
`;

const EFFECTS_FSH = `import { readFileSync } from "std:fs";

const counter = new Atomic<i64>(0);

function helperLog(x: number): number {
  console.log(x);
  return x;
}

export function pureDouble(x: number): number {
  return x + x;
}

export function logAndAdd(x: number): number {
  console.log(x);
  return x + 1;
}

export async function fetchLater(x: number): Promise<number> {
  return x + 1;
}

export function nowPlus(x: number): number {
  return (Date.now() as number) + x;
}

/** @throws {IoError} */
export function readLen(path: string): number {
  return readFileSync(path, "utf8").length as number;
}

export function nextCount(step: number): number {
  const prev = counter.add(step as i64);
  return (prev + (step as i64)) as number;
}

export function randomScale(x: number): number {
  return x * Math.random();
}

export function indirectLog(x: number): number {
  return helperLog(x) + 1;
}

export function pushInPlace(xs: Mut<number[]>): number {
  xs.push(1);
  return xs.length as number;
}
`;

test(
  "equivPort passes over functions with I/O, async, nondeterminism, mutable globals, or Mut params",
  () => {
    const dir = scratch("port-equiv-effects-");
    try {
      writeFileSync(join(dir, "effects.ts"), EFFECTS_TS);
      writeFileSync(join(dir, "effects.fsh"), EFFECTS_FSH);

      const report = equivPort(dir, undefined, fishcPath(), {
        samples: 10,
        seed: 1,
      });
      const text = formatEquiv(report);
      assert(equivPassed(report), text);
      assert(report.results.length === 1, text);
      const fns = report.results[0]!.functions.clone();

      const pureFn = fns.find((f) => f.name === "pureDouble");
      assert(
        pureFn !== undefined && pureFn!.status === "pass" && pureFn!.tested === 10,
        text,
      );

      const skippedNames = [
        "logAndAdd",
        "fetchLater",
        "nowPlus",
        "readLen",
        "nextCount",
        "randomScale",
        "indirectLog",
        "pushInPlace",
      ];
      for (const name of skippedNames) {
        const found = fns.find((f) => f.name === name);
        assert(
          found !== undefined &&
            found!.status === "skip" &&
            (found!.reason ?? "").includes("passed over (I/O or side effects"),
          `expected ${name} to be passed over for I/O or side effects:\n${text}`,
        );
      }
      assert(text.includes("1 passed, 0 failed, 8 passed over"), text);
    } catch (e) {
      assert(false, `equivPort threw: ${e.message}`);
    } finally {
      removed(dir);
    }
  },
  { timeout: 120_000 },
);

test("port CLI help documents --equiv, --samples, and --seed", () => {
  const help = helpOf("port") ?? "";
  assert(help.includes("--equiv"), help);
  assert(help.includes("--samples"), help);
  assert(help.includes("--seed"), help);
});
