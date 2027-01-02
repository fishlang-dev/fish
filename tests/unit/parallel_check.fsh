// Unit tests for deterministic parallel body checking across worker threads.
// Verifies partitioning, diagnostic merging, byte-identical LLVM IR across checkWorkers=1/2/4
// on multi-module programs with generics, classes, closures, and cross-module calls, identical
// multi-module diagnostics regardless of worker count, and zero leaks under FISH_LEAKS=1.
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { check, checkAsync } from "../../src/check.fsh";
import { codegenChecked } from "../../src/codegen.fsh";
import { newCompilation } from "../../src/compilation.fsh";
import { catalogued, CompileError } from "../../src/diag.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import {
  capCheckWorkers,
  CheckWorkerOutcome,
  compareDiagnostics,
  MAX_CHECK_WORKERS,
  mergeWorkerOutcomes,
  partitionCheckWork,
  resolveCheckWorkers,
} from "../../src/parallel_check.fsh";
import { parse } from "../../src/parser.fsh";
import { checkedSourceAsync } from "../../src/queries.fsh";
import { same } from "./support.fsh";

async function emitIrWithCheckWorkers(
  src: string,
  checkWorkers: usize,
  release: boolean = false,
): Promise<{ ir: string; parallelMerged: usize }> {
  try {
    let session = cachedSession();
    session.checkWorkers = checkWorkers;
    session.moveWorkers = 1;
    let compilation = newCompilation(session);
    const program = parse(src, compilation.ids);
    const checked = await checkAsync(compilation, program, false);
    const parallelMerged = checked.tables.parallelMerged;
    const done = codegenChecked(checked, {
      src,
      file: "parallel_check_test.fsh",
      release,
      panic: "unwind",
      keep: false,
    });
    return { ir: done.ir.join("\n"), parallelMerged };
  } catch (e) {
    assert(
      false,
      `emitIrWithCheckWorkers(${checkWorkers}) failed: ${e.message}`,
    );
    return { ir: "", parallelMerged: 0 };
  }
}

function emitIrSync(src: string, release: boolean = false): string {
  try {
    let session = cachedSession();
    session.checkWorkers = 1;
    session.moveWorkers = 1;
    let compilation = newCompilation(session);
    const program = parse(src, compilation.ids);
    const checked = check(compilation, program, false);
    const done = codegenChecked(checked, {
      src,
      file: "parallel_check_test.fsh",
      release,
      panic: "unwind",
      keep: false,
    });
    return done.ir.join("\n");
  } catch (e) {
    assert(false, `emitIrSync failed: ${e.message}`);
    return "";
  }
}

test("partitionCheckWork distributes bodies and classes deterministically", () => {
  const parts = partitionCheckWork(7, 5, 3);
  same(String(parts.length), "3", "creates 3 partitions");
  same(parts[0]!.bodyIndices.join(","), "0,3,6", "worker 0 bodies");
  same(parts[1]!.bodyIndices.join(","), "1,4", "worker 1 bodies");
  same(parts[2]!.bodyIndices.join(","), "2,5", "worker 2 bodies");
  same(parts[0]!.classIndices.join(","), "0,3", "worker 0 classes");
  same(parts[1]!.classIndices.join(","), "1,4", "worker 1 classes");
  same(parts[2]!.classIndices.join(","), "2", "worker 2 classes");
  same(String(resolveCheckWorkers(undefined)), "1", "default is 1");
  same(String(resolveCheckWorkers(0)), "1", "0 clamps to 1");
  same(String(resolveCheckWorkers(4)), "4", "explicit count preserved");
  same(
    String(capCheckWorkers(999999, 100)),
    String(MAX_CHECK_WORKERS),
    "worker count capped at MAX_CHECK_WORKERS",
  );
  same(String(capCheckWorkers(8, 3)), "3", "worker count capped at totalWork");
});

test("mergeWorkerOutcomes deduplicates and sorts diagnostics independent of completion order", () => {
  const e1 = catalogued("E0101", "expr.typeNotAssignable", ["string", "i64"], 10, 20);
  const e2 = catalogued("E0101", "expr.typeNotAssignable", ["boolean", "i64"], 50, 60);
  const e3 = catalogued("E0101", "expr.typeNotAssignable", ["string", "i64"], 10, 20);
  const o0 = new CheckWorkerOutcome(0, 2, 1, [], [], [e2.clone()], [], [], [], [], false, undefined);
  const o1 = new CheckWorkerOutcome(1, 2, 1, [], [], [e1.clone()], [], [], [], [], false, undefined);
  const o2 = new CheckWorkerOutcome(2, 1, 0, [], [], [e3.clone()], [], [], [], [], false, undefined);
  const r0 = new CheckWorkerOutcome(0, 2, 1, [], [], [e2.clone()], [], [], [], [], false, undefined);
  const r1 = new CheckWorkerOutcome(1, 2, 1, [], [], [e1.clone()], [], [], [], [], false, undefined);
  const r2 = new CheckWorkerOutcome(2, 1, 0, [], [], [e3.clone()], [], [], [], [], false, undefined);

  const forward = mergeWorkerOutcomes([o0, o1, o2], []);
  const reversed = mergeWorkerOutcomes([r2, r1, r0], []);
  same(String(forward.errors.length), "2", "deduplicates identical span+message");
  same(String(reversed.errors.length), "2", "same count when reversed");
  same(
    String(compareDiagnostics(forward.errors[0]!, reversed.errors[0]!)),
    "0",
    "first error identical regardless of worker completion order",
  );
  same(
    String(compareDiagnostics(forward.errors[1]!, reversed.errors[1]!)),
    "0",
    "second error identical regardless of worker completion order",
  );
  assert(
    forward.errors[0]!.start < forward.errors[1]!.start,
    "sorted by source span start",
  );
});

test("multi-module program with generics, classes, closures, and cross-module calls produces byte-identical LLVM IR for workers 1, 2, and 4", async () => {
  try {
    const dir = mkdtempSync(join(tmpdir(), "fish-par-check-ir-"));
    try {
      writeFileSync(
        join(dir, "generics_mod.fsh"),
        `
export class Pair<A, B> {
  first: A;
  second: B;
  constructor(first: A, second: B) {
    this.first = first;
    this.second = second;
  }
  swap(this: Ref<this>): Pair<B, A> {
    return new Pair<B, A>(this.second.clone(), this.first.clone());
  }
}

export function identity<T>(value: T): T {
  return value;
}

export function mapSum(xs: Ref<i64[]>, factor: i64): i64 {
  const scale = (v: i64): i64 => v * factor;
  let total: i64 = 0;
  for (const x of xs) total += scale(x);
  return total;
}
`,
      );
      writeFileSync(
        join(dir, "service_mod.fsh"),
        `
import { Pair, identity, mapSum } from "./generics_mod.fsh";

export class Accumulator {
  label: string;
  values: i64[];
  constructor(label: string, values: i64[]) {
    this.label = label;
    this.values = values;
  }
  add(this: Mut<this>, v: i64): void {
    this.values.push(v);
  }
  score(this: Ref<this>, mult: i64): i64 {
    return mapSum(this.values, mult) + (this.label.length as i64);
  }
}

export function buildSummary(name: string, seed: i64): i64 {
  let acc = new Accumulator(identity<string>(name), [seed, seed + 1, seed + 2]);
  acc.add(seed * 2);
  const p = new Pair<i64, string>(acc.score(3), acc.label.clone());
  const q = p.swap();
  return q.second + (q.first.length as i64);
}
`,
      );
      writeFileSync(
        join(dir, "closures_mod.fsh"),
        `
import { identity } from "./generics_mod.fsh";

export function runClosures(base: i64): i64 {
  let acc: i64 = base;
  function bump(delta: i64): void {
    acc += delta;
  }
  bump(4);
  bump(6);
  const adjust = (k: i64): i64 => k + base;
  return identity<i64>(acc) + adjust(3);
}

export function foldValues(xs: i64[]): i64 {
  let out: i64 = 0;
  for (const v of xs) out += v;
  return out;
}
`,
      );
      const entry = join(dir, "main.fsh");
      const entrySrc = `
import { Pair, mapSum } from "./generics_mod.fsh";
import { Accumulator, buildSummary } from "./service_mod.fsh";
import { runClosures, foldValues } from "./closures_mod.fsh";

function stageOne(): i64 {
  return buildSummary("alpha", 5);
}

function stageTwo(): i64 {
  const acc = new Accumulator("beta", [1, 2, 3]);
  const p = new Pair<i64, i64>(acc.score(2), mapSum(acc.values, 4));
  return p.first + p.second;
}

function stageThree(): i64 {
  return runClosures(10) + foldValues([7, 8, 9]);
}

function main(): void {
  console.log(stageOne() + stageTwo() + stageThree());
}
`;
      writeFileSync(entry, entrySrc);

      const compileWithWorkers = async (
        workers: usize,
      ): Promise<{ ir: string; parallelMerged: usize }> => {
        try {
          let session = cachedSession();
          session.checkWorkers = workers;
          session.moveWorkers = 1;
          let compilation = newCompilation(session);
          let looked: string[] = [];
          const made = await checkedSourceAsync(
            compilation,
            entry,
            entrySrc,
            false,
            looked,
          );
          const parallelMerged = made.checked.tables.parallelMerged;
          const done = codegenChecked(made.checked, {
            src: entrySrc,
            file: entry,
            release: false,
            panic: "unwind",
            sources: [...made.loaded.sources],
            keep: false,
          });
          return { ir: done.ir.join("\n"), parallelMerged };
        } catch (e) {
          assert(
            false,
            `multi-module checkWorkers=${workers} failed: ${e.message}`,
          );
          return { ir: "", parallelMerged: 0 };
        }
      };

      const res1 = await compileWithWorkers(1);
      const res2 = await compileWithWorkers(2);
      const res4 = await compileWithWorkers(4);
      same(
        String(res1.parallelMerged),
        "0",
        "checkWorkers=1 merges 0 bodies from workers",
      );
      assert(
        res2.parallelMerged >= 3,
        `expected checkWorkers=2 to merge worker-checked bodies without re-checking on main, got ${res2.parallelMerged}`,
      );
      assert(
        res4.parallelMerged >= 3,
        `expected checkWorkers=4 to merge worker-checked bodies without re-checking on main, got ${res4.parallelMerged}`,
      );
      same(
        res2.ir,
        res1.ir,
        "checkWorkers=2 IR matches checkWorkers=1 byte-for-byte",
      );
      same(
        res4.ir,
        res1.ir,
        "checkWorkers=4 IR matches checkWorkers=1 byte-for-byte",
      );
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  } catch (e) {
    assert(false, `multi-module IR test fs error: ${e.message}`);
  }
});

test("single-file program with generics, classes, and closures matches sync check IR for workers 1, 2, and 4", async () => {
  const src = `
class Counter<T> {
  tag: T;
  count: i64;
  constructor(tag: T, count: i64) {
    this.tag = tag;
    this.count = count;
  }
  inc(this: Mut<this>, by: i64): void {
    this.count += by;
  }
  value(this: Ref<this>): i64 {
    return this.count;
  }
}

function wrap<T>(x: T): Counter<T> {
  return new Counter<T>(x, 1);
}

function f1(n: i64): i64 {
  let c = wrap<string>("one");
  c.inc(n);
  return c.value();
}

function f2(n: i64): i64 {
  let c = wrap<i64>(n);
  c.inc(2);
  const add = (k: i64): i64 => k + c.value();
  return add(3);
}

function f3(xs: i64[]): i64 {
  let sum: i64 = 0;
  for (const x of xs) sum += x;
  return sum;
}

function f4(a: i64, b: i64): i64 {
  let total: i64 = a * 2 + b;
  if (total > 10) total -= 3;
  return total;
}

function f5(xs: Ref<i64[]>): i64 {
  let prod: i64 = 1;
  for (const x of xs) prod += x * 2;
  return prod;
}

function mutateParam(s: string, extra: string): i64 {
  s = s + "-" + extra;
  return s.length as i64;
}

function main(): void {
  const nums = [1, 2, 3];
  console.log(
    f1(4) + f2(5) + f4(6, 7) + f5(nums) + f3(nums) + mutateParam("hi", "fish"),
  );
}
`;
  const irSync = emitIrSync(src);
  const res1 = await emitIrWithCheckWorkers(src, 1);
  const res2 = await emitIrWithCheckWorkers(src, 2);
  const res4 = await emitIrWithCheckWorkers(src, 4);
  same(String(res1.parallelMerged), "0", "checkWorkers=1 merges 0 bodies");
  assert(
    res2.parallelMerged >= 2,
    `expected checkWorkers=2 to merge bodies without re-checking, got ${res2.parallelMerged}`,
  );
  assert(
    res4.parallelMerged >= 2,
    `expected checkWorkers=4 to merge bodies without re-checking, got ${res4.parallelMerged}`,
  );
  same(res1.ir, irSync, "checkWorkers=1 matches sync check IR");
  same(res2.ir, res1.ir, "checkWorkers=2 matches checkWorkers=1 IR");
  same(res4.ir, res1.ir, "checkWorkers=4 matches checkWorkers=1 IR");
});

test("diagnostics on programs with errors in multiple modules are identical for workers 1, 2, and 4", async () => {
  try {
    const dir = mkdtempSync(join(tmpdir(), "fish-par-check-err-"));
    try {
      writeFileSync(
        join(dir, "mod_a.fsh"),
        `
export function badA(): i64 {
  const x: i64 = "not a number";
  return x;
}

export class BrokenA {
  value: i64;
  constructor(v: i64) {
    this.value = v;
  }
  badMethod(this: Ref<this>): i64 {
    return "wrong return";
  }
}
`,
      );
      writeFileSync(
        join(dir, "mod_b.fsh"),
        `
export function badB(flag: boolean): string {
  if (flag) return 42;
  return "ok";
}

export function badB2(): boolean {
  const n: boolean = 123;
  return n;
}
`,
      );
      const entry = join(dir, "main.fsh");
      const entrySrc = `
import { badA, BrokenA } from "./mod_a.fsh";
import { badB, badB2 } from "./mod_b.fsh";

function badMain(): i64 {
  const s: i64 = true;
  return s;
}

function main(): void {
  const a = new BrokenA(1);
  const msg = badB(badB2());
  console.log(badA() + a.badMethod() + badMain() + (msg.length as i64));
}
`;
      writeFileSync(entry, entrySrc);

      const collectErrors = async (workers: usize): Promise<string[]> => {
        let session = cachedSession();
        session.checkWorkers = workers;
        session.moveWorkers = 1;
        let compilation = newCompilation(session);
        let looked: string[] = [];
        try {
          await checkedSourceAsync(compilation, entry, entrySrc, false, looked);
          return [];
        } catch (e) {
          if (!(e instanceof CompileError))
            assert(false, `unexpected error: ${e.message}`);
          const err = e as CompileError;
          const list = err.errors.length > 0 ? err.errors : [err];
          return list.map((x) => `${x.code}@${x.start}-${x.end}:${x.message}`);
        }
      };

      const errs1 = await collectErrors(1);
      const errs2 = await collectErrors(2);
      const errs4 = await collectErrors(4);
      assert(
        errs1.length >= 4,
        `expected at least 4 multi-module errors, got ${errs1.length}: ${errs1.join(" | ")}`,
      );
      same(
        String(errs2.length),
        String(errs1.length),
        "workers=2 error count matches workers=1",
      );
      same(
        String(errs4.length),
        String(errs1.length),
        "workers=4 error count matches workers=1",
      );
      for (let i: usize = 0; i < errs1.length; i++) {
        same(
          errs2[i]!,
          errs1[i]!,
          `workers=2 error ${i} matches workers=1 in code, span, and message`,
        );
        same(
          errs4[i]!,
          errs1[i]!,
          `workers=4 error ${i} matches workers=1 in code, span, and message`,
        );
      }
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  } catch (e) {
    assert(false, `multi-module error test fs error: ${e.message}`);
  }
});
