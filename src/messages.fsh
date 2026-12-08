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
  "parser.found": "{0}, found {1}",
  "parser.endOfFile": "end of file",
  "parser.stringLiteral": "a string literal",
  "parser.templateLiteral": "a template literal",
  "parser.token": "'{0}'",
  "parser.expected": "expected '{0}'",
  "parser.identifier": "expected an identifier",
  "parser.name": "expected a name",
  "parser.expressionEnd": "expected the end of the expression",
  "parser.typeEnd": "expected the end of the type",
  "parser.afterDecorators": "expected a class, function, type, interface or enum after decorators",
  "parser.classAfterDecorators": "expected a class after decorators",
  "parser.caseOrDefault": "expected 'case' or 'default'",
  "parser.catchOrFinally": "expected 'catch' or 'finally'",
  "parser.moduleName": "expected a module name",
  "parser.interfaceStatic": "an interface's static member is a method, as in 'static parse(s: string): this'",
  "parser.propertyName": "expected a property name",
  "parser.memberName": "expected a member name",
  "parser.type": "expected a type",
  "parser.expression": "expected an expression",
  "parser.parenthesisePower": "parenthesise the left side of '**'",
  "parser.rangeLiteral": "expected a literal after '..='",
  "parser.template": "expected a template",
  "parser.jsxName": "expected a tag's or an attribute's name",
  "parser.jsxValue": "expected an attribute's value, a string or '{...}'",
  "parser.jsxClose": "expected '</{0}>' to close '<{0}>', found '</{1}>'",
  "parser.jsxEmpty": "'<{0}>' has no content, so it is written '<{0} />'",
  "parser.nested": "this is nested too deeply to compile; split it into smaller parts",
  "parser.throwsDoc": "the JSDoc says '@throws {{0}}' but the function says 'throws {1}'; make them the same type, or keep one",
  "parser.blocking": "'@blocking' marks a function",
  "parser.throwLineBreak": "a line break is not allowed after 'throw'",
  "parser.pipeTopic": "the right side of '|>' must use the topic '%'",
  "parser.topicOutside": "'%' is only valid on the right of '|>'",
  "parser.methodTarget": "a method can't be a destructuring target",
  "parser.destructuringTarget": "invalid destructuring target",
  "parser.templateHoles": "a template pattern's holes are names or '_', as in `get ${path}`",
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

// The message `key` with `args`, followed by `, found` and what was found instead, the message
// `found` with `foundArgs`, in the language `lang` names: undefined when no catalog for it holds
// any of the three, and English for each part one lacks.
export function translatedFound(key: string, args: Ref<string[]>, found: string, foundArgs: Ref<string[]>, lang: string, catalogs: Ref<Record<string, Record<string, string>>>): string | undefined {
  const head = translated(key, args, lang, catalogs);
  const tail = translated(found, foundArgs, lang, catalogs);
  const parts = [head ?? message(key, args), tail ?? message(found, foundArgs)];
  const whole = translated("parser.found", parts, lang, catalogs);
  if (head === undefined && tail === undefined && whole === undefined) return undefined;
  return whole ?? message("parser.found", parts);
}
