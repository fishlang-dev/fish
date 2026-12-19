// std:i18n: FormatJS-style message catalogs, one flat JSON file of ICU MessageFormat messages per
// locale, read while compiling into the source of a typed `Messages` class with a method per key.
// The source locale's file, named under fish.toml's `[i18n] source`, gives each method's argument
// types; every other `.json` file beside it is a translation checked against it.
import { catalogued, CompileError } from "./diag.fsh";
import { message } from "./messages.fsh";

// One locale's file: its locale, as its name gives it, the path as fish.toml's directory writes
// it, and its text.
export type LocaleText = { locale: string; written: string; text: string };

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

type Message = { key: string; parts: Part[]; kinds: Map<string, Kind> };
type Catalog = {
  locale: string;
  written: string;
  messages: Map<string, Message>;
};

const PLURAL_KEYS = ["zero", "one", "two", "few", "many", "other"];
const SPECIAL = new Set<string>(["for", "locale", "constructor"]);

// The source of std:i18n for these locale files, the source locale's first, and the warnings
// they give: a key a translation lacks, which falls back to the source's message, or one only a
// translation has. Errors and warnings are at `start`..`end`, the import of std:i18n.
/** @throws {CompileError} */
export function catalogModule(
  files: Ref<LocaleText[]>,
  start: usize,
  end: usize,
): { text: string; warnings: CompileError[] } {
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
    for (const key of source.messages.keys())
      if (!c.messages.has(key))
        warnings.push(
          catalogued(
            "W0021",
            "i18n.missingKey",
            [c.written, key, source.written],
            start,
            end,
          ),
        );
  }
  return { text: moduleText(catalogs), warnings };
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
      const parts = new IcuParser(entries[key]!).whole();
      let kinds = new Map<string, Kind>();
      kindsOf(parts, kinds);
      messages.set(key, { key, parts, kinds });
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
