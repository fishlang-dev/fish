// std:i18n: FormatJS-style message catalogs, one flat JSON file of ICU MessageFormat messages per
// locale, read while compiling into the source of a typed `Messages` class with a method per key.
// The source locale's file, named under fish.toml's `[i18n] source`, gives each method's argument
// types; every other `.json` file beside it is a translation checked against it.
import { readdirSync, readFileSync, statSync, writeFileSync } from "std:fs";
import { basename, dirname, join, resolve } from "std:path";
import { catalogued, CompileError } from "./diag.fsh";
import { i18nSourceOf } from "./manifest.fsh";
import { message } from "./messages.fsh";

// One locale's file: its locale, as its name gives it, the path as fish.toml's directory writes
// it, and its text.
export type LocaleText = { locale: string; written: string; text: string };

export type ExtractedEntry = { key: string; value: string };
export type ExtractedLocale = {
  locale: string;
  path: string;
  written: string;
  added: ExtractedEntry[];
  text: string;
};
export type ExtractResult = {
  source: string;
  dryRun: boolean;
  addedCount: usize;
  locales: ExtractedLocale[];
};

// A message's parts. `#` is the number of the plural it is directly inside, less the offset.
type Part =
  | { kind: "text"; text: string }
  | { kind: "pound" }
  | { kind: "arg"; name: string; number: boolean }
  | { kind: "plural"; name: string; ordinal: boolean; offset: i64; arms: Arm[] }
  | { kind: "select"; name: string; arms: Arm[] };
type Arm = { key: string; parts: Part[] };

// What an argument is: a number (plural, selectordinal, `{n, number}`), a string (select), or
// either, as a plain `{name}` prints a number or a string; one used only plainly is a string.
type Kind = "number" | "string" | "either";

type Message = {
  key: string;
  raw: string;
  parts: Part[];
  kinds: Map<string, Kind>;
};
type Catalog = {
  locale: string;
  written: string;
  messages: Map<string, Message>;
};

type AnalyzedCatalogs = {
  catalogs: Catalog[];
  warnings: CompileError[];
  missing: ExtractedEntry[][];
};

const PLURAL_KEYS = ["zero", "one", "two", "few", "many", "other"];
const SPECIAL = new Set<string>(["for", "locale", "constructor"]);

// Marks a source locale message for translation, keeping its ICU placeholders intact so the
// translation parses and checks with the same argument kinds as the source.
export function markForTranslation(sourceValue: string): string {
  return sourceValue === "" ? "[TODO]" : `[TODO] ${sourceValue}`;
}

// Validates locale catalogs against the source catalog (files[0]), collecting W0021 warnings and
// each translation catalog's missing keys in the source catalog's key order.
/** @throws {CompileError} */
function analyzeCatalogs(
  files: Ref<LocaleText[]>,
  start: usize,
  end: usize,
): AnalyzedCatalogs {
  let catalogs: Catalog[] = [];
  let methods = new Map<string, string>();
  for (const f of files) {
    if (!/^[A-Za-z]{2,3}([-_][A-Za-z0-9]{2,8})*$/.test(f.locale))
      throw catalogued("E1120", "i18n.localeName", [f.written], start, end);
    catalogs.push(catalogOf(f, start, end));
  }
  const source: Ref<Catalog> = catalogs[0]!;
  for (const key of source.messages.keys()) {
    const name = methodOf(key);
    if (name === undefined)
      throw catalogued("E1120", "i18n.methodName", [key], start, end);
    const other = methods.get(name!);
    if (other !== undefined)
      throw catalogued(
        "E1120",
        "i18n.sameMethod",
        [other!, key, name!],
        start,
        end,
      );
    methods.set(name!, key);
  }
  let warnings: CompileError[] = [];
  let missing: ExtractedEntry[][] = [];
  for (let i: usize = 1; i < catalogs.length; i++) {
    const c: Ref<Catalog> = catalogs[i]!;
    for (const [key, m] of c.messages) {
      const from = source.messages.get(key);
      if (from === undefined) {
        warnings.push(
          catalogued(
            "W0021",
            "i18n.extraKey",
            [c.written, key, source.written],
            start,
            end,
          ),
        );
        continue;
      }
      for (const [name, kind] of m.kinds) {
        const was = from!.kinds.get(name);
        if (was === undefined)
          throw catalogued(
            "E1120",
            "i18n.message",
            [c.written, key, message("i18n.extraArg", [name, source.written])],
            start,
            end,
          );
        const wanted = was! === "number" ? "number" : "string";
        if (kind !== "either" && kind !== wanted)
          throw catalogued(
            "E1120",
            "i18n.message",
            [
              c.written,
              key,
              message("i18n.otherKind", [name, wanted, source.written, kind]),
            ],
            start,
            end,
          );
      }
    }
    let absent: ExtractedEntry[] = [];
    for (const [key, srcMsg] of source.messages)
      if (!c.messages.has(key)) {
        warnings.push(
          catalogued(
            "W0021",
            "i18n.missingKey",
            [c.written, key, source.written],
            start,
            end,
          ),
        );
        absent.push({ key, value: markForTranslation(srcMsg.raw) });
      }
    missing.push(absent);
  }
  return { catalogs, warnings, missing };
}

// The source of std:i18n for these locale files, the source locale's first, and the warnings
// they give: a key a translation lacks, which falls back to the source's message, or one only a
// translation has. Errors and warnings are at `start`..`end`, the import of std:i18n.
/** @throws {CompileError} */
export function catalogModule(
  files: Ref<LocaleText[]>,
  start: usize,
  end: usize,
): { text: string; warnings: CompileError[] } {
  const analyzed = analyzeCatalogs(files, start, end);
  return {
    text: moduleText(analyzed.catalogs),
    warnings: analyzed.warnings,
  };
}

/** @throws {CompileError} */
function catalogOf(f: Ref<LocaleText>, start: usize, end: usize): Catalog {
  let entries: Record<string, string> = {};
  try {
    entries = JSON.parse<Record<string, string>>(f.text);
  } catch (e) {
    throw catalogued(
      "E1120",
      "i18n.notFlat",
      [f.written, e.message],
      start,
      end,
    );
  }
  let messages = new Map<string, Message>();
  for (const key of Object.keys(entries)) {
    try {
      const raw = entries[key]!;
      const parts = new IcuParser(raw).whole();
      let kinds = new Map<string, Kind>();
      kindsOf(parts, kinds);
      messages.set(key, { key, raw, parts, kinds });
    } catch (e) {
      if (e instanceof CompileError)
        throw catalogued(
          "E1120",
          "i18n.message",
          [f.written, key, e.message],
          start,
          end,
        );
      throw e;
    }
  }
  return { locale: f.locale, written: f.written, messages };
}

// The method a key is called as: its words joined in camel case, `cart.items` as `cartItems`.
export function methodOf(key: string): string | undefined {
  const words = key.split(/[^A-Za-z0-9_]+/).filter((w) => w !== "");
  if (words.length === 0) return undefined;
  let name = words[0]!;
  for (let i: usize = 1; i < words.length; i++)
    name += words[i]!.slice(0, 1).toUpperCase() + words[i]!.slice(1);
  if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(name) || SPECIAL.has(name))
    return undefined;
  return name;
}

/** @throws {CompileError} */
function kindsOf(parts: Ref<Part[]>, into: Mut<Map<string, Kind>>): void {
  for (const p of parts) {
    if (p.kind === "arg")
      noteKind(into, p.name, p.number ? "number" : "either");
    else if (p.kind === "plural") {
      noteKind(into, p.name, "number");
      for (const a of p.arms) kindsOf(a.parts, into);
    } else if (p.kind === "select") {
      noteKind(into, p.name, "string");
      for (const a of p.arms) kindsOf(a.parts, into);
    }
  }
}

/** @throws {CompileError} */
function noteKind(
  into: Mut<Map<string, Kind>>,
  name: string,
  kind: Kind,
): void {
  const was = into.get(name);
  if (was === undefined || was! === "either") into.set(name, kind);
  else if (kind !== "either" && kind !== was!)
    throw catalogued("E1120", "i18n.twoKinds", [name], 0);
}

// ICU MessageFormat as FormatJS and ICU read it: `{name}`, `{name, number}`, and plural,
// selectordinal and select arguments with arms in braces. An apostrophe quotes a following brace,
// or `#` inside a plural arm, up to the next apostrophe, and two apostrophes are one.
class IcuParser {
  text: string;
  at: usize = 0;

  constructor(text: string) {
    this.text = text;
  }

  /** @throws {CompileError} */
  whole(this: Mut<this>): Part[] {
    return this.parts(false, false);
  }

  // Parts up to a `}` closing an arm when `nested`, or the end.
  /** @throws {CompileError} */
  parts(this: Mut<this>, plural: boolean, nested: boolean): Part[] {
    let parts: Part[] = [];
    let text = "";
    let from = this.at;
    while (this.at < this.text.length) {
      const c = this.text.charAt(this.at as i64);
      if (c === "}") {
        if (nested) break;
        throw catalogued("E1120", "i18n.unopened", [], 0);
      }
      if (c !== "{" && c !== "'" && !(c === "#" && plural)) {
        this.at++;
        continue;
      }
      text += this.text.slice(from as i64, this.at as i64);
      if (c === "'") text += this.quoted(plural);
      else {
        if (text !== "") parts.push({ kind: "text", text });
        text = "";
        if (c === "#") {
          parts.push({ kind: "pound" });
          this.at++;
        } else parts.push(this.argument());
      }
      from = this.at;
    }
    if (nested && this.at >= this.text.length)
      throw catalogued("E1120", "i18n.unclosed", [], 0);
    text += this.text.slice(from as i64, this.at as i64);
    if (text !== "") parts.push({ kind: "text", text });
    return parts;
  }

  // The text an apostrophe at `at` starts.
  quoted(this: Mut<this>, plural: boolean): string {
    const next = this.text.charAt((this.at + 1) as i64);
    if (next === "'") {
      this.at += 2;
      return "'";
    }
    if (next !== "{" && next !== "}" && !(next === "#" && plural)) {
      this.at++;
      return "'";
    }
    this.at++;
    let out = "";
    while (this.at < this.text.length) {
      const close = this.text.indexOf("'", this.at as i64);
      if (close < 0) break;
      out += this.text.slice(this.at as i64, close);
      if (this.text.charAt(close + 1) === "'") {
        out += "'";
        this.at = (close + 2) as usize;
        continue;
      }
      this.at = (close + 1) as usize;
      return out;
    }
    // Unclosed, the quote runs to the end, as ICU reads it.
    out += this.text.slice(this.at as i64);
    this.at = this.text.length;
    return out;
  }

  /** @throws {CompileError} */
  argument(this: Mut<this>): Part {
    this.at++;
    this.space();
    const name = this.word();
    if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(name))
      throw catalogued("E1120", "i18n.argName", [name], 0);
    this.space();
    if (this.eat("}")) return { kind: "arg", name, number: false };
    if (!this.eat(",")) throw catalogued("E1120", "i18n.unclosed", [], 0);
    this.space();
    const type = this.word();
    this.space();
    if (type === "number") {
      if (this.eat("}")) return { kind: "arg", name, number: true };
      throw catalogued("E1120", "i18n.numberStyle", [name], 0);
    }
    if (type === "date" || type === "time")
      throw catalogued("E1120", "i18n.dateTime", [type], 0);
    if (type !== "plural" && type !== "selectordinal" && type !== "select")
      throw catalogued("E1120", "i18n.argType", [type], 0);
    if (!this.eat(",")) throw catalogued("E1120", "i18n.noArms", [type], 0);
    const plural = type !== "select";
    this.space();
    let offset: i64 = 0;
    if (plural && this.text.startsWith("offset:", this.at as i64)) {
      this.at += 7;
      this.space();
      const digits = this.word();
      const n = /^[0-9]{1,9}$/.test(digits) ? parseInt(digits) : undefined;
      if (n === undefined)
        throw catalogued("E1120", "i18n.offset", [digits], 0);
      offset = n!;
    }
    let arms: Arm[] = [];
    while (true) {
      this.space();
      if (this.at >= this.text.length)
        throw catalogued("E1120", "i18n.unclosed", [], 0);
      if (this.eat("}")) break;
      const key = this.word();
      if (plural && !PLURAL_KEYS.includes(key) && !/^=[0-9]{1,15}$/.test(key))
        throw catalogued("E1120", "i18n.pluralKey", [key], 0);
      if (arms.some((a) => a.key === key))
        throw catalogued("E1120", "i18n.sameArm", [key], 0);
      this.space();
      if (key === "" || !this.eat("{"))
        throw catalogued("E1120", "i18n.armBody", [key], 0);
      const parts = this.parts(plural, true);
      this.at++;
      arms.push({ key, parts });
    }
    if (!arms.some((a) => a.key === "other"))
      throw catalogued("E1120", "i18n.noOther", [type], 0);
    if (plural)
      return {
        kind: "plural",
        name,
        ordinal: type === "selectordinal",
        offset,
        arms,
      };
    return { kind: "select", name, arms };
  }

  // The characters up to white space or punctuation.
  word(this: Mut<this>): string {
    const from = this.at;
    while (
      this.at < this.text.length &&
      !/[\s,{}]/.test(this.text.charAt(this.at as i64))
    )
      this.at++;
    return this.text.slice(from as i64, this.at as i64);
  }

  space(this: Mut<this>): void {
    while (
      this.at < this.text.length &&
      /\s/.test(this.text.charAt(this.at as i64))
    )
      this.at++;
  }

  eat(this: Mut<this>, c: string): boolean {
    if (this.text.charAt(this.at as i64) !== c) return false;
    this.at++;
    return true;
  }
}

// The module's source: `Messages.for(locale)` picks a catalog by the locale's subtags, falling
// back to the source's, and each method renders its message in the picked locale, or the
// source's message where that locale's file lacks the key.
function moduleText(catalogs: Ref<Catalog[]>): string {
  const source: Ref<Catalog> = catalogs[0]!;
  let out: string[] = [
    `import { ordinalCategory, pluralCategory } from "std:intl";`,
    ``,
    `// A number as plain digits.`,
    `function digits(n: i64 | f64): string {`,
    `  return JSON.stringify(n);`,
    `}`,
    ``,
    `function less(n: i64 | f64, by: i64): f64 {`,
    `  return (parseFloat(JSON.stringify(n)) ?? 0) - (by as f64);`,
    `}`,
    ``,
    `// The messages of one locale, each a method taking its message's arguments.`,
    `export class Messages {`,
    `  readonly locale: string;`,
    ``,
    `  private constructor(locale: string) {`,
    `    this.locale = locale;`,
    `  }`,
    ``,
    `  // The catalog for a locale, as "pt-BR", falling back by subtags and then to ${JSON.stringify(source.locale)}.`,
    `  static for(locale: string): Messages {`,
    `    let tag = locale.replaceAll("_", "-").toLowerCase();`,
    `    while (true) {`,
  ];
  for (const c of catalogs)
    out.push(
      `      if (tag === ${JSON.stringify(c.locale.replaceAll("_", "-").toLowerCase())}) return new Messages(${JSON.stringify(c.locale)});`,
    );
  out.push(
    `      const cut = tag.lastIndexOf("-");` +
      "\n" +
      `      if (cut < 0) return new Messages(${JSON.stringify(source.locale)});` +
      "\n" +
      `      tag = tag.slice(0, cut);` +
      "\n" +
      `    }` +
      "\n" +
      `  }`,
  );
  for (const [key, m] of source.messages) {
    let fields: string[] = [];
    let names = [...m.kinds.keys()];
    names.sort();
    for (const name of names)
      fields.push(
        `${name}: ${m.kinds.get(name)! === "number" ? "i64 | f64" : "string"}`,
      );
    const params = fields.length > 0 ? `args: { ${fields.join("; ")} }` : "";
    out.push(
      `\n  // ${JSON.stringify(key)}\n  ${methodOf(key)!}(${params}): string {\n    let s = "";`,
    );
    let count: usize[] = [0];
    for (let i: usize = 1; i < catalogs.length; i++) {
      const c: Ref<Catalog> = catalogs[i]!;
      const own = c.messages.get(key);
      if (own === undefined) continue;
      out.push(`    if (this.locale === ${JSON.stringify(c.locale)}) {`);
      rendered(own!.parts, m.kinds, c.locale, undefined, "      ", count, out);
      out.push(`      return s;` + "\n" + `    }`);
    }
    rendered(m.parts, m.kinds, source.locale, undefined, "    ", count, out);
    out.push(`    return s;` + "\n" + `  }`);
  }
  out.push(`}` + "\n" + ``);
  return out.join("\n");
}

// Statements appending `parts` to `s`, for `locale`, where `#` stands for `pound`.
function rendered(
  parts: Ref<Part[]>,
  kinds: Ref<Map<string, Kind>>,
  locale: string,
  pound: string | undefined,
  indent: string,
  count: Mut<usize[]>,
  out: Mut<string[]>,
): void {
  for (const p of parts) {
    if (p.kind === "text") out.push(`${indent}s += ${JSON.stringify(p.text)};`);
    else if (p.kind === "pound")
      out.push(`${indent}s += ${pound ?? JSON.stringify("#")};`);
    else if (p.kind === "arg")
      out.push(
        `${indent}s += ${kinds.get(p.name)! === "number" ? `digits(args.${p.name})` : `args.${p.name}`};`,
      );
    else if (p.kind === "select") {
      let first = true;
      for (const a of p.arms) {
        if (a.key === "other") continue;
        out.push(
          `${indent}${first ? "" : "} else "}if (args.${p.name} === ${JSON.stringify(a.key)}) {`,
        );
        rendered(a.parts, kinds, locale, pound, `${indent}  `, count, out);
        first = false;
      }
      out.push(first ? `${indent}{` : `${indent}} else {`);
      rendered(
        p.arms.find((a) => a.key === "other")!.parts,
        kinds,
        locale,
        pound,
        `${indent}  `,
        count,
        out,
      );
      out.push(`${indent}}`);
    } else {
      const value = `args.${p.name}`;
      const shifted = p.offset === 0 ? value : `less(${value}, ${p.offset})`;
      const n = count[0]!;
      count[0] = n + 1;
      out.push(`${indent}{`);
      out.push(
        `${indent}  const c${n} = ${p.ordinal ? "ordinalCategory" : "pluralCategory"}(${JSON.stringify(locale)}, ${shifted});`,
      );
      let first = true;
      // Exact arms are tried first, on the number before any offset, as ICU does.
      for (const a of p.arms) {
        if (!a.key.startsWith("=")) continue;
        out.push(
          `${indent}  ${first ? "" : "} else "}if (${value} === ${a.key.slice(1)}) {`,
        );
        rendered(
          a.parts,
          kinds,
          locale,
          `digits(${shifted})`,
          `${indent}    `,
          count,
          out,
        );
        first = false;
      }
      for (const a of p.arms) {
        if (a.key.startsWith("=") || a.key === "other") continue;
        out.push(
          `${indent}  ${first ? "" : "} else "}if (c${n} === ${JSON.stringify(a.key)}) {`,
        );
        rendered(
          a.parts,
          kinds,
          locale,
          `digits(${shifted})`,
          `${indent}    `,
          count,
          out,
        );
        first = false;
      }
      out.push(first ? `${indent}  {` : `${indent}  } else {`);
      rendered(
        p.arms.find((a) => a.key === "other")!.parts,
        kinds,
        locale,
        `digits(${shifted})`,
        `${indent}    `,
        count,
        out,
      );
      out.push(`${indent}  }` + "\n" + `${indent}}`);
    }
  }
}

// Finds the opening `{` and matching closing `}` of a JSON object, skipping string literals so
// braces inside ICU messages are ignored.
function objectBounds(text: string): { open: usize; close: usize } | undefined {
  let open: usize = 0;
  let foundOpen = false;
  let depth: i64 = 0;
  let inString = false;
  let escaped = false;
  for (let i: usize = 0; i < text.length; i++) {
    const ch = text.charAt(i as i64);
    if (inString) {
      if (escaped) escaped = false;
      else if (ch === "\\") escaped = true;
      else if (ch === "\"") inString = false;
      continue;
    }
    if (ch === "\"") {
      inString = true;
      continue;
    }
    if (ch === "{") {
      if (!foundOpen) {
        open = i;
        foundOpen = true;
      }
      depth++;
    } else if (ch === "}") {
      depth--;
      if (foundOpen && depth === 0) return { open, close: i };
    }
  }
  return undefined;
}

// Detects the indentation of the first entry line inside a multiline JSON object, or "" if none.
export function detectIndent(text: string): string {
  const bounds = objectBounds(text);
  if (bounds === undefined) return "";
  let i = bounds!.open + 1;
  while (i < bounds!.close) {
    if (text.charAt(i as i64) === "\n") {
      i++;
      const lineStart = i;
      while (
        i < bounds!.close &&
        (text.charAt(i as i64) === " " || text.charAt(i as i64) === "\t")
      )
        i++;
      if (i < bounds!.close && text.charAt(i as i64) === "\"")
        return text.slice(lineStart as i64, i as i64);
      continue;
    }
    i++;
  }
  return "";
}

// Detects whether the first key-value pair uses `": "` or `":"`.
function detectColonSep(text: string, open: usize, close: usize): string {
  let i = open + 1;
  while (i < close) {
    const ch = text.charAt(i as i64);
    if (ch === "\"") {
      i++;
      let escaped = false;
      while (i < close) {
        const c = text.charAt(i as i64);
        if (escaped) escaped = false;
        else if (c === "\\") escaped = true;
        else if (c === "\"") {
          i++;
          break;
        }
        i++;
      }
      while (
        i < close &&
        (text.charAt(i as i64) === " " ||
          text.charAt(i as i64) === "\t" ||
          text.charAt(i as i64) === "\r" ||
          text.charAt(i as i64) === "\n")
      )
        i++;
      if (i < close && text.charAt(i as i64) === ":") {
        const after = i + 1 < close ? text.charAt((i + 1) as i64) : "";
        return after === " " || after === "\t" ? ": " : ":";
      }
      return ": ";
    }
    i++;
  }
  return ": ";
}

// Detects whether a single-line object separates entries with `", "` or `","`.
function detectCommaSep(
  text: string,
  open: usize,
  close: usize,
  colonSep: string,
): string {
  let inString = false;
  let escaped = false;
  for (let i = open + 1; i < close; i++) {
    const ch = text.charAt(i as i64);
    if (inString) {
      if (escaped) escaped = false;
      else if (ch === "\\") escaped = true;
      else if (ch === "\"") inString = false;
      continue;
    }
    if (ch === "\"") {
      inString = true;
      continue;
    }
    if (ch === ",") {
      const after = i + 1 < close ? text.charAt((i + 1) as i64) : "";
      return after === " " || after === "\t" ? ", " : ",";
    }
  }
  return colonSep === ": " ? ", " : ",";
}

// Appends missing message entries to a flat JSON catalog without reordering existing keys or
// reformatting untouched entries. Preserves indentation (2/4 spaces or tabs), colon/comma spacing,
// line endings, and trailing newline.
export function insertMissingEntries(
  text: string,
  entries: Ref<ExtractedEntry[]>,
  fallbackIndent: string = "  ",
): string {
  if (entries.length === 0) return text;
  const bounds = objectBounds(text);
  if (bounds === undefined) return text;
  const open = bounds!.open;
  const close = bounds!.close;
  const eol = text.includes("\r\n") ? "\r\n" : "\n";
  const colonSep = detectColonSep(text, open, close);

  let lastNonWs = close;
  while (lastNonWs > open) {
    lastNonWs--;
    const ch = text.charAt(lastNonWs as i64);
    if (ch !== " " && ch !== "\t" && ch !== "\r" && ch !== "\n") break;
  }

  // Empty JSON object (`{}` or `{\n}`).
  if (lastNonWs === open) {
    const indent = fallbackIndent !== "" ? fallbackIndent : "  ";
    let closeIndent = "";
    const inside = text.slice((open + 1) as i64, close as i64);
    const lastNl = inside.lastIndexOf("\n");
    if (lastNl >= 0) closeIndent = inside.slice(lastNl + 1);
    let lines: string[] = [];
    for (const e of entries)
      lines.push(
        `${indent}${JSON.stringify(e.key)}${colonSep}${JSON.stringify(e.value)}`,
      );
    return (
      text.slice(0, (open + 1) as i64) +
      eol +
      lines.join(`,${eol}`) +
      eol +
      closeIndent +
      text.slice(close as i64)
    );
  }

  const inside = text.slice(open as i64, close as i64);
  if (!inside.includes("\n")) {
    const commaSep = detectCommaSep(text, open, close, colonSep);
    let added: string[] = [];
    for (const e of entries)
      added.push(`${JSON.stringify(e.key)}${colonSep}${JSON.stringify(e.value)}`);
    return (
      text.slice(0, (lastNonWs + 1) as i64) +
      commaSep +
      added.join(commaSep) +
      text.slice((lastNonWs + 1) as i64)
    );
  }

  const ownIndent = detectIndent(text);
  const indent =
    ownIndent !== "" ? ownIndent : fallbackIndent !== "" ? fallbackIndent : "  ";
  let lines: string[] = [];
  for (const e of entries)
    lines.push(
      `${indent}${JSON.stringify(e.key)}${colonSep}${JSON.stringify(e.value)}`,
    );
  const prefix = text.slice(0, (lastNonWs + 1) as i64);
  const between = text.slice((lastNonWs + 1) as i64, close as i64);
  const suffix = text.slice(close as i64);
  return `${prefix},${eol}${lines.join(`,${eol}`)}${between}${suffix}`;
}

// Finds every missing key (from W0021) across translation catalogs and prepares each catalog's
// updated JSON text with the missing entries marked for translation.
/** @throws {CompileError} */
export function extractCatalogs(
  files: Ref<LocaleText[]>,
  paths: Ref<string[]>,
  dryRun: boolean,
): ExtractResult {
  const analyzed = analyzeCatalogs(files, 0, 0);
  const sourceIndent = detectIndent(files[0]!.text);
  let locales: ExtractedLocale[] = [];
  let addedCount: usize = 0;
  for (let i: usize = 1; i < files.length; i++) {
    const f: Ref<LocaleText> = files[i]!;
    const missing: Ref<ExtractedEntry[]> = analyzed.missing[i - 1]!;
    let copied: ExtractedEntry[] = [];
    for (const m of missing) copied.push({ key: m.key, value: m.value });
    addedCount += copied.length;
    const updated = insertMissingEntries(f.text, copied, sourceIndent);
    locales.push({
      locale: f.locale,
      path: paths[i]!,
      written: f.written,
      added: copied,
      text: updated,
    });
  }
  return {
    source: files[0]!.written,
    dryRun,
    addedCount,
    locales,
  };
}

// Loads the package's `[i18n] source` catalog and every sibling locale `.json` file, finds all
// W0021 missing keys, and writes them marked for translation unless `dryRun` is true.
/** @throws {CompileError | IoError} */
export function extractI18nCatalogs(
  target: string | undefined,
  dryRun: boolean,
): ExtractResult {
  let entry = "";
  if (target === undefined) {
    entry = join(process.cwd(), "fish.toml");
  } else {
    const info = statSync(target!);
    entry = info.isDirectory() ? join(target!, "fish.toml") : target!;
  }
  const named = i18nSourceOf(entry);
  if (named === undefined)
    throw catalogued("E1120", "i18n.noSource", [], 0, 0);
  const dir = dirname(named!.path);
  const own = basename(named!.path);
  let names: string[] = [];
  try {
    names = readdirSync(dir).filter((f) => f.endsWith(".json") && f !== own);
  } catch (_e) {
    throw catalogued("E1120", "i18n.unread", [named!.written], 0, 0);
  }
  names.sort();
  names.unshift(own);
  const at = dirname(named!.written);
  let files: LocaleText[] = [];
  let paths: string[] = [];
  for (const name of names) {
    const path = resolve(join(dir, name));
    const written = at === "." ? name : `${at}/${name}`;
    let text = "";
    try {
      text = readFileSync(path, "utf8");
    } catch (_e) {
      throw catalogued("E1120", "i18n.unread", [written], 0, 0);
    }
    files.push({ locale: name.slice(0, -5), written, text });
    paths.push(path);
  }
  const result = extractCatalogs(files, paths, dryRun);
  if (!dryRun) {
    for (const loc of result.locales) {
      if (loc.added.length > 0) writeFileSync(loc.path, loc.text);
    }
  }
  return result;
}

export function formatExtractText(result: Ref<ExtractResult>): string {
  if (result.addedCount === 0) return "all locale catalogs are up to date";
  const verb = result.dryRun ? "would add" : "added";
  let lines: string[] = [];
  for (const loc of result.locales) {
    if (loc.added.length === 0) continue;
    const noun = loc.added.length === 1 ? "key" : "keys";
    const keys = loc.added.map((e) => e.key).join(", ");
    lines.push(`${loc.written}: ${verb} ${loc.added.length} ${noun}: ${keys}`);
  }
  return lines.join("\n");
}

type ExtractJsonLocale = {
  locale: string;
  path: string;
  added: ExtractedEntry[];
};

type ExtractJsonOutput = {
  source: string;
  dryRun: boolean;
  addedCount: usize;
  locales: ExtractJsonLocale[];
};

export function formatExtractJson(result: Ref<ExtractResult>): string {
  let locales: ExtractJsonLocale[] = [];
  for (const loc of result.locales) {
    let added: ExtractedEntry[] = [];
    for (const e of loc.added) added.push({ key: e.key, value: e.value });
    locales.push({ locale: loc.locale, path: loc.written, added });
  }
  const payload: ExtractJsonOutput = {
    source: result.source,
    dryRun: result.dryRun,
    addedCount: result.addedCount,
    locales,
  };
  return JSON.stringify(payload);
}
