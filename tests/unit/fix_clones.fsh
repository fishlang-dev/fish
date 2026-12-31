// `fishc fix --clones`: removes needless `.clone()` calls first, then narrows by-value (and
// unneeded `Mut<T>`) parameters to `Ref<T>` or `Mut<T>`, rippling `.clone()` removals at callers
// whenever the full type and move check proves behaviour is unchanged.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { fixClones, fixProgram } from "../../src/fix.fsh";
import { fishc, removed, scratch, text } from "./support.fsh";

function write(path: string, contents: string): void {
  try {
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

function buildAndRun(dir: string, file: string, name: string): string {
  const bin = join(dir, name);
  const built = fishc(dir, ["build", file, "-o", bin]);
  assert(built.code === 0, `build failed for ${name}: ${built.err}`);
  const ran = spawnSync("env", ["FISH_LEAKS=1", bin], { cwd: dir });
  assert(
    ran.status === 0,
    `run failed for ${name} (status ${ran.status ?? -1}): ${text(ran.stderr)}`,
  );
  return text(ran.stdout).trim();
}

test(
  "fixClones removes redundant .clone() on last use and preserves identical output under FISH_LEAKS=1",
  () => {
    const dir = scratch("fish-fix-clones-last-");
    try {
      const file = join(dir, "app.fsh");
      const src = `function main() {
  const a = [1, 2, 3];
  const b = a.clone();
  console.log(b.length, b[0] + b[2]);
}
`;
      write(file, src);
      const beforeOut = buildAndRun(dir, file, "before");

      const report = fixClones(file, undefined, dir);
      assert(
        report.remaining.length === 0,
        `expected 0 remaining errors, got ${report.remaining.length}`,
      );
      assert(
        report.applied.length === 1 && report.applied[0]!.kind === "clone",
        `expected 1 clone fix, got ${report.applied.length}`,
      );
      const after = report.edited.get(report.applied[0]!.file) ?? "";
      assert(
        after.includes("const b = a;"),
        `expected 'const b = a;' after fixClones, got:\n${after}`,
      );
      assert(
        !after.includes(".clone()"),
        `expected no .clone() remaining, got:\n${after}`,
      );

      write(file, after);
      const afterOut = buildAndRun(dir, file, "after");
      assert(
        afterOut === beforeOut,
        `output changed: before='${beforeOut}', after='${afterOut}'`,
      );
    } catch (e) {
      assert(false, `unexpected error: ${(e as { message: string }).message}`);
    } finally {
      removed(dir);
    }
  },
  { timeout: 120_000 },
);

test(
  "fixClones keeps .clone() when original is used again or mutated independently",
  () => {
    const dir = scratch("fish-fix-clones-keep-");
    try {
      const file = join(dir, "keep.fsh");
      const src = `function main() {
  const a = [1, 2];
  let b = a.clone();
  b.push(3);
  console.log(a.length, b.length);
}
`;
      write(file, src);
      const report = fixClones(file, undefined, dir);
      assert(
        report.remaining.length === 0,
        `expected 0 remaining errors, got ${report.remaining.length}`,
      );
      assert(
        report.applied.length === 0,
        `expected 0 fixes when clone is genuinely needed, got ${report.applied.length}`,
      );
      assert(
        report.edited.size === 0,
        `expected no file edits when clone is needed`,
      );
    } catch (e) {
      assert(false, `unexpected error: ${(e as { message: string }).message}`);
    } finally {
      removed(dir);
    }
  },
  { timeout: 120_000 },
);

test(
  "fixClones narrows read-only by-value parameter to Ref<T> and ripples caller .clone() removal",
  () => {
    const dir = scratch("fish-fix-clones-ref-");
    try {
      const file = join(dir, "sum.fsh");
      const src = `function sum(xs: i64[]): i64 {
  let total: i64 = 0;
  for (const x of xs) total += x;
  return total;
}

function main() {
  const arr = [10, 20, 30];
  const s = sum(arr.clone());
  console.log(s, arr.length);
}
`;
      write(file, src);
      const beforeOut = buildAndRun(dir, file, "before");

      const report = fixClones(file, undefined, dir);
      assert(
        report.remaining.length === 0,
        `expected 0 remaining errors, got ${report.remaining.length}`,
      );
      assert(
        report.applied.some((a) => a.kind === "borrow"),
        `expected borrow narrowing fix`,
      );
      assert(
        report.applied.some((a) => a.kind === "clone"),
        `expected caller clone removal fix`,
      );
      let after = "";
      for (const text of report.edited.values()) after = text;
      assert(
        after.includes("function sum(xs: Ref<i64[]>): i64"),
        `expected Ref<i64[]> parameter, got:\n${after}`,
      );
      assert(
        after.includes("const s = sum(arr);"),
        `expected caller clone stripped to sum(arr), got:\n${after}`,
      );
      assert(
        !after.includes(".clone()"),
        `expected no .clone() remaining, got:\n${after}`,
      );

      write(file, after);
      const afterOut = buildAndRun(dir, file, "after");
      assert(
        afterOut === beforeOut,
        `output changed: before='${beforeOut}', after='${afterOut}'`,
      );
    } catch (e) {
      assert(false, `unexpected error: ${(e as { message: string }).message}`);
    } finally {
      removed(dir);
    }
  },
  { timeout: 120_000 },
);

test(
  "fixClones narrows in-place mutating parameter to Mut<T>, keeps moving/exported params intact, and preserves independent clones",
  () => {
    const dir = scratch("fish-fix-clones-mut-");
    try {
      const file = join(dir, "mut.fsh");
      const src = `class Box {
  items: i64[];
  constructor(items: i64[]) {
    this.items = items;
  }
}

function pushOne(xs: i64[]): usize {
  xs.push(99);
  return xs.length;
}

function wrap(xs: i64[]): Box {
  return new Box(xs);
}

export function publicSum(xs: i64[]): i64 {
  let total: i64 = 0;
  for (const x of xs) total += x;
  return total;
}

function main() {
  let a = [1, 2];
  const n1 = pushOne(a.clone());
  const n2 = pushOne(a);
  const b = wrap([3, 4]);
  const s = publicSum([5, 6]);
  console.log(n1, n2, b.items.length, s);
}
`;
      write(file, src);
      const beforeOut = buildAndRun(dir, file, "before");

      const report = fixClones(file, undefined, dir);
      assert(
        report.remaining.length === 0,
        `expected 0 remaining errors, got ${report.remaining.length}`,
      );
      let after = "";
      for (const text of report.edited.values()) after = text;
      assert(
        after.includes("function pushOne(xs: Mut<i64[]>): usize"),
        `expected pushOne narrowed to Mut<i64[]>, got:\n${after}`,
      );
      assert(
        after.includes("pushOne(a.clone())"),
        `must NOT strip a.clone() passed to Mut<T> when a is still used after, got:\n${after}`,
      );
      assert(
        after.includes("function wrap(xs: i64[]): Box"),
        `must NOT narrow parameter moved into Box, got:\n${after}`,
      );
      assert(
        after.includes("export function publicSum(xs: i64[]): i64"),
        `must NOT silently change exported function signature, got:\n${after}`,
      );

      write(file, after);
      const afterOut = buildAndRun(dir, file, "after");
      assert(
        afterOut === beforeOut,
        `output changed: before='${beforeOut}', after='${afterOut}'`,
      );
    } catch (e) {
      assert(false, `unexpected error: ${(e as { message: string }).message}`);
    } finally {
      removed(dir);
    }
  },
  { timeout: 120_000 },
);

test(
  "fixProgram without --clones keeps existing behavior and leaves unrelated .clone() calls untouched",
  () => {
    const dir = scratch("fish-fix-clones-unchanged-");
    try {
      const file = join(dir, "plain.fsh");
      const src = `function main() {
  const a = [1, 2];
  const b = a.clone();
  console.log(b.length);
}
`;
      write(file, src);
      const report = fixProgram(file, undefined, dir);
      assert(
        report.remaining.length === 0,
        `expected 0 remaining errors, got ${report.remaining.length}`,
      );
      assert(
        report.applied.length === 0 && report.edited.size === 0,
        `expected fixProgram without --clones to leave clean file with .clone() untouched`,
      );
    } catch (e) {
      assert(false, `unexpected error: ${(e as { message: string }).message}`);
    } finally {
      removed(dir);
    }
  },
  { timeout: 120_000 },
);
