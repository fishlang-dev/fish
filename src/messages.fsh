// The compiler's messages by key, and the language `FISH_LANG` picks them in. A message is raised
// with its English text, so everything that reads an error's message reads English; only where a
// message is shown does the chosen language's catalog give its text instead.

// Each message in English, the catalog every other language falls back to. `{0}`, `{1}` stand
// for the arguments a message is raised with, in order.
export const ENGLISH: Record<string, string> = {
  "lexer.octalEscape": "octal escapes are not allowed; use '\\x' or '\\u'",
  "lexer.invalidEscape": "invalid escape '\\{0}'",
  "lexer.unicodeEscapeRange": "unicode escape is out of range",
  "lexer.unterminatedTemplate": "unterminated template literal",
  "lexer.consecutiveSeparators": "multiple consecutive numeric separators are not permitted",
  "lexer.separatorHere": "numeric separators are not allowed here",
  "lexer.hexDigit": "hexadecimal digit expected",
  "lexer.octalDigit": "octal digit expected",
  "lexer.binaryDigit": "binary digit expected",
  "lexer.digit": "digit expected",
  "lexer.unterminatedRegex": "unterminated regular expression",
  "lexer.unclosedElement": "this element is never closed",
  "lexer.unterminatedString": "unterminated string literal",
  "lexer.unterminatedComment": "unterminated comment",
  "lexer.unexpectedCharacter": "unexpected character '{0}'",
};

// The other languages' catalogs, by lowercase language tag (`de`, `pt-br`). A catalog need not
// hold every message: one it lacks is shown in English.
export const CATALOGS: Record<string, Record<string, string>> = {};

// `template` with each `{n}` replaced by the n-th of `args`; a brace not around an argument's
// number is left as written.
export function filled(template: string, args: Ref<string[]>): string {
  return template.replace(/\{(\d+)\}/g, (m, n: string) => {
    const i = parseInt(n);
    return i !== undefined && i! < (args.length as i64) ? args[i! as usize]! : m;
  });
}

// The English text of the message `key` with `args`; a key the catalog lacks is a compiler bug,
// and panics.
export function message(key: string, args: Ref<string[]>): string {
  return filled(ENGLISH[key]!, args);
}

// The language tags to look a `FISH_LANG` value up by, most specific first: `de_DE.UTF-8` gives
// `de-de` then `de`. POSIX's `C` and an empty value give none.
export function languages(lang: string): string[] {
  const tag = lang.split(".")[0]!.split("@")[0]!.replaceAll("_", "-").toLowerCase();
  if (tag === "" || tag === "c" || tag === "posix") return [];
  const base = tag.split("-")[0]!;
  return base === tag ? [tag] : [tag, base];
}

// The message `key` with `args` in the language `lang` names, from `catalogs`, or undefined when
// no catalog for it holds the message.
export function translated(key: string, args: Ref<string[]>, lang: string, catalogs: Ref<Record<string, Record<string, string>>>): string | undefined {
  for (const tag of languages(lang)) {
    const catalog = catalogs[tag];
    if (catalog === undefined) continue;
    const template = catalog![key];
    if (template !== undefined) return filled(template!, args);
  }
  return undefined;
}
