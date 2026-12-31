// Type-aware truthiness rewriting in `fishc port` and `fishc lint --fix` (rule A16).
import { readFileSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { analyze } from "../../src/analysis.fsh";
import { explainRule, LINT_RULES, ruleList } from "../../src/lintrules.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { fix } from "../../src/migrate.fsh";
import { formatPort, skeleton } from "../../src/port.fsh";
import {
  classifyType,
  rewriteTruthinessInText,
  truthinessHits,
} from "../../src/port_truthiness.fsh";
import { RULES } from "../../src/rules.fsh";
import { removed, scratch } from "./support.fsh";

function assertChecksClean(src: string, file: string): void {
  try {
    analyze(cachedSession(), src, file);
  } catch (e) {
    assert(
      false,
      `expected code to check cleanly, got error:\n${e.message}\n\nSource:\n${src}`,
    );
  }
}

test("A16 is registered in RULES, LINT_RULES, --list, and --explain", () => {
  assert(RULES.includes("A16"), "A16 is in RULES");
  assert(
    LINT_RULES.some((r) => r.id === "A16" && r.kind === "auto"),
    "A16 is an auto rule in LINT_RULES",
  );
  assert(
    LINT_RULES.map((r) => r.id).join(" ") === RULES.join(" "),
    "LINT_RULES and RULES match in order",
  );
  assert(
    ruleList().includes("A16  auto   "),
    `ruleList() should list A16 as auto:\n${ruleList()}`,
  );
  const explanation = explainRule("A16");
  assert(explanation !== undefined, "explainRule('A16') is defined");
  assert(
    explanation!.includes("truthiness") &&
      explanation!.includes("filter(Boolean)"),
    `explainRule('A16') should explain truthiness and .filter(Boolean):\n${explanation!}`,
  );
});

test("classifyType categorizes primitive, nullable, Option, Ref, and object types", () => {
  const u = classifyType("User | null");
  assert(u.kind === "object" && u.nullable, "User | null -> nullable object");
  const u2 = classifyType("null | { name: string }");
  assert(
    u2.kind === "object" && u2.nullable,
    "null | { name: string } -> nullable object",
  );
  const opt = classifyType("Option<string>");
  assert(
    opt.kind === "string" && opt.nullable,
    "Option<string> -> nullable string",
  );
  const s = classifyType("string");
  assert(s.kind === "string" && !s.nullable, "string -> non-null string");
  const i = classifyType("i64");
  assert(i.kind === "int" && !i.nullable, "i64 -> non-null int");
  const oi = classifyType("i64 | null");
  assert(oi.kind === "int" && oi.nullable, "i64 | null -> nullable int");
  const f = classifyType("f64");
  assert(f.kind === "float" && !f.nullable, "f64 -> non-null float");
  const b = classifyType("boolean | null");
  assert(
    b.kind === "boolean" && b.nullable,
    "boolean | null -> nullable boolean",
  );
  const r = classifyType("Ref<User | null>");
  assert(
    r.kind === "object" && r.nullable,
    "Ref<User | null> -> nullable object",
  );
});

test("rewrites if (t), if (!t), while (t), t ? a : b, and !!t across all types", () => {
  const dir = scratch("port-truthiness-conds-");
  try {
    const file = join(dir, "conds.fsh");
    const src = `export type User = { name: string; active: boolean };

export function checkObjFalsy(u: Ref<User | null>): i64 {
  if (!u) return 0;
  return 2;
}

export function checkObjTruthy(u: Ref<User | null>): i64 {
  if (u) return 1;
  return 2;
}

export function objTernary(u: Ref<User | null>): i64 {
  return u ? 1 : 0;
}

export function objDoubleBang(u: Ref<User | null>): boolean {
  return !!u;
}

export function checkStr(s: string): i64 {
  if (!s) return 0;
  if (s) return 1;
  return 2;
}

export function strTernaryAndBang(s: string): i64 {
  const ok = !!s;
  return s && ok ? 1 : 0;
}

export function checkOptStrFalsy(s: string | null): i64 {
  if (!s) return 0;
  return 2;
}

export function checkOptStrTruthy(s: string | null): i64 {
  if (s) return 1;
  return 2;
}

export function optStrBang(s: string | null): boolean {
  return !!s;
}

export function checkInt(n: i64): i64 {
  if (!n) return 0;
  if (n) return 1;
  return 2;
}

export function intWhile(n: i64): i64 {
  let x = n;
  let total: i64 = 0;
  while (x) {
    total += x;
    x -= 1;
  }
  return total;
}

export function checkOptIntFalsy(n: i64 | null): i64 {
  if (!n) return 0;
  return 2;
}

export function checkOptIntTernary(n: i64 | null): i64 {
  return n ? 1 : 2;
}

export function checkOptBool(b: boolean | null): i64 {
  if (!b) return 0;
  if (b) return 1;
  return b ? 2 : 3;
}

export function optBoolBang(b: boolean | null): boolean {
  return !!b;
}
`;
    const res = rewriteTruthinessInText(src, file);
    assert(
      res.fixed >= 14,
      `expected at least 14 rewrites, got ${res.fixed}:\n${res.text}`,
    );
    assert(res.text.includes("if (u === null)"), res.text);
    assert(res.text.includes("if (u !== null)"), res.text);
    assert(res.text.includes("return u !== null ? 1 : 0;"), res.text);
    assert(res.text.includes("return u !== null;"), res.text);
    assert(res.text.includes("if (s.length === 0)"), res.text);
    assert(res.text.includes("if (s.length > 0)"), res.text);
    assert(res.text.includes("const ok = s.length > 0;"), res.text);
    assert(res.text.includes("if (s === null || s.length === 0)"), res.text);
    assert(res.text.includes("if (s !== null && s.length > 0)"), res.text);
    assert(res.text.includes("return s !== null && s.length > 0;"), res.text);
    assert(res.text.includes("if (n === 0)"), res.text);
    assert(res.text.includes("if (n !== 0)"), res.text);
    assert(res.text.includes("while (x !== 0)"), res.text);
    assert(res.text.includes("if (n === null || n === 0)"), res.text);
    assert(
      res.text.includes("return n !== null && n !== 0 ? 1 : 2;"),
      res.text,
    );
    assert(res.text.includes("if (b !== true)"), res.text);
    assert(res.text.includes("if (b === true)"), res.text);
    assert(res.text.includes("return b === true ? 2 : 3;"), res.text);
    assert(res.text.includes("return b === true;"), res.text);
    assertChecksClean(res.text, file);
  } finally {
    removed(dir);
  }
});

test("preserves precedence and avoids double-evaluating non-repeatable expressions", () => {
  const dir = scratch("port-truthiness-prec-");
  try {
    const file = join(dir, "prec.fsh");
    const src = `export type User = { name: string; active: boolean };

function nextStr(): string | null {
  return "ok";
}

function nextNum(): i64 | null {
  return 1;
}

export function sumZero(a: i64, b: i64): boolean {
  return !(a + b);
}

export function guarded(s: string | null, ok: boolean): boolean {
  return !s && ok;
}

export function chainedAnd(u: Ref<User | null>): boolean {
  if (u && u.active) return true;
  return false;
}

export function singleEval(): i64 {
  if (nextStr()) return 1;
  if (nextNum()) return 2;
  return 0;
}
`;
    const res = rewriteTruthinessInText(src, file);
    assert(
      res.fixed >= 5,
      `expected at least 5 rewrites, got ${res.fixed}:\n${res.text}`,
    );
    assert(res.text.includes("return (a + b) === 0;"), res.text);
    assert(
      res.text.includes("return (s === null || s.length === 0) && ok;"),
      res.text,
    );
    assert(res.text.includes("if (u !== null && u.active)"), res.text);
    assert(res.text.includes(`if ((nextStr() ?? "").length > 0)`), res.text);
    assert(res.text.includes("if ((nextNum() ?? 0) !== 0)"), res.text);
    assertChecksClean(res.text, file);
  } finally {
    removed(dir);
  }
});

test("rewrites .filter(Boolean) according to element type", () => {
  const dir = scratch("port-truthiness-filter-");
  try {
    const file = join(dir, "filter.fsh");
    const src = `export type User = { name: string };

export function filterUsers(xs: (User | null)[]): string[] {
  return xs.filter(Boolean).map((u) => u.name);
}

export function filterStrings(xs: string[]): string[] {
  return xs.filter(Boolean);
}

export function filterOptStrings(xs: (string | null)[]): string[] {
  return xs.filter(Boolean);
}

export function filterInts(xs: i64[]): i64[] {
  return xs.filter(Boolean);
}
`;
    const res = rewriteTruthinessInText(src, file);
    assert(
      res.fixed === 4,
      `expected 4 filter rewrites, got ${res.fixed}:\n${res.text}`,
    );
    assert(res.text.includes(".filter((x) => x !== null)"), res.text);
    assert(res.text.includes(".filter((x) => x.length > 0)"), res.text);
    assert(
      res.text.includes(".filter((x) => x !== null && x.length > 0)"),
      res.text,
    );
    assert(res.text.includes(".filter((x) => x !== 0)"), res.text);
    assertChecksClean(res.text, file);
  } finally {
    removed(dir);
  }
});

test("rewrites x || d fallbacks to ?? or explicit ternary", () => {
  const dir = scratch("port-truthiness-or-");
  try {
    const file = join(dir, "fallback.fsh");
    const src = `export type User = { name: string };

export function pickUser(u: User | null, fallback: User): User {
  return u || fallback;
}

export function wordCount(freq: Ref<Record<string, i64>>, w: string): i64 {
  return freq[w] || 0;
}

export function displayName(name: string): string {
  return name || "anon";
}

export function optDisplayName(name: string | null): string {
  return name || "anon";
}

export function optEmpty(s: string | null): string {
  return s || "";
}
`;
    const res = rewriteTruthinessInText(src, file);
    assert(
      res.fixed === 5,
      `expected 5 fallback rewrites, got ${res.fixed}:\n${res.text}`,
    );
    assert(res.text.includes("return u ?? fallback;"), res.text);
    assert(res.text.includes("return freq[w] ?? 0;"), res.text);
    assert(res.text.includes(`return name !== "" ? name : "anon";`), res.text);
    assert(
      res.text.includes(`return name !== null && name !== "" ? name : "anon";`),
      res.text,
    );
    assert(res.text.includes(`return s ?? "";`), res.text);
    assertChecksClean(res.text, file);
  } finally {
    removed(dir);
  }
});

test("fishc port --skeleton rewrites truthiness tests in place without todo() stubs", () => {
  const dir = scratch("port-truthiness-skeleton-");
  try {
    const tsSrc = `export type User = { name: string };

export function greet(u: User | null, title: string): string {
  if (!u) return "guest";
  const label = title || "member";
  return u ? \`\${label}: \${u.name}\` : "none";
}

export function hasTitle(title: string | null): boolean {
  return !!title;
}

export function countWord(freq: Record<string, number>, w: string): number {
  return freq[w] || 0;
}

export function activeNames(users: Array<User | null>): string[] {
  return users.filter(Boolean).map((u) => u.name);
}

export function nonEmpty(xs: string[]): string[] {
  return xs.filter(Boolean);
}
`;
    writeFileSync(join(dir, "app.ts"), tsSrc);
    const p = skeleton(dir, undefined);
    const report = formatPort(p);
    assert(p.unparsed.length === 0 && p.skeletons.length === 1, report);
    assert(
      p.skeletons[0]!.stubbed.length === 0,
      `expected zero todo() stubs:\n${report}`,
    );
    assert(
      p.skeletons[0]!.unchecked === undefined,
      `expected clean check:\n${report}`,
    );
    const out = readFileSync(join(dir, "app.fsh"), "utf8");
    assert(
      !out.includes("todo("),
      `expected no todo() in ported file:\n${out}`,
    );
    assert(out.includes("if (u === null)"), out);
    assert(out.includes(`title !== "" ? title : "member"`), out);
    assert(out.includes("freq[w] ?? 0"), out);
    assert(out.includes(".filter((x) => x !== null)"), out);
    assert(out.includes(".filter((x) => x.length > 0)"), out);
    assertChecksClean(out, join(dir, "app.fsh"));
  } catch (e) {
    assert(false, `port skeleton threw: ${e.message}`);
  } finally {
    removed(dir);
  }
});

test("lint --fix pipeline (migrate.fix + truthiness) and A16 hits + suppression", () => {
  const dir = scratch("port-truthiness-lint-");
  try {
    const tsFile = join(dir, "sample.ts");
    const tsSrc = `export function f(s: string, n: i64 | null): i64 {
  var ok = !!s;
  if (!ok) return 0;
  if (n) return n;
  return 0;
}
`;
    let migrated = tsSrc;
    try {
      migrated = fix(tsSrc).text;
    } catch (e) {
      assert(false, `fix threw: ${e.message}`);
    }
    const hits = truthinessHits(migrated, tsFile);
    assert(hits.length >= 1, `expected A16 hits, got ${hits.length}`);
    assert(
      hits.every((h) => h.rule === "A16" && h.action === "auto"),
      "all hits are A16 auto",
    );

    const finalRes = rewriteTruthinessInText(migrated, join(dir, "sample.fsh"));
    assert(finalRes.fixed >= 2, `expected truthiness fixes:\n${finalRes.text}`);
    assert(finalRes.text.includes("const ok = s.length > 0;"), finalRes.text);
    assert(finalRes.text.includes("if (n !== null && n !== 0)"), finalRes.text);
    assertChecksClean(finalRes.text, join(dir, "sample.fsh"));

    const suppressedSrc = `export function g(s: string): i64 {
  // fish-ignore-next-line A16
  if (s) return 1;
  return 0;
}
`;
    const supRes = rewriteTruthinessInText(suppressedSrc, join(dir, "sup.fsh"));
    assert(
      supRes.fixed === 0 && supRes.text === suppressedSrc,
      "suppression prevents A16 rewrite",
    );
  } finally {
    removed(dir);
  }
});

test("handles Option<() => void>, Unit<...>, and never collapses non-nullable objects to true/false", () => {
  const optFn = classifyType("Option<() => void>");
  assert(
    optFn.kind === "object" && optFn.nullable,
    "Option<() => void> -> nullable object",
  );
  const unitVal = classifyType(`Unit<f64, "m">`);
  assert(
    unitVal.kind === "float" && !unitVal.nullable,
    "Unit<f64, 'm'> -> float",
  );

  const dir = scratch("port-truthiness-nonnull-");
  try {
    const fnFile = join(dir, "optfn.fsh");
    const fnSrc = `export function run(cb: Option<() => void>): i64 {
  if (cb) return 1;
  return 0;
}

export function missing(cb: Option<() => void>): i64 {
  if (!cb) return 0;
  return 1;
}
`;
    const fnRes = rewriteTruthinessInText(fnSrc, fnFile);
    assert(
      fnRes.fixed === 2,
      `expected 2 rewrites, got ${fnRes.fixed}:\n${fnRes.text}`,
    );
    assert(fnRes.text.includes("if (cb !== null)"), fnRes.text);
    assert(fnRes.text.includes("if (cb === null)"), fnRes.text);
    assert(
      !fnRes.text.includes("if (true)") && !fnRes.text.includes("if (false)"),
      fnRes.text,
    );
    assertChecksClean(fnRes.text, fnFile);

    const aliasFile = join(dir, "alias.fsh");
    const aliasSrc = `export type User = { name: string };
export type MaybeUser = User | null;

export function maybeCheck(u: Ref<MaybeUser>): i64 {
  if (!u) return 0;
  if (u) return 1;
  return 2;
}
`;
    const aliasRes = rewriteTruthinessInText(aliasSrc, aliasFile);
    assert(aliasRes.text.includes("if (u === null)"), aliasRes.text);
    assert(
      !aliasRes.text.includes("if (true)") &&
        !aliasRes.text.includes("if (false)"),
      `must never collapse non-nullable object to constant true/false:\n${aliasRes.text}`,
    );
  } finally {
    removed(dir);
  }
});
