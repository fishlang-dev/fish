// A stylesheet read while compiling, for JSX's classes: the classes its selectors define, and the
// sheet shaken down to the rules a program's classes reach.
import { catalogued, CompileError } from "./diag.fsh";
import type { Span } from "./parser.fsh";

// A rule: its selectors and declarations; or an at-rule, its prelude (`@media (min-width: 40em)`)
// with the rules it groups, or with its whole text when it holds no rules of its own to shake
// (`@font-face`, `@keyframes`, `@import ...;`).
export type CssRule = {
  selectors: string[];
  body: string;
  at?: string;
  rules?: CssRule[];
  whole?: string;
};

// The at-rules whose blocks hold rules, which are shaken like the sheet's own.
const GROUPING = [
  "@media",
  "@supports",
  "@layer",
  "@container",
  "@document",
  "@scope",
];

// The rules of `text`, the stylesheet fish.toml names as `written`; an error points at `at`.
/** @throws {CompileError} */
export function readStylesheet(
  text: string,
  written: string,
  at: Ref<Span>,
): CssRule[] {
  return rulesFrom(stripped(text, written, at), 0, false, written, at).rules;
}

// The text with its comments blanked to spaces, so offsets stay put.
/** @throws {CompileError} */
function stripped(text: string, written: string, at: Ref<Span>): string {
  let out = "";
  let i: i64 = 0;
  const n = text.length as i64;
  while (i < n) {
    const c = text[i as usize]!;
    if (c === '"' || c === "'") {
      const end = quoteEnd(text, i);
      out += text.slice(i, end);
      i = end;
    } else if (c === "/" && i + 1 < n && text[(i + 1) as usize]! === "*") {
      const close = text.indexOf("*/", i + 2);
      if (close < 0)
        throw unclosed(text, i, "css.unclosedComment", written, at);
      out += " ".repeat(((close as i64) + 2 - i) as usize);
      i = (close as i64) + 2;
    } else {
      out += c;
      i++;
    }
  }
  return out;
}

// Just past the string starting at `i`, or the text's end when it isn't closed.
function quoteEnd(text: string, i: i64): i64 {
  const q = text[i as usize]!;
  let j = i + 1;
  const n = text.length as i64;
  while (j < n && text[j as usize]! !== q)
    j += text[j as usize]! === "\\" ? 2 : 1;
  return j < n ? j + 1 : n;
}

// The rules from `from` to the end of the text, or to the `}` closing a block when `nested`.
/** @throws {CompileError} */
function rulesFrom(
  text: string,
  from: i64,
  nested: boolean,
  written: string,
  at: Ref<Span>,
): { rules: CssRule[]; end: i64 } {
  let rules: CssRule[] = [];
  let i = from;
  const n = text.length as i64;
  while (true) {
    while (i < n && /\s/.test(text[i as usize]!)) i++;
    if (i >= n) {
      if (nested)
        throw unclosed(text, from - 1, "css.unclosedBlock", written, at);
      return { rules, end: n };
    }
    if (text[i as usize]! === "}") {
      if (!nested)
        throw catalogued(
          "E1110",
          "css.closesUnopened",
          [written, `${lineOf(text, i)}`],
          at.start,
          at.end,
        );
      return { rules, end: i + 1 };
    }
    const start = i;
    // The prelude runs to its block's `{`, or for a statement at-rule to its `;`.
    while (
      i < n &&
      text[i as usize]! !== "{" &&
      text[i as usize]! !== ";" &&
      text[i as usize]! !== "}"
    )
      i =
        text[i as usize]! === '"' || text[i as usize]! === "'"
          ? quoteEnd(text, i)
          : i + 1;
    const prelude = text.slice(start, i).trim();
    if (i >= n || text[i as usize]! !== "{") {
      if (i < n && text[i as usize]! === ";") i++;
      if (prelude.startsWith("@"))
        rules.push({
          selectors: [],
          body: "",
          at: prelude,
          whole: prelude + ";",
        });
      continue;
    }
    const keyword = prelude.startsWith("@")
      ? prelude.split(/[\s(]/)[0]!.toLowerCase()
      : "";
    if (GROUPING.includes(keyword)) {
      const inner = rulesFrom(text, i + 1, true, written, at);
      rules.push({ selectors: [], body: "", at: prelude, rules: inner.rules });
      i = inner.end;
      continue;
    }
    const close = blockEnd(text, i);
    if (close < 0) throw unclosed(text, i, "css.unclosedBlock", written, at);
    const body = text.slice(i + 1, close).trim();
    if (keyword !== "")
      rules.push({
        selectors: [],
        body,
        at: prelude,
        whole: `${prelude} {${text.slice(i + 1, close)}}`,
      });
    else
      rules.push({
        selectors: prelude
          .split(",")
          .map((s) => s.trim())
          .filter((s) => s.length > 0),
        body,
      });
    i = close + 1;
  }
}

// The `}` closing the block opened at `open`, or -1.
function blockEnd(text: string, open: i64): i64 {
  let depth: i64 = 0;
  let i = open;
  const n = text.length as i64;
  while (i < n) {
    const c = text[i as usize]!;
    if (c === '"' || c === "'") {
      i = quoteEnd(text, i);
      continue;
    }
    if (c === "{") depth++;
    else if (c === "}") {
      depth--;
      if (depth === 0) return i;
    }
    i++;
  }
  return -1;
}

function lineOf(text: string, i: i64): i64 {
  return text.slice(0, i).split("\n").length as i64;
}

function unclosed(
  text: string,
  i: i64,
  key: string,
  written: string,
  at: Ref<Span>,
): CompileError {
  return catalogued(
    "E1110",
    key,
    [written, `${lineOf(text, i)}`],
    at.start,
    at.end,
  );
}

// The classes a selector names, unescaped: `.card`, `.md\:flex` as `md:flex`. Attribute selectors
// and strings are passed over, so `[href$=".pdf"]` names none.
export function selectorClasses(selector: string): string[] {
  const plain = selector
    .replace(/\[[^\]]*\]/g, "")
    .replace(/"[^"]*"|'[^']*'/g, "");
  let out: string[] = [];
  for (const m of plain.matchAll(/\.((?:[_a-zA-Z0-9-]|\\.)+)/g))
    out.push(m[1]!.replace(/\\(.)/g, "$1"));
  return out;
}

// Every class the rules' selectors define, nested ones included.
export function definedClasses(rules: Ref<CssRule[]>): Set<string> {
  let out = new Set<string>();
  addClasses(rules, out);
  return out;
}

function addClasses(rules: Ref<CssRule[]>, out: Mut<Set<string>>): void {
  for (const r of rules) {
    for (const s of r.selectors) for (const c of selectorClasses(s)) out.add(c);
    if (r.rules !== undefined) addClasses(r.rules!, out);
  }
}

// The rules as text, keeping only what `used` reaches: a selector whose classes are all used, a
// rule with a selector left, a grouping at-rule with a rule left, and every other at-rule.
export function shaken(rules: Ref<CssRule[]>, used: Ref<Set<string>>): string {
  let out: string[] = [];
  for (const r of rules) {
    if (r.whole !== undefined) out.push(r.whole!);
    else if (r.rules !== undefined) {
      const inner = shaken(r.rules!, used);
      if (inner.length > 0) out.push(`${r.at!} {\n${inner}\n}`);
    } else {
      const kept = r.selectors.filter((s) =>
        selectorClasses(s).every((c) => used.has(c)),
      );
      if (kept.length > 0) out.push(`${kept.join(", ")} { ${r.body} }`);
    }
  }
  return out.join("\n");
}
