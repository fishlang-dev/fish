// case: text_domain_to_ascii
// expect: xn--espaol-zwa.com xn--bcher-kva.example xn--wgv71a.jp "" "" xn--ls8h.la
// expect: español.com мойдомен.рф go.com ""
// Domains as a URL's host holds them, each label outside ASCII as Punycode, and back; one that
// can't be a host is "", as node:url gives it.
import { domainToASCII, domainToUnicode } from "std:text";
function main() {
  console.log(domainToASCII("español.com"), domainToASCII("Bücher.EXAMPLE"), domainToASCII("日本。jp"), JSON.stringify(domainToASCII("xn--iñvalid.com")), JSON.stringify(domainToASCII("a b")), domainToASCII("💩.la"));
  console.log(domainToUnicode("xn--espaol-zwa.com"), domainToUnicode("xn--d1acklchcc.xn--p1ai"), domainToUnicode("Ｇｏ.com"), JSON.stringify(domainToUnicode("xn--")));
}
// case: text_domain_node_url
// expect: xn--espaol-zwa.com español.com
// node:url's names for the same functions.
import { domainToASCII, domainToUnicode } from "node:url";
function main() {
  console.log(domainToASCII("español.com"), domainToUnicode("xn--espaol-zwa.com"));
}
// case: text_slugify
// expect: hello-world unicode-ss-aesir creme-brulee-a-la-carte
// expect: Foo_Bar "" 2024-release-notes привет-мир
// Diacritics stripped through NFKD, letters NFKD leaves whole spelled in ASCII, letters of other
// scripts kept, every other run of characters one separator.
import { slugify } from "std:text";
function main() {
  console.log(slugify("Hello, World!"), slugify("  Ünïcödé -- ß & Æsir  "), slugify("Crème Brûlée à la carte"));
  console.log(slugify("Foo Bar", { separator: "_", lowercase: false }), JSON.stringify(slugify("!!!")), slugify("2024 Release Notes"), slugify("Привет, мир"));
}
// case: text_escape_html
// expect: &lt;a href=&quot;x&quot; title=&#39;y&#39;&gt;&amp;amp;&lt;/a&gt; plain
// expect: <p> &amp; "q" ' 🐟 🐟 é &notanentity; � j
// expect: true
// Escaping for elements and attributes quoted either way, and every named and numeric reference
// read back; text survives the round trip.
import { escapeHtml, unescapeHtml } from "std:text";
function main() {
  console.log(escapeHtml(`<a href="x" title='y'>&amp;</a>`), escapeHtml("plain"));
  console.log(unescapeHtml("&lt;p&gt; &amp;amp; &quot;q&quot; &#39; &#x1F41F; &#128031; &eacute; &notanentity; &#0; &#106"));
  const text = `Tom & "Jerry" <it's> 🐟`;
  console.log(unescapeHtml(escapeHtml(text)) === text);
}
// case: text_distance
// expect: 3 3 2 1 0
// expect: 2 1 2 3 2
// expect: test check true
// Edits counted in code points; Damerau-Levenshtein also swaps adjacent characters, and closest
// picks the nearest candidate, the first of any tied.
import { closest, damerauLevenshtein, levenshtein } from "std:text";
function main() {
  console.log(levenshtein("kitten", "sitting"), levenshtein("", "abc"), levenshtein("flaw", "lawn"), levenshtein("🐟a", "🐠a"), levenshtein("same", "same"));
  console.log(damerauLevenshtein("ca", "abc"), damerauLevenshtein("ab", "ba"), levenshtein("ab", "ba"), damerauLevenshtein("kitten", "sitting"), damerauLevenshtein("", "ab"));
  const candidates = ["build", "test", "check", "bench"];
  const none: string[] = [];
  console.log(closest("tset", candidates), closest("chek", candidates), closest("x", none) === null);
}
// case: text_split_lines
// expect: ["a","b","c","d"] [] ["x",""]
// expect: 3 6 1 2
import { displayWidth, splitLines } from "std:text";
function main() {
  console.log(JSON.stringify(splitLines("a\r\nb\rc\nd\n")), JSON.stringify(splitLines("")), JSON.stringify(splitLines("x\n\n")));
  console.log(displayWidth("abc"), displayWidth("日本語"), displayWidth("é"), displayWidth("🐟"));
}
// case: text_wrap
// expect: The quick|brown fox|jumps over|the lazy|dog
// expect:   indented|  text that|  wraps|  around||next|paragraph|here
// expect: abcde|fghij|klmno|p qr
// expect: abcdefghijklmnop|qr
// expect: 日本語|のテキ|ストで|す
// Lines broken at spaces within the width in columns, indentation and existing breaks kept, and
// a long word cut only with hard.
import { wrap } from "std:text";
function main() {
  const show = (s: string): string => s.replaceAll("\n", "|");
  console.log(show(wrap("The quick brown fox jumps over the lazy dog", 10)));
  console.log(show(wrap("  indented text that wraps around\n\nnext paragraph here", 12)));
  console.log(show(wrap("abcdefghijklmnop qr", 5, { hard: true })));
  console.log(show(wrap("abcdefghijklmnop qr", 5)));
  console.log(show(wrap("日本語のテキストです", 6, { hard: true })));
}
// case: text_dedent
// expect: "first\n  second\n\nthird" "no indent"
import { dedent } from "std:text";
function main() {
  console.log(JSON.stringify(dedent("\n    first\n      second\n\n    third\n  ")), JSON.stringify(dedent("no indent")));
}
// case: text_case_conversion
// expect: ["foo","Bar","Baz"] fooBarBaz FooBarBaz foo_bar_baz foo-bar-baz FOO_BAR_BAZ
// expect: ["XML","Http","Request"] xmlHttpRequest XmlHttpRequest xml_http_request xml-http-request XML_HTTP_REQUEST
// expect: ["foo","bar","baz","qux"] fooBarBazQux FooBarBazQux foo_bar_baz_qux foo-bar-baz-qux FOO_BAR_BAZ_QUX
// expect: ["HTML5","Parser"] html5Parser Html5Parser html5_parser html5-parser HTML5_PARSER
// expect: ["CONSTANT","CASE"] constantCase ConstantCase constant_case constant-case CONSTANT_CASE
// expect: ["École","Normale"] écoleNormale ÉcoleNormale école_normale école-normale ÉCOLE_NORMALE
// Words split at punctuation, spaces and case changes, acronyms kept whole, then joined in each case.
import { toCamelCase, toConstantCase, toKebabCase, toPascalCase, toSnakeCase, words } from "std:text";
function main() {
  for (const s of ["fooBarBaz", "XMLHttpRequest", "foo_bar-baz qux", "HTML5Parser", "CONSTANT_CASE", "ÉcoleNormale"]) {
    console.log(JSON.stringify(words(s)), toCamelCase(s), toPascalCase(s), toSnakeCase(s), toKebabCase(s), toConstantCase(s));
  }
}
// case: text_case_while_compiling
// expect: get-user-profile xml_http_request fooBar FooBar FOO_BAR helloWorld
// Top-level consts and comptime run the same functions while compiling.
import { toCamelCase, toConstantCase, toKebabCase, toPascalCase, toSnakeCase } from "std:text";
const ROUTE = toKebabCase("getUserProfile");
const TABLE = toSnakeCase("XMLHttpRequest");
const NAMES = [toCamelCase("foo_bar"), toPascalCase("foo bar"), toConstantCase("fooBar")];
function main() {
  console.log(ROUTE, TABLE, NAMES.join(" "), comptime toCamelCase("Hello World"));
}
