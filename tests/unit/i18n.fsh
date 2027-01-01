// std:i18n's catalogs: ICU messages read from locale files while compiling, translations checked
// against the source locale's messages, and packages whose fish.toml names them checked and run.
import { mkdirSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { catalogModule, methodOf, type LocaleText } from "../../src/i18n.fsh";
import { checkFileInProcess } from "./inprocess.fsh";
import { removed, same, scratch } from "./support.fsh";

// The error the files give, or their warnings joined by lines.
function made(files: [string, string][]): string {
  let texts: LocaleText[] = [];
  for (const [locale, text] of files)
    texts.push({ locale, written: `locales/${locale}.json`, text });
  try {
    const m = catalogModule(texts, 0, 1);
    return m.warnings.map((w) => `${w.code} ${w.message}`).join("\n");
  } catch (e) {
    return `error: ${e.message}`;
  }
}

function refused(
  source: string,
  translation: string | undefined,
  said: string,
): void {
  let files: [string, string][] = [["en", source]];
  if (translation !== undefined) files.push(["fr", translation!]);
  const got = made(files);
  assert(
    got.startsWith("error: ") && got.includes(said),
    `${source} ${translation ?? ""}: ${got}`,
  );
}

test("a key's words make its method's name in camel case", () => {
  same(methodOf("cart.items") ?? "", "cartItems", "dotted");
  same(methodOf("checkout-pay_now") ?? "", "checkoutPay_now", "dashed");
  same(methodOf("home title") ?? "", "homeTitle", "spaced");
  assert(methodOf("...") === undefined, "no words");
  assert(methodOf("1st") === undefined, "a leading digit");
  assert(methodOf("for") === undefined, "Messages.for's own name");
});

test("ICU messages the catalog can't render are refused with the file, the key and why", () => {
  refused(
    `{"a": "{n, plural, one {x}}"}`,
    undefined,
    "'locales/en.json', message 'a': a plural argument needs an 'other' arm",
  );
  refused(
    `{"a": "{g, select, a {x}}"}`,
    undefined,
    "a select argument needs an 'other' arm",
  );
  refused(
    `{"a": "{n, select, a {x} other {y}"}`,
    undefined,
    "a '{' is never closed",
  );
  refused(`{"a": "x }"}`, undefined, "a '}' closes nothing");
  refused(
    `{"a": "{d, date}"}`,
    undefined,
    "'date' arguments aren't supported yet",
  );
  refused(
    `{"a": "{t, time, short}"}`,
    undefined,
    "'time' arguments aren't supported yet",
  );
  refused(
    `{"a": "{n, number, ::currency/EUR}"}`,
    undefined,
    "a number's style isn't supported yet; write '{n, number}'",
  );
  refused(
    `{"a": "{n, plural, single {x} other {y}}"}`,
    undefined,
    "'single' isn't a plural category",
  );
  refused(
    `{"a": "{n, plural, one {x} one {y} other {z}}"}`,
    undefined,
    "the arm 'one' is written twice",
  );
  refused(
    `{"a": "{n, plural, other {#}} {n, select, other {y}}"}`,
    undefined,
    "the argument 'n' is used as a number and as a string",
  );
  refused(`{"a": "{0}"}`, undefined, "'0' isn't an argument name");
  refused(
    `{"a": "{n, spellout}"}`,
    undefined,
    "'spellout' isn't an argument type",
  );
  refused(
    `{"a": "{n, plural, offset:x other {x}}"}`,
    undefined,
    "an offset is a whole number",
  );
  refused(
    `{"a": 3}`,
    undefined,
    "'locales/en.json' isn't one JSON object of message strings by key",
  );
  refused(
    `{"a.b": "x", "aB": "y"}`,
    undefined,
    "the keys 'a.b' and 'aB' are both called as 'aB'",
  );
});

test("a translation may use only the source's arguments, each as the same kind", () => {
  refused(
    `{"a": "{n}"}`,
    `{"a": "{m}"}`,
    "'locales/fr.json', message 'a': the argument 'm' isn't in the message in 'locales/en.json'",
  );
  refused(
    `{"a": "{n}"}`,
    `{"a": "{n, plural, other {#}}"}`,
    "the argument 'n' is a string in 'locales/en.json' and a number here",
  );
  refused(
    `{"a": "{n, number}"}`,
    `{"a": "{n, select, other {x}}"}`,
    "the argument 'n' is a number in 'locales/en.json' and a string here",
  );
  same(
    made([
      ["en", `{"a": "{n, plural, one {# x} other {# xs}}"}`],
      ["fr", `{"a": "{n} x"}`],
    ]),
    "",
    "a plain use of a number",
  );
  same(
    made([
      ["en", `{"a": "{n} {m}"}`],
      ["fr", `{"a": "rien"}`],
    ]),
    "",
    "a translation leaving arguments out",
  );
});

test("a key one locale lacks is a warning, and the source's message stands in", () => {
  same(
    made([
      ["en", `{"a": "A", "b": "B"}`],
      ["fr", `{"a": "A", "c": "C"}`],
    ]),
    "W0021 'locales/fr.json' has a message 'c' that 'locales/en.json' doesn't, so nothing shows it\nW0021 'locales/fr.json' has no message 'b', so the one in 'locales/en.json' is shown",
    "the warnings",
  );
});

const MANIFEST = `[package]
name = "shop"
version = "0.1.0"

[i18n]
source = "locales/en.json"
`;

// A package in a fresh directory whose fish.toml names locales/en.json, with `main` and each locale
// file written.
function pkg(main: string, files: [string, string][]): string {
  const dir = scratch("fish-i18n-");
  try {
    mkdirSync(join(dir, "locales"));
    writeFileSync(join(dir, "fish.toml"), MANIFEST);
    writeFileSync(join(dir, "main.fsh"), main);
    for (const [locale, text] of files)
      writeFileSync(join(dir, "locales", `${locale}.json`), text);
  } catch (e) {
    assert(false, `can't write the package: ${e.message}`);
  }
  return dir;
}

test("a catalog's key typo or wrong argument fails the check where the program writes it", () => {
  const files: [string, string][] = [
    ["en", `{"cart.items": "{count, plural, one {# item} other {# items}}"}`],
  ];
  const cases: [string, string][] = [
    ["console.log(m.cartItem({ count: 1 }));", "main.fsh:4:"],
    ['console.log(m.cartItems({ count: "one" }));', "main.fsh:4:"],
    ["console.log(m.cartItems({}));", "main.fsh:4:"],
  ];
  for (const [line, at] of cases) {
    const dir = pkg(
      `import { Messages } from "std:i18n";\nfunction main() {\n  const m = Messages.for("en");\n  ${line}\n}\n`,
      files,
    );
    const run = checkFileInProcess(join(dir, "main.fsh"));
    assert(
      !run.ok && run.errorText.includes(at),
      `${line}\nstderr:\n${run.errorText}`,
    );
    removed(dir);
  }
});

test("a translation's errors and warnings point at the import of std:i18n", () => {
  const main = `import { Messages } from "std:i18n";\nfunction main() {\n  console.log(Messages.for("fr").a());\n}\n`;
  let dir = pkg(main, [
    ["en", `{"a": "A", "b": "B"}`],
    ["fr", `{"a": "{x}"}`],
  ]);
  let run = checkFileInProcess(join(dir, "main.fsh"));
  assert(
    !run.ok &&
      run.errorText.includes(
        "main.fsh:1:1: error[E1120]: 'locales/fr.json', message 'a': the argument 'x' isn't in the message",
      ),
    run.errorText,
  );
  removed(dir);
  dir = pkg(main, [
    ["en", `{"a": "A", "b": "B"}`],
    ["fr", `{"a": "Á"}`],
  ]);
  run = checkFileInProcess(join(dir, "main.fsh"));
  assert(
    run.ok &&
      run.warningText.includes(
        "main.fsh:1:1: warning[W0021]: 'locales/fr.json' has no message 'b'",
      ),
    run.warningText,
  );
  removed(dir);
});
