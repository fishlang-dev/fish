import { catalogued, said } from "../../src/diag.fsh";
import { CATALOGS, ENGLISH, filled, languages, message, translated } from "../../src/messages.fsh";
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
