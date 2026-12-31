// Tests for safe external Date parsing: A14 migration lint + --fix, and W0026 in .fsh files.
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { explainRule, LINT_RULES, ruleList } from "../../src/lintrules.fsh";
import { analyze } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { fix, migrations, type Hit } from "../../src/migrate.fsh";
import type { Ids } from "../../src/nodes.fsh";
import { parseWithComments } from "../../src/parser.fsh";
import { RULES } from "../../src/rules.fsh";
import { removed, same, scratch } from "./support.fsh";

function tsHits(src: string): Hit[] {
  try {
    let ids: Ids = { last: 0 };
    const parsed = parseWithComments(src, ids);
    return migrations(parsed, src, undefined, undefined, undefined, true).filter(
      (h) => h.rule === "A14",
    );
  } catch (e) {
    assert(false, `unexpected parse error: ${e.message}`);
    return [];
  }
}

function fixed(src: string): string {
  try {
    return fix(src).text;
  } catch (e) {
    assert(false, `fix threw: ${e.message}`);
    return "";
  }
}

function checkClean(src: string): void {
  const dir = scratch("fish-safedate-check-");
  try {
    const file = join(dir, "app.fsh");
    writeFileSync(file, src);
    analyze(cachedSession(), src, file);
  } catch (e) {
    assert(false, `expected clean check, got error: ${(e as { message: string }).message}\n${src}`);
  } finally {
    removed(dir);
  }
}

function warningCodes(src: string): string[] {
  const dir = scratch("fish-safedate-warn-");
  try {
    const file = join(dir, "app.fsh");
    writeFileSync(file, src);
    const { checked } = analyze(cachedSession(), src, file);
    return checked.warnings.map((w) => w.code);
  } catch (e) {
    assert(false, `unexpected error: ${(e as { message: string }).message}\n${src}`);
    return [];
  } finally {
    removed(dir);
  }
}

test("A14 is registered in RULES, LINT_RULES, --list, and --explain", () => {
  assert(RULES.includes("A14"), "A14 is in RULES");
  assert(
    LINT_RULES.some((r) => r.id === "A14" && r.kind === "auto"),
    "A14 is an auto rule in LINT_RULES",
  );
  same(
    LINT_RULES.map((r) => r.id).join(" "),
    RULES.join(" "),
    "LINT_RULES and RULES match in order",
  );
  assert(
    ruleList().includes("A14  auto   "),
    `ruleList() should list A14 as auto:\n${ruleList()}`,
  );
  const explanation = explainRule("A14");
  assert(explanation !== undefined, "explainRule('A14') is defined");
  assert(
    explanation!.includes("Date.parse") && explanation!.includes("Invalid Date"),
    `explainRule('A14') should explain Date.parse and Invalid Date:\n${explanation!}`,
  );
});

test("A14 flags non-literal new Date(text) and skips literals, numbers, 0-arg, multi-arg, and Date copies", () => {
  const src = `
function check(input: string, ms: number, other: Date) {
  const a = new Date(input);
  const b = new Date(\`\${input}Z\`);
  const c = new Date(readInput());
  const ok1 = new Date("2026-01-01T00:00:00Z");
  const ok2 = new Date(\`2026-01-01T00:00:00Z\`);
  const ok3 = new Date(0);
  const ok4 = new Date(-1000);
  const ok5 = new Date(ms);
  const ok6 = new Date();
  const ok7 = new Date(2026, 0, 1);
  const ok8 = new Date(Date.now());
  const ok9 = new Date(Date.UTC(2026, 0, 1));
  const ok10 = new Date(other);
  const parsed = Date.parse(input);
  const ok11 = new Date(parsed!);
}
`;
  const hits = tsHits(src);
  same(`${hits.length}`, "3", "expected exactly 3 A14 hits");
  for (const h of hits) {
    same(h.action, "guided", "bare new Date(text) without isNaN check is guided");
    assert(h.edits === undefined, "guided hit has no edits");
  }
});

test("A14 --fix rewrites isNaN(d.getTime()) and Number.isNaN(d.getTime()) guards to Date.parse and compiles cleanly", () => {
  const src = `function parseIso(input: string): string | null {
  const d = new Date(input);
  if (isNaN(d.getTime())) return null;
  return d.toISOString();
}

function parseStrict(input: string): string {
  const d = new Date(input);
  if (Number.isNaN(d.getTime())) {
    return "invalid";
  }
  return d.toISOString();
}

function parseTyped(input: string): string | null {
  const d: Date = new Date(input);
  if (isNaN(d.getTime())) return null;
  return d.toISOString();
}

function main() {
  console.log(parseIso("2026-01-01T00:00:00Z") ?? "none");
  console.log(parseStrict("bad"));
  console.log(parseTyped("2026-01-01T00:00:00Z") ?? "none");
}
`;
  const out = fixed(src);
  assert(out.includes("const dMs = Date.parse(input);"), `expected Date.parse:\n${out}`);
  assert(out.includes("if (dMs === null) return null;"), `expected null check:\n${out}`);
  assert(out.includes("const d = new Date(dMs);"), `expected new Date(dMs):\n${out}`);
  assert(out.includes("const d: Date = new Date(dMs);"), `expected typed new Date(dMs):\n${out}`);
  assert(!out.includes("isNaN("), `expected no remaining isNaN:\n${out}`);
  same(`${tsHits(out).length}`, "0", "rewritten code has no remaining A14 hits");
  checkClean(out);
});

test("A14 --fix rewrites negated !isNaN and !Number.isNaN and unused-d checks", () => {
  const src = `function showIfValid(input: string): void {
  const d = new Date(input);
  if (!isNaN(d.getTime())) {
    console.log(d.toISOString());
  }
}

function showIfValidNum(input: string): void {
  const d = new Date(input);
  if (!Number.isNaN(d.getTime())) {
    console.log(d.toISOString());
  }
}

function isValid(input: string): boolean {
  const d = new Date(input);
  if (isNaN(d.getTime())) return false;
  return true;
}

function isValidShort(input: string): boolean {
  const d = new Date(input);
  return !isNaN(d.getTime());
}

function main() {
  showIfValid("2026-01-01T00:00:00Z");
  showIfValidNum("bad");
  console.log(isValid("bad"));
  console.log(isValidShort("2026-01-01T00:00:00Z"));
}
`;
  const out = fixed(src);
  assert(out.includes("if (dMs !== null)"), `expected !== null check:\n${out}`);
  assert(out.includes("return d !== null;"), `expected return d !== null:\n${out}`);
  assert(!out.includes("isNaN("), `expected no remaining isNaN:\n${out}`);
  same(`${tsHits(out).length}`, "0", "rewritten code has no remaining A14 hits");
  checkClean(out);
});

test("W0026 warns in .fsh when new Date(text) receives text from process.env, readFileSync, or Request", () => {
  const fromEnv = warningCodes(`function main() {
  const raw = process.env.START_AT ?? "";
  const d = new Date(raw);
  console.log(d.toISOString());
}
`);
  assert(
    fromEnv.includes("W0026"),
    `expected W0026 for process.env, got: ${fromEnv.join(",")}`,
  );

  const fromFile = warningCodes(`import { readFileSync } from "std:fs";
function main() {
  try {
    const text = readFileSync("when.txt", "utf8").trim();
    const d = new Date(text);
    console.log(d.toISOString());
  } catch (_e) {}
}
`);
  assert(
    fromFile.includes("W0026"),
    `expected W0026 for readFileSync, got: ${fromFile.join(",")}`,
  );

  const fromRequest = warningCodes(`function handle(req: Ref<Request>): string {
  const hdr = req.headers.get("if-modified-since") ?? "";
  const d = new Date(hdr);
  return d.toISOString();
}
function main() {
  const r = new Request("http://example.com");
  console.log(handle(r));
}
`);
  assert(
    fromRequest.includes("W0026"),
    `expected W0026 for Request header, got: ${fromRequest.join(",")}`,
  );

  const viaHelper = warningCodes(`function makeDate(s: string): Date {
  return new Date(s);
}
function main() {
  const d = makeDate(process.env.START_AT ?? "");
  console.log(d.toISOString());
}
`);
  assert(
    viaHelper.includes("W0026"),
    `expected W0026 through helper function, got: ${viaHelper.join(",")}`,
  );
});

test("W0026 is quiet on literals, timestamps, Date.parse results, internal strings, trusted(), and suppressions", () => {
  const codes = warningCodes(`function makeSafe(s: string): Date {
  return new Date(s);
}
@allow("external-date")
function allowed(): Date {
  return new Date(process.env.ALLOWED_DATE ?? "");
}
function main() {
  const d1 = new Date("2026-01-01T00:00:00Z");
  const d2 = new Date(0);
  const d3 = new Date();
  const d4 = new Date(2026, 0, 1);
  const internal = "2026-01-01T00:00:00Z";
  const d5 = makeSafe(internal);
  const ms = Date.parse(process.env.START_AT ?? "");
  if (ms !== null) {
    const d6 = new Date(ms);
    console.log(d6.toISOString());
  }
  const t = trusted(process.env.TRUSTED_DATE ?? "", "validated elsewhere");
  const d7 = new Date(t);
  // fish-ignore-next-line external-date
  const d8 = new Date(process.env.IGNORED_DATE ?? "");
  const d9 = allowed();
  console.log(d1.toISOString(), d2.getTime(), d3.getTime(), d4.getTime(), d5.toISOString(), d7.toISOString(), d8.toISOString(), d9.toISOString());
}
`);
  assert(
    !codes.includes("W0026"),
    `expected no W0026 warnings, got: ${codes.join(",")}`,
  );
});

test("A14 --fix handles object shorthand { d }, dMs name collisions, and non-exiting guards safely", () => {
  const shorthandAfter = `function wrap(input: string): { d: Date } | null {
  const d = new Date(input);
  if (isNaN(d.getTime())) return null;
  return { d };
}
function main() {
  const w = wrap("2026-01-01T00:00:00Z");
  if (w !== null) console.log(w.d.toISOString());
}
`;
  const fixedAfter = fixed(shorthandAfter);
  assert(
    fixedAfter.includes("const dMs = Date.parse(input);") &&
      fixedAfter.includes("const d = new Date(dMs);") &&
      fixedAfter.includes("return { d };"),
    `expected { d } shorthand to preserve Date binding:\n${fixedAfter}`,
  );
  checkClean(fixedAfter);

  const shorthandInInvalidBranch = `function badBranch(input: string): { d: Date } | null {
  const d = new Date(input);
  if (isNaN(d.getTime())) return { d };
  return null;
}
`;
  const badHits = tsHits(shorthandInInvalidBranch);
  same(`${badHits.length}`, "1", "shorthand inside invalid branch still reports A14");
  same(badHits[0]!.action, "guided", "shorthand inside invalid branch falls back to guided");
  assert(badHits[0]!.edits === undefined, "guided hit has no edits");

  const collision = `function withCollision(input: string, dMs: i64): string | null {
  const d = new Date(input);
  if (isNaN(d.getTime())) return null;
  return d.toISOString() + String(dMs);
}
function main() {
  console.log(withCollision("2026-01-01T00:00:00Z", 1) ?? "none");
}
`;
  const fixedCollision = fixed(collision);
  assert(
    fixedCollision.includes("const dMs2 = Date.parse(input);") &&
      fixedCollision.includes("if (dMs2 === null) return null;") &&
      fixedCollision.includes("const d = new Date(dMs2);"),
    `expected dMs2 when dMs is already in scope:\n${fixedCollision}`,
  );
  checkClean(fixedCollision);

  const nonExiting = `function logOnly(input: string): string {
  const d = new Date(input);
  if (isNaN(d.getTime())) {
    console.log("bad");
  }
  return d.toISOString();
}
`;
  const nonExitHits = tsHits(nonExiting);
  same(`${nonExitHits.length}`, "1", "non-exiting guard still reports A14");
  same(nonExitHits[0]!.action, "guided", "non-exiting guard with later use falls back to guided");
  assert(nonExitHits[0]!.edits === undefined, "non-exiting guard has no edits");
});
