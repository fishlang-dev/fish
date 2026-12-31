// Whole-number division losing decimals warning (W0027), quick fix, and migration lint rule G15.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { fixProgram } from "../../src/fix.fsh";
import { explainRule, LINT_RULES } from "../../src/lintrules.fsh";
import { diagnose } from "../../src/lsp.fsh";
import { analyze } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { migrations, unsuppressedHits } from "../../src/migrate.fsh";
import { parseWithComments } from "../../src/parser.fsh";
import { RULES } from "../../src/rules.fsh";
import { removed, scratch } from "./support.fsh";

function write(path: string, contents: string): void {
  try {
    writeFileSync(path, contents);
  } catch (e) {
    assert(false, `can't write ${path}: ${e.message}`);
  }
}

function warningCodes(src: string): string[] {
  const dir = scratch("fish-intdiv-");
  try {
    const file = join(dir, "app.fsh");
    write(file, src);
    const { checked } = analyze(cachedSession(), src, file);
    return checked.warnings.map((w) => w.code);
  } catch (e) {
    assert(false, `unexpected error: ${(e as { message: string }).message}`);
    return [];
  } finally {
    removed(dir);
  }
}

function tsG15Count(src: string): usize {
  try {
    const parsed = parseWithComments(src, { last: 0 });
    const hits = migrations(parsed, src, undefined, undefined, undefined, true);
    return hits.filter((h) => h.rule === "G15").length;
  } catch (e) {
    assert(false, `unexpected parse error: ${(e as { message: string }).message}`);
    return 0;
  }
}

test(
  "W0027 warns when integer division flows into toFixed, as number/f64, or scaled Math.round/ceil/floor",
  () => {
    const codes = warningCodes(`function pct(done: i64, total: i64): string {
  return ((done / total) * 100).toFixed(1);
}
function direct(done: i64, total: i64): string {
  return (done / total).toFixed(1) + (done / total).toPrecision(2) + (done / total).toExponential(2);
}
function casts(done: i64, total: i64): f64 {
  const a = (done / total) as number;
  const b = (done / total) as f64;
  const c = ((done / total) * 100) as number;
  return a + b + c;
}
function rounded(done: i64, total: i64): i64 {
  const a = Math.round((done / total) * 100);
  const b = Math.ceil((done / total) * 100);
  const c = Math.floor((done / total) * 100);
  const d = Math.round(100 * (done / total));
  return a + b + c + d;
}
function viaLocal(done: i64, total: i64): string {
  const ratio = done / total;
  return (ratio * 100).toFixed(1);
}
function main() {
  console.log(pct(1, 3), direct(1, 3), casts(1, 3), rounded(1, 3), viaLocal(1, 3));
}
`);
    const hits = codes.filter((c) => c === "W0027");
    assert(
      hits.length === 12,
      `expected 12 W0027 warnings, got ${hits.length}: ${codes.join(",")}`,
    );
  },
  { timeout: 120_000 },
);

test(
  "W0027 is quiet on plain whole-number division, Math.floor(a / b), float division, and allow marks",
  () => {
    const codes = warningCodes(`function whole(xs: Ref<i64[]>, n: i64): i64 {
  const mid = xs.length / 2;
  const elem = xs[Math.floor(xs.length / 2)]!;
  const pages = (n + 9) / 10;
  const idx = (n / 10) as usize;
  return (mid as i64) + elem + pages + (idx as i64);
}
function floats(done: i64, total: i64): string {
  const a = (((done as f64) / (total as f64)) * 100).toFixed(1);
  const b = ((done as f64) / 3).toFixed(1);
  return a + b;
}
function ignored(done: i64, total: i64): string {
  // fish-ignore-next-line int-division
  const a = ((done / total) * 100).toFixed(1);
  // fish-ignore-next-line W0027
  const b = (done / total) as number;
  return a + b.toFixed(1);
}
@allow("int-division")
function allowed(done: i64, total: i64): string {
  return ((done / total) * 100).toFixed(1);
}
function main() {
  const xs: i64[] = [1, 2, 3, 4];
  console.log(whole(xs, 25), floats(1, 3), ignored(1, 3), allowed(1, 3));
}
`);
    assert(
      !codes.includes("W0027"),
      `expected no W0027 warnings, got: ${codes.join(",")}`,
    );
  },
  { timeout: 120_000 },
);

test(
  "fixProgram converts operands to f64 and removes W0027",
  () => {
    const dir = scratch("fish-intdiv-fix-");
    try {
      const file = join(dir, "app.fsh");
      const src = `function pct(done: i64, total: i64): string {
  return ((done / total) * 100).toFixed(1);
}
function thirds(done: i64): string {
  return (done / 3).toFixed(1);
}
function main() {
  console.log(pct(1, 3), thirds(1));
}
`;
      write(file, src);
      const report = fixProgram(file, undefined, dir);
      assert(
        report.remaining.length === 0,
        `expected 0 remaining errors, got ${report.remaining.length}`,
      );
      const after = report.edited.get(file) ?? "";
      assert(
        after.includes("((done as f64) / (total as f64))"),
        `expected both operands converted to f64, got:\n${after}`,
      );
      assert(
        after.includes("((done as f64) / 3)"),
        `expected non-literal operand converted to f64, got:\n${after}`,
      );
      const { checked } = analyze(cachedSession(), after, file);
      const left = checked.warnings.filter((w) => w.code === "W0027");
      assert(
        left.length === 0,
        `expected 0 W0027 warnings after fix, got ${left.length}`,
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
  "LSP diagnose attaches f64 conversion quick fix for W0027",
  () => {
    const dir = scratch("fish-intdiv-lsp-");
    try {
      const file = join(dir, "app.fsh");
      const src = `function pct(done: i64, total: i64): string {
  return ((done / total) * 100).toFixed(1);
}
function main() {
  console.log(pct(1, 3));
}
`;
      write(file, src);
      let open = new Map<string, string>();
      open.set(file, src);
      const res = diagnose(cachedSession(), file, src, open, undefined);
      const d = res.diagnostics.find((x) => x.code === "W0027");
      assert(d !== undefined, "expected W0027 diagnostic from LSP diagnose");
      assert(
        d!.data !== undefined && d!.data!.length > 0 && d!.data![0]!.edits.length > 0,
        "expected quick fix attached to W0027 diagnostic",
      );
      assert(
        d!.data![0]!.edits[0]!.newText === "(done as f64) / (total as f64)",
        `unexpected quick fix text: ${d!.data![0]!.edits[0]!.newText}`,
      );
    } catch (e) {
      assert(false, `unexpected error: ${(e as { message: string }).message}`);
    } finally {
      removed(dir);
    }
  },
  { timeout: 120_000 },
);

test("G15 is registered in RULES and LINT_RULES and flags the same patterns in .ts files", () => {
  assert(RULES.includes("G15"), "G15 is in RULES");
  assert(
    LINT_RULES.some((r) => r.id === "G15" && r.kind === "guided"),
    "G15 is a guided rule in LINT_RULES",
  );
  const explanation = explainRule("G15");
  assert(
    explanation !== undefined && explanation!.includes("f64"),
    "G15 has an explanation mentioning f64",
  );

  const badTs = `function pct(done: number, total: number): string {
  return ((done / total) * 100).toFixed(1);
}
function more(done: number, total: number) {
  const a = (done / total) as number;
  const b = Math.round((done / total) * 100);
  const c = Math.ceil((done / total) * 100);
  const d = Math.floor((done / total) * 100);
  const ratio = done / total;
  const e = (ratio * 100).toFixed(1);
  return { a, b, c, d, e };
}
`;
  const count = tsG15Count(badTs);
  assert(count === 6, `expected 6 G15 hits in badTs, got ${count}`);
  const suppressedTs = `function pct(done: number, total: number): string {
  // fish-ignore-next-line G15
  return ((done / total) * 100).toFixed(1);
}
`;
  try {
    const parsed = parseWithComments(suppressedTs, { last: 0 });
    const hits = migrations(
      parsed,
      suppressedTs,
      undefined,
      undefined,
      undefined,
      true,
    );
    const kept = unsuppressedHits(suppressedTs, hits, undefined).filter(
      (h) => h.rule === "G15",
    );
    assert(kept.length === 0, `expected G15 to be suppressed, got ${kept.length}`);
  } catch (e) {
    assert(false, `unexpected parse error: ${(e as { message: string }).message}`);
  }

  const goodTs = `function whole(xs: number[], n: number) {
  const mid = xs.length / 2;
  const elem = xs[Math.floor(xs.length / 2)];
  const pages = (n + 9) / 10;
  return mid + elem + pages;
}
function floats(done: number, total: number) {
  const a = (((done as f64) / (total as f64)) * 100).toFixed(1);
  const b = (done / 100.0).toFixed(1);
  const rate = 0.5;
  const c = (rate / total).toFixed(1);
  return a + b + c;
}
`;
  const quiet = tsG15Count(goodTs);
  assert(quiet === 0, `expected 0 G15 hits in goodTs, got ${quiet}`);
});
