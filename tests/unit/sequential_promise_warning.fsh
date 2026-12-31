// Sequential promises warning (W0028), quick fix, and migration lint rule C2.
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
  const dir = scratch("fish-seqprom-");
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

function tsC2Count(src: string): usize {
  try {
    const parsed = parseWithComments(src, { last: 0 });
    const hits = migrations(parsed, src, undefined, undefined, undefined, true);
    return hits.filter((h) => h.rule === "C2").length;
  } catch (e) {
    assert(
      false,
      `unexpected parse error: ${(e as { message: string }).message}`,
    );
    return 0;
  }
}

test(
  "W0028 warns when a stored promise is awaited after another promise or await",
  () => {
    const codes = warningCodes(`async function load(n: i64): Promise<i64> {
  return n * 2;
}
async function other(): Promise<void> {}
async function pair(): Promise<i64[]> {
  const a = load(1);
  const b = load(2);
  return [await a, await b];
}
async function withInterveningAwait(): Promise<i64> {
  const a = load(1);
  await other();
  return await a;
}
async function main() {
  const p = await pair();
  const x = await withInterveningAwait();
  console.log(p.length, x);
}
`);
    const hits = codes.filter((c) => c === "W0028");
    assert(
      hits.length === 3,
      `expected 3 W0028 warnings, got ${hits.length}: ${codes.join(",")}`,
    );
  },
  { timeout: 120_000 },
);

test(
  "W0028 is quiet when awaited immediately, passed to Promise.all/race or spawn, or suppressed",
  () => {
    const codes = warningCodes(`async function load(n: i64): Promise<i64> {
  return n * 2;
}
async function other(): Promise<void> {}
async function immediate(): Promise<i64> {
  const a = load(1);
  return await a;
}
async function syncBetween(): Promise<i64> {
  const a = load(1);
  const offset: i64 = 10;
  return (await a) + offset;
}
async function withPromiseAll(): Promise<[i64, i64]> {
  const a = load(1);
  const b = load(2);
  return await Promise.all([a, b]);
}
async function withPromiseRace(): Promise<i64> {
  const a = load(1);
  const b = load(2);
  return await Promise.race([a, b]);
}
async function withSpawn(): Promise<i64[]> {
  const a = spawn(load(1));
  const b = spawn(load(2));
  return [await a, await b];
}
async function suppressedLine(): Promise<i64> {
  // fish-ignore-next-line sequential-promise
  const a = load(1);
  await other();
  return await a;
}
async function suppressedCode(): Promise<i64> {
  // fish-ignore-next-line W0028
  const a = load(1);
  await other();
  return await a;
}
@allow("sequential-promise")
async function allowed(): Promise<i64[]> {
  const a = load(1);
  const b = load(2);
  return [await a, await b];
}
async function main() {
  const r1 = await immediate();
  const r2 = await syncBetween();
  const r3 = await withPromiseAll();
  const r4 = await withPromiseRace();
  const r5 = await withSpawn();
  const r6 = await suppressedLine();
  const r7 = await suppressedCode();
  const r8 = await allowed();
  console.log(r1, r2, r3[0], r4, r5.length, r6, r7, r8.length);
}
`);
    assert(
      !codes.includes("W0028"),
      `expected no W0028 warnings, got: ${codes.join(",")}`,
    );
  },
  { timeout: 120_000 },
);

test(
  "fixProgram wraps sequential promises in spawn and removes W0028",
  () => {
    const dir = scratch("fish-seqprom-fix-");
    try {
      const file = join(dir, "app.fsh");
      const src = `async function load(n: i64): Promise<i64> {
  return n * 2;
}
async function pair(): Promise<i64[]> {
  const a = load(1);
  const b = load(2);
  return [await a, await b];
}
async function main() {
  const p = await pair();
  console.log(p.length);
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
        after.includes("spawn(load(1))") && after.includes("spawn(load(2))"),
        `expected calls wrapped in spawn, got:\n${after}`,
      );
      const { checked } = analyze(cachedSession(), after, file);
      const left = checked.warnings.filter((w) => w.code === "W0028");
      assert(
        left.length === 0,
        `expected 0 W0028 warnings after fix, got ${left.length}`,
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
  "LSP diagnose attaches spawn quick fix for W0028",
  () => {
    const dir = scratch("fish-seqprom-lsp-");
    try {
      const file = join(dir, "app.fsh");
      const src = `async function load(n: i64): Promise<i64> {
  return n * 2;
}
async function other(): Promise<void> {}
async function run(): Promise<i64> {
  const a = load(1);
  await other();
  return await a;
}
async function main() {
  const x = await run();
  console.log(x);
}
`;
      write(file, src);
      let open = new Map<string, string>();
      open.set(file, src);
      const res = diagnose(cachedSession(), file, src, open, undefined);
      const d = res.diagnostics.find((x) => x.code === "W0028");
      assert(d !== undefined, "expected W0028 diagnostic from LSP diagnose");
      assert(
        d!.data !== undefined && d!.data!.length > 0 && d!.data![0]!.edits.length > 0,
        "expected quick fix attached to W0028 diagnostic",
      );
      assert(
        d!.data![0]!.edits[0]!.newText === "spawn(load(1))",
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

test("C2 is registered in RULES and LINT_RULES and flags sequential promises in .ts files", () => {
  assert(RULES.includes("C2"), "C2 is in RULES");
  assert(
    LINT_RULES.some((r) => r.id === "C2" && r.kind === "guided"),
    "C2 is a guided rule in LINT_RULES",
  );
  const explanation = explainRule("C2");
  assert(
    explanation !== undefined &&
      explanation!.includes("Promise.all") &&
      explanation!.includes("spawn"),
    "C2 has an explanation mentioning Promise.all and spawn",
  );

  const badTs = `async function pair() {
  const a = load(1);
  const b = load(2);
  return [await a, await b];
}
async function withAwait() {
  const a = load(1);
  await other();
  return await a;
}
`;
  const count = tsC2Count(badTs);
  assert(count === 3, `expected 3 C2 hits in badTs, got ${count}`);

  const suppressedTs = `async function withAwait() {
  // fish-ignore-next-line C2
  const a = load(1);
  await other();
  return await a;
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
      (h) => h.rule === "C2",
    );
    assert(kept.length === 0, `expected C2 to be suppressed, got ${kept.length}`);
  } catch (e) {
    assert(
      false,
      `unexpected parse error: ${(e as { message: string }).message}`,
    );
  }

  const goodTs = `async function immediate() {
  const a = load(1);
  return await a;
}
async function withPromiseAll() {
  const a = load(1);
  const b = load(2);
  return await Promise.all([a, b]);
}
async function withPromiseRace() {
  const a = load(1);
  const b = load(2);
  return await Promise.race([a, b]);
}
async function withSpawn() {
  const a = spawn(load(1));
  const b = spawn(load(2));
  return [await a, await b];
}
`;
  const quiet = tsC2Count(goodTs);
  assert(quiet === 0, `expected 0 C2 hits in goodTs, got ${quiet}`);
});
