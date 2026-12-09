import { catalogued, said } from "../../src/diag.fsh";
import { CATALOGS, ENGLISH, filled, languages, message, translated, translatedFound } from "../../src/messages.fsh";
import { parse } from "../../src/parser.fsh";
import { same } from "./support.fsh";

test("a message's arguments fill its numbered places, and other braces stay", () => {
  same(filled("{1} before {0}", ["a", "b"]), "b before a", "two arguments");
  same(filled("expected '{' or {x} or {2}", ["a"]), "expected '{' or {x} or {2}", "braces that aren't arguments");
  same(message("lexer.unexpectedCharacter", ["#"]), "unexpected character '#'", "from the English catalog");
});

test("FISH_LANG names a language as a locale does", () => {
  same(languages("de_DE.UTF-8").join(","), "de-de,de", "region and encoding");
  same(languages("pt-BR").join(","), "pt-br,pt", "a BCP 47 tag");
  same(languages("fr").join(","), "fr", "a language alone");
  same(languages("sr@latin").join(","), "sr", "a modifier");
  same(languages("C").join(","), "", "POSIX's C");
  same(languages("").join(","), "", "unset");
});

test("the chosen language's catalog gives a message, and English stands in for one it lacks", () => {
  const catalogs: Record<string, Record<string, string>> = { de: { "lexer.unexpectedCharacter": "unerwartetes Zeichen '{0}'" } };
  same(translated("lexer.unexpectedCharacter", ["#"], "de_AT.UTF-8", catalogs) ?? "none", "unerwartetes Zeichen '#'", "the language of a region");
  same(translated("lexer.unterminatedComment", [], "de", catalogs) ?? "none", "none", "a message the catalog lacks");
  same(translated("lexer.unexpectedCharacter", ["#"], "fr", catalogs) ?? "none", "none", "a language with no catalog");
});

test("an error from the catalog is raised in English and shown so without FISH_LANG", () => {
  const e = catalogued("E0002", "lexer.invalidEscape", ["q"], 3, 5);
  same(e.message, "invalid escape '\\q'", "its message");
  same(`${e.key} ${e.args.join(",")}`, "lexer.invalidEscape q", "its key and arguments");
  if ((process.env.FISH_LANG ?? "") === "") same(said(e, e.names), e.message, "shown as raised");
});

test("a parse error carries its message and what was found as keys, and is raised in English", () => {
  same(parsed("function main() {\n  let x = ;\n}"), "parser.expression | parser.token ; | expected an expression, found ';'", "a token");
  same(parsed("function main() {\n  const x = 1 \"a\";\n}"), "parser.expected ; | parser.stringLiteral | expected ';', found a string literal", "a string");
  same(parsed("function main() {"), "parser.expected } | parser.endOfFile | expected '}', found end of file", "the end of the file");
  same(parsed("function main() {\n  1 |> f(1);\n}"), "parser.pipeTopic |  | the right side of '|>' must use the topic '%'", "no token found");
});

test("a parse error's parts each come from the chosen catalog, English standing in for any it lacks", () => {
  const catalogs: Record<string, Record<string, string>> = { de: { "parser.found": "{0}, gefunden: {1}", "parser.endOfFile": "Dateiende" } };
  same(translatedFound("parser.expected", ["}"], "parser.endOfFile", [], "de", catalogs) ?? "none", "expected '}', gefunden: Dateiende", "frame and token translated");
  same(translatedFound("parser.expected", ["}"], "parser.token", [";"], "de", catalogs) ?? "none", "expected '}', gefunden: ';'", "the frame alone");
  same(translatedFound("parser.expected", ["}"], "parser.token", [";"], "fr", catalogs) ?? "none", "none", "a language with no catalog");
});

test("the expression checker's counted messages keep one and many as keys of their own", () => {
  same(message("expr.expectedOneArg", ["1", "2"]), "expected 1 argument, but got 2", "one argument");
  same(message("expr.expectedArgs", ["1-2", "0"]), "expected 1-2 arguments, but got 0", "a range of arguments");
  same(message("expr.holdsOneValue", ["E.A", "1", "2"]), "'E.A' holds 1 value, but 2 were given", "one value held");
  same(message("expr.holdsValuesOneGiven", ["E.A", "2", "1"]), "'E.A' holds 2 values, but 1 was given", "one value given");
  same(message("expr.fixedHolds", ["FixedArray<i64, 3>", "3", "2"]), "type 'FixedArray<i64, 3>' holds 3 elements, but this literal has 2", "elements held");
});

test("expectation, receiver and call messages choose between whole messages", () => {
  same(message("expr.expectedOneTypeArg", ["1", "2"]), "expected 1 type argument, but got 2", "one type argument");
  same(message("expr.expectedTypeArgs", ["1-2", "0"]), "expected 1-2 type arguments, but got 0", "a range of type arguments");
  same(message("expr.enumOneTypeArg", ["Box", "1"]), "enum 'Box' takes 1 type argument", "an enum's one type argument");
  same(message("expr.variantPatternValues", ["E.A", "2"]), "'E.A' holds 2 values, so its pattern takes 2", "a variant's values");
  same(message("expr.protectedMember", ["x", "A"]), "property 'x' is protected and only accessible within class 'A' and its subclasses", "a protected member");
  same(message("expr.privateMember", ["x", "A"]), "property 'x' is private and only accessible within class 'A'", "a private member");
  same(message("expr.rcAwaitRead", ["read"]), "an Rc's 'read' callback can't 'await': the value stays marked as read until the callback returns, and code running meanwhile would find it so; finish the read, then await", "an Rc's read");
});

test("JS interop messages choose between whole messages", () => {
  same(message("expr.handlerStateParams", ["3"]), "a route's handler takes the request, the router's state and, to have its body read as JSON, a parameter of the body's type, not 3 parameters", "a handler with the router's state");
  same(message("expr.socketHostConnectArgs", ["TcpStream.connect", "TcpStream", "connect"]), "'TcpStream.connect' takes a host address and a port, like 'TcpStream.connect(\"127.0.0.1\", 8080)', and may take an AbortSignal", "a connect taking a signal");
  same(message("expr.spawnFunctionShared", ["spawnBlocking", "Rc<i64>"]), "'spawnBlocking' runs this function on another thread, so it must own everything it uses; it holds a 'Rc<i64>', which counts its owners without atomics, so only one thread may use it; use a 'shared' value instead", "a function holding an Rc");
  same(message("expr.jsReadPromise", ["done", "Job"]), "reading property 'done' of 'Job' isn't supported yet: it holds a Promise, which Fish can give JS but not read back", "a Promise property");
  same(message("expr.jsTakes", ["send", "Socket", "Rc<i64>", "why"]), "'send' of 'Socket' takes a 'Rc<i64>', which can't cross between Fish and JS yet: why", "a parameter that can't cross");
  same(message("expr.raceEmpty", ["race"]), "'Promise.race' needs a Promise to wait for; an empty race never settles", "an empty race");
  same(message("expr.helperPassesAcc", ["reduce"]), "'reduce' passes its callback the accumulator, the value and its index", "a reduce's callback");
  same(message("expr.jsonClass", ["User", "read from", "User"]), "values of type 'User' can't be read from JSON: a class is read from JSON when it has '@derive(Json)', which 'User' doesn't", "a class without Json");
});

test("every catalog's messages are English's, with the same arguments", () => {
  for (const [lang, catalog] of Object.entries(CATALOGS)) {
    for (const [key, text] of Object.entries(catalog)) {
      const english = ENGLISH[key];
      same(english === undefined ? "missing" : "present", "present", `${lang}'s '${key}' in English`);
      if (english !== undefined) same(placeholders(text), placeholders(english!), `${lang}'s '${key}' arguments`);
    }
  }
});

function placeholders(text: string): string {
  return (text.match(/\{\d+\}/g) ?? []).sort().join(",");
}

// The key and arguments of the error parsing `src` throws, what it found, and its message.
function parsed(src: string): string {
  try {
    parse(src, { last: 0 });
    return "parsed";
  } catch (e) {
    return `${[e.key, ...e.args].join(" ")} | ${[e.found, ...e.foundArgs].join(" ")} | ${e.message}`;
  }
}
