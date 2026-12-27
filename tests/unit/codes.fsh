// The error codes: every code the compiler raises is in the table, and fishc explain prints each.
import { mkdtempSync, readdirSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { CODES, explain, explainAll } from "../../src/codes.fsh";
import { ENGLISH } from "../../src/messages.fsh";
import { newSession } from "../../src/compilation.fsh";
import { CompileError } from "../../src/diag.fsh";
import { analyze } from "../../src/main.fsh";
import { walk } from "../../src/nodes.fsh";
import { parse, type Expr, type Stmt } from "../../src/parser.fsh";
import { read, root, same } from "./support.fsh";

// A site's message is its text as written, for a `new CompileError` given one in place.
type Site = {
  site: string;
  codes: string[] | undefined;
  message: string | undefined;
};

// The codes an error's code argument gives as written: a code literal, a choice between code
// literals, or another error's `.code` passed on, which gives none of its own.
function codesIn(e: Ref<Expr> | undefined): string[] | undefined {
  if (e === undefined) return undefined;
  if (e.kind === "string") return [e.value];
  if (e.kind === "member" && e.name === "code") return [];
  if (e.kind !== "conditional") return undefined;
  const then = codesIn(e.then);
  const other = codesIn(e.else);
  if (then === undefined || other === undefined) return undefined;
  return [...then, ...other];
}

// The text a message argument gives as written: a string, or a template with each `${...}` as
// `{}`; undefined for a message made elsewhere.
function textIn(e: Ref<Expr> | undefined): string | undefined {
  if (e === undefined) return undefined;
  if (e.kind === "string") return e.value;
  if (e.kind === "template") return e.quasis.join("{}");
  return undefined;
}

// The code each `new CompileError` and each `catalogued(...)` in the compiler's source gives.
// `catalogued` itself constructs with its caller's code, which its call sites give.
function codesGiven(): Site[] {
  let found: Site[] = [];
  let files: string[] = [];
  try {
    files = readdirSync(join(root(), "src")).filter((f) => f.endsWith(".fsh"));
  } catch (e) {
    assert(false, e.message);
  }
  for (const f of files) {
    const text = read(join(root(), "src", f));
    let program: Stmt[] = [];
    try {
      program = parse(text, { last: 0 });
    } catch (e) {
      assert(false, `${f} doesn't parse: ${e.message}`);
    }
    let passing: [usize, usize] | undefined = undefined;
    walk({ of: "stmts", node: program }, (n) => {
      if (
        n.of === "stmt" &&
        n.node.kind === "function" &&
        n.node.name === "catalogued"
      )
        passing = [n.node.start, n.node.end];
      if (n.of !== "expr") return;
      if (n.node.kind === "call") {
        const called: Ref<Expr> = n.node.callee;
        if (called.kind !== "ident" || called.name !== "catalogued") return;
        found.push({
          site: `${f}:${text.slice(0, n.node.start as i64).split("\n").length}`,
          codes: codesIn(n.node.args[0]),
          message: undefined,
        });
        return;
      }
      if (n.node.kind !== "new") return;
      const callee: Ref<Expr> = n.node.callee;
      if (callee.kind !== "ident" || callee.name !== "CompileError") return;
      if (
        passing !== undefined &&
        n.node.start >= passing![0] &&
        n.node.end <= passing![1]
      )
        return;
      const first: Ref<Expr> | undefined =
        n.node.args !== undefined ? n.node.args[0] : undefined;
      // A comptime note is a CompileError for its rendering only, with no code to explain.
      if (
        first !== undefined &&
        first.kind === "ident" &&
        first.name === "NOTE"
      )
        return;
      // A project's lint function names its warnings, so its code is the lint's name.
      if (
        f === "macros.fsh" &&
        first !== undefined &&
        first.kind === "ident" &&
        first.name === "name"
      )
        return;
      const second: Ref<Expr> | undefined =
        n.node.args !== undefined ? n.node.args[1] : undefined;
      found.push({
        site: `${f}:${text.slice(0, n.node.start as i64).split("\n").length}`,
        codes: codesIn(first),
        message: textIn(second),
      });
    });
  }
  return found;
}

test("every CompileError the compiler makes names a code the table has", () => {
  const sites = codesGiven();
  assert(sites.length > 1000, `only ${sites.length} sites`);
  let wrong: string[] = [];
  for (const s of sites) {
    if (s.codes === undefined || s.codes.some((c) => CODES[c] === undefined))
      wrong.push(s.site);
  }
  same(wrong.join("\n"), "", "sites naming no code the table has");
});

test("every code in the table is given somewhere, and is numbered in its area", () => {
  let used = new Set<string>();
  for (const s of codesGiven()) {
    if (s.codes !== undefined) for (const c of s.codes) used.add(c);
  }
  const keys = Object.keys(CODES);
  same(keys.filter((c) => !used.has(c)).join(", "), "", "codes never given");
  same(
    keys.filter((c) => !/^(E(0\d|1[01])\d\d|W0\d\d\d)$/.test(c)).join(", "),
    "",
    "codes numbered outside their area",
  );
  let titled: string[] = [];
  for (const c of keys) {
    const title = CODES[c]!.title;
    if (title === "" || title.endsWith(".")) titled.push(c);
  }
  same(
    titled.join(", "),
    "",
    "codes with an empty title or one ending in a full stop",
  );
});

// Words a message may start with though capitalized: names, and SQL's keywords.
const CAPITALIZED = [
  "Buffer",
  "C",
  "Dyn",
  "Fish",
  "IS",
  "JOIN",
  "JS",
  "NULL",
  "Options",
  "Postgres",
  "Rust",
  "SIMD",
  "Symbol",
  "TOML",
];

// The catalog's messages that refuse a form without saying why or what to write instead.
const BARE_REFUSALS = new Set<string>([
  // TypeScript's own wording, kept so a message reads as tsc's does.
  "lexer.separatorHere",
  "parser.methodTarget",
  "expr.abstractInstance",
  "expr.accessorTypes",
  "expr.cannotFindName",
  "expr.operatorOperand",
  "expr.powerOperands",
  "expr.unaryOperand",
  "check.labelNotFound",
  "check.redeclare",
  "resolve.cannotFindType",
  "registry.cannotFindClass",
  "operators.operands",
  "classes.accessorConstructor",
  "classes.methodConstructor",
  "classes.missingAbstract",
  "classes.staticAbstract",
  "classes.superFirst",
  "control.constructorEarlyReturn",
  "generics.predicateType",
  "check.lifetimeNotFound",
  // A rule whose only fix is not to write the form, which the message names.
  "expr.asCantConvert",
  "expr.cantMatch",
  "expr.constant",
  "expr.typedArrayMemberSet",
  "resolve.fixedArrayNegative",
  "resolve.unionVoid",
  "generics.conflictingArgument",
  "generics.setterInterface",
  "operators.unitBitwise",
  "operators.vector",
  "unions.conditionalSides",
  "modules.rustExtends",
  "manifest.gitDash",
  "addon.generatorJs",
  "addon.generatorPython",
  // A file that can't be found or read, which the message names.
  "expr.cssSheetUnread",
  "expr.sqlSchemaUnread",
  "comptime.unreadable",
  "i18n.unread",
  "modules.cantFind",
  "dependencies.noDirectory",
  "tomlread.cantRead",
  "reads.cantRead",
  // Parts of a larger message, and a 'must' that describes rather than refuses.
  "sql.cantBeGiven",
  "sql.cantCompare",
  "matchers.takesCloseTo",
]);

function dashed(text: string): boolean {
  return (
    text.includes("\u2014") ||
    text.includes("\u2013") ||
    text.includes("\u2026")
  );
}

// What is out of style in a message: a capital first letter, an em or en dash or an ellipsis
// character, or a refusal saying neither why nor what to do, which `refusals` lets pass.
function unstyled(text: string, refusals: boolean): string | undefined {
  if (
    /^[A-Z]/.test(text) &&
    !CAPITALIZED.some((w) => text === w || text.startsWith(`${w} `))
  )
    return "starts with a capital";
  if (dashed(text)) return "has an em dash, en dash or ellipsis character";
  if (
    refusals ||
    !/\b(not allowed|isn't allowed|aren't allowed|can't|cannot|must)\b/.test(
      text,
    )
  )
    return undefined;
  if (
    /;|: |, so |, as in |instead| or |\buse\b|\badd\b|because|since|, which|, as |\bwhile\b|\buntil\b|\byet\b|, whose/.test(
      text,
    )
  )
    return undefined;
  return "refuses without saying why or what to do";
}

test("every message is lowercase, has no em dash or ellipsis, and says why or what to do where it refuses", () => {
  let wrong: string[] = [];
  for (const key of Object.keys(ENGLISH)) {
    const fault = unstyled(ENGLISH[key]!, BARE_REFUSALS.has(key));
    if (fault !== undefined) wrong.push(`${key}: ${fault}`);
    else if (
      BARE_REFUSALS.has(key) &&
      unstyled(ENGLISH[key]!, false) === undefined
    )
      wrong.push(`${key}: listed as a bare refusal, and isn't one`);
  }
  for (const key of BARE_REFUSALS) {
    if (ENGLISH[key] === undefined)
      wrong.push(
        `${key}: listed as a bare refusal, and the catalog has no such message`,
      );
  }
  let inline = 0;
  for (const s of codesGiven()) {
    if (s.message === undefined) continue;
    inline++;
    const fault = unstyled(s.message!, false);
    if (fault !== undefined) wrong.push(`${s.site}: ${fault}`);
  }
  assert(inline > 20, `only ${inline} messages written in place`);
  for (const code of Object.keys(CODES)) {
    const found = CODES[code]!;
    const fault = unstyled(found.title, true);
    if (fault !== undefined) wrong.push(`${code}'s title: ${fault}`);
    if (
      found.long !== undefined &&
      (dashed(found.long.text) ||
        dashed(found.long.example ?? "") ||
        dashed(found.long.fixed ?? ""))
    )
      wrong.push(
        `${code}'s explanation: has an em dash, en dash or ellipsis character`,
      );
  }
  same(wrong.join("\n"), "", "messages out of style");
});

type Found = { error: string | undefined; warnings: string[] };

// The codes `src` is refused with, or warned with, when checked as a program in `dir`.
function codesOf(dir: string, name: string, src: string): Found {
  const file = join(dir, `${name}.fsh`);
  try {
    writeFileSync(file, src);
    return {
      error: undefined,
      warnings: analyze(newSession(), src, file).checked.warnings.map(
        (w) => w.code,
      ),
    };
  } catch (e) {
    if (e instanceof CompileError) return { error: e.code, warnings: [] };
    assert(false, `${name}: ${e.message}`);
    return { error: undefined, warnings: [] };
  }
}

test(
  "each explanation's example fails with its code, and its fixed program compiles without it",
  () => {
    let dir = "";
    try {
      dir = mkdtempSync(join(tmpdir(), "fish-codes-"));
    } catch (e) {
      assert(false, e.message);
    }
    let explained = 0;
    let wrong: string[] = [];
    for (const code of Object.keys(CODES)) {
      const long = CODES[code]!.long;
      if (long === undefined) continue;
      explained++;
      // It takes a dependency to show, which one file can't have.
      if (code === "E0910") continue;
      // Only a js build gives them, which tests/unit/jstarget.fsh covers.
      if (code === "W0023" || code === "W0024") continue;
      const example = codesOf(dir, `${code}-example`, long.example ?? "");
      const fixed = codesOf(dir, `${code}-fixed`, long.fixed ?? "");
      const failed = code.startsWith("W")
        ? example.warnings.includes(code)
          ? code
          : undefined
        : example.error;
      const still =
        fixed.error ?? (fixed.warnings.includes(code) ? code : undefined);
      if (failed !== code || still !== undefined)
        wrong.push(
          `${code}: the example gives ${failed ?? "nothing"}, the fixed program ${still ?? "nothing"}`,
        );
    }
    try {
      rmSync(dir, { recursive: true, force: true });
    } catch (_e) {}
    assert(explained >= 20, `only ${explained} codes are explained`);
    same(wrong.join("\n"), "", "explanations");
  },
  { timeout: 300_000 },
);

test("explain gives a code's explanation, its title alone when it has none, and nothing for an unknown code", () => {
  same(
    (explain("e0201") ?? "").split("\n")[0]!,
    "E0201: use of a moved value",
    "a lowercase code",
  );
  assert(
    (explain("E0201") ?? "").includes(
      "\nFor example, this fails:\n\n    function main() {\n",
    ),
    "an error's example",
  );
  assert(
    (explain("W0001") ?? "").includes("For example, this warns:"),
    "a warning's example",
  );
  same(
    explain("E0110") ?? "undefined",
    "E0110: a number that doesn't fit its type\n\nThis code has no longer explanation yet; its message says what went wrong and what to change.",
    "a code with no explanation",
  );
  assert(explain("E9999") === undefined, "an unknown code");
});

test("explain with no code lists every code with its title, in order", () => {
  const lines = explainAll().split("\n");
  same(`${lines.length}`, `${Object.keys(CODES).length}`, "one line per code");
  same(lines[0]!, "E0001: syntax error", "the first code");
  assert(lines.includes("E0201: use of a moved value"), "an ownership code");
  assert(lines[lines.length - 1]!.startsWith("W"), "warnings last");
  let sorted = [...lines];
  sorted.sort();
  same(lines.join("\n"), sorted.join("\n"), "sorted");
});
