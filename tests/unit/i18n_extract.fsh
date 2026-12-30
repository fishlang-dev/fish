// `fishc i18n extract`: extracting W0021 missing keys into locale catalogs marked for translation,
// preserving existing key order, indentation, line endings and trailing newline, with dry-run,
// JSON output and idempotence.
import { mkdirSync, writeFileSync } from "std:fs";
import { join } from "std:path";
import { commandNamed, flagsOf, helpOf } from "../../src/commands.fsh";
import {
  catalogModule,
  detectIndent,
  extractCatalogs,
  extractI18nCatalogs,
  formatExtractJson,
  formatExtractText,
  insertMissingEntries,
  markForTranslation,
  type ExtractedEntry,
  type LocaleText,
} from "../../src/i18n.fsh";
import { fishc, read, removed, same, scratch } from "./support.fsh";

const MANIFEST = `[package]
name = "shop"
version = "0.1.0"

[i18n]
source = "locales/en.json"
`;

function makePkg(main: string, files: [string, string][]): string {
  const dir = scratch("fish-i18n-extract-");
  try {
    mkdirSync(join(dir, "locales"));
    writeFileSync(join(dir, "fish.toml"), MANIFEST);
    writeFileSync(join(dir, "main.fsh"), main);
    for (const [locale, text] of files)
      writeFileSync(join(dir, "locales", `${locale}.json`), text);
  } catch (e) {
    assert(false, `can't write package: ${e.message}`);
  }
  return dir;
}

test("commands.fsh registers fishc i18n extract with --dry-run and --json", () => {
  const cmd = commandNamed("i18n");
  assert(cmd !== undefined, "i18n command should be registered");
  const help = helpOf("i18n")!;
  assert(
    help.includes("fishc i18n extract"),
    `help should mention extract: ${help}`,
  );
  const flags = flagsOf("i18n");
  assert(flags.includes("--dry-run"), "flags include --dry-run");
  assert(flags.includes("--json"), "flags include --json");
});

test("markForTranslation marks values clearly and keeps ICU placeholders intact", () => {
  same(markForTranslation("Welcome"), "[TODO] Welcome", "plain message");
  same(
    markForTranslation("Hello, {name}!"),
    "[TODO] Hello, {name}!",
    "simple placeholder",
  );
  same(
    markForTranslation(
      "{count, plural, =0 {Empty} one {# item} other {# items}}",
    ),
    "[TODO] {count, plural, =0 {Empty} one {# item} other {# items}}",
    "plural message",
  );
  same(markForTranslation(""), "[TODO]", "empty message");
});

test("insertMissingEntries preserves key order, 2/4-space and tab indent, single-line and CRLF", () => {
  const entries: ExtractedEntry[] = [
    { key: "party", value: "[TODO] {host} invites {count, number}" },
    { key: "title", value: "[TODO] Welcome" },
  ];

  // 2-space indent, non-alphabetical existing key order, trailing newline.
  const twoSpace =
    '{\n  "z.last": "Dernier",\n  "a.first": "Premier"\n}\n';
  same(detectIndent(twoSpace), "  ", "detect 2-space indent");
  same(
    insertMissingEntries(twoSpace, entries, "  "),
    '{\n  "z.last": "Dernier",\n  "a.first": "Premier",\n  "party": "[TODO] {host} invites {count, number}",\n  "title": "[TODO] Welcome"\n}\n',
    "2-space indent + trailing newline + key order",
  );

  // 4-space indent, no trailing newline.
  const fourSpace = '{\n    "greeting": "Hallo, {name}!"\n}';
  same(detectIndent(fourSpace), "    ", "detect 4-space indent");
  same(
    insertMissingEntries(fourSpace, entries, "  "),
    '{\n    "greeting": "Hallo, {name}!",\n    "party": "[TODO] {host} invites {count, number}",\n    "title": "[TODO] Welcome"\n}',
    "4-space indent without trailing newline",
  );

  // Tab indent with ICU braces inside existing string values.
  const tabbed =
    '{\n\t"cart.items": "{count, plural, one {# article} other {# articles}}"\n}\n';
  same(detectIndent(tabbed), "\t", "detect tab indent");
  same(
    insertMissingEntries(tabbed, [{ key: "title", value: "[TODO] Welcome" }], "  "),
    '{\n\t"cart.items": "{count, plural, one {# article} other {# articles}}",\n\t"title": "[TODO] Welcome"\n}\n',
    "tab indent with ICU braces in existing value",
  );

  // Single-line objects (spaced and compact).
  same(
    insertMissingEntries('{"a": "Á"}', [{ key: "b", value: "[TODO] B" }], "  "),
    '{"a": "Á", "b": "[TODO] B"}',
    "single-line spaced",
  );
  same(
    insertMissingEntries('{"a":"Á"}\n', [{ key: "b", value: "[TODO] B" }], "  "),
    '{"a":"Á","b":"[TODO] B"}\n',
    "single-line compact with trailing newline",
  );

  // Empty catalog falls back to source indent.
  same(
    insertMissingEntries("{}\n", [{ key: "a", value: "[TODO] A" }], "    "),
    '{\n    "a": "[TODO] A"\n}\n',
    "empty catalog uses source indent",
  );

  // CRLF line endings preserved.
  const crlf = '{\r\n  "a": "A"\r\n}\r\n';
  same(
    insertMissingEntries(crlf, [{ key: "b", value: "[TODO] B" }], "  "),
    '{\r\n  "a": "A",\r\n  "b": "[TODO] B"\r\n}\r\n',
    "CRLF preserved",
  );
});

test("extractCatalogs matches W0021 missing keys across locales and silences W0021", () => {
  const files: LocaleText[] = [
    {
      locale: "en",
      written: "locales/en.json",
      text: '{\n  "greeting": "Hello, {name}!",\n  "cart.items": "{count, plural, one {# item} other {# items}}",\n  "title": "Welcome"\n}\n',
    },
    {
      locale: "fr",
      written: "locales/fr.json",
      text: '{\n  "title": "Bienvenue"\n}\n',
    },
    {
      locale: "de",
      written: "locales/de.json",
      text: '{\n    "greeting": "Hallo, {name}!",\n    "title": "Willkommen"\n}\n',
    },
  ];
  const paths = ["locales/en.json", "locales/fr.json", "locales/de.json"];

  try {
    // Before extract, catalogModule emits W0021 for the exact missing keys.
    const before = catalogModule(files, 0, 1);
    same(
      `${before.warnings.length}`,
      "3",
      "3 W0021 missing-key warnings before extract",
    );

    const extracted = extractCatalogs(files, paths, false);
    same(`${extracted.addedCount}`, "3", "3 keys extracted across 2 locales");
    same(`${extracted.locales.length}`, "2", "2 translation locales");

    const fr = extracted.locales[0]!.clone();
    same(fr.locale, "fr", "first locale is fr");
    same(`${fr.added.length}`, "2", "fr missing 2 keys");
    same(fr.added[0]!.key, "greeting", "fr first missing key in source order");
    same(
      fr.added[1]!.key,
      "cart.items",
      "fr second missing key in source order",
    );

    const de = extracted.locales[1]!.clone();
    same(de.locale, "de", "second locale is de");
    same(`${de.added.length}`, "1", "de missing 1 key");
    same(de.added[0]!.key, "cart.items", "de missing cart.items");

    // Re-checking the extracted catalogs produces 0 W0021 warnings and 0 errors.
    const afterFiles: LocaleText[] = [
      files[0]!.clone(),
      { locale: fr.locale, written: fr.written, text: fr.text },
      { locale: de.locale, written: de.written, text: de.text },
    ];
    const after = catalogModule(afterFiles, 0, 1);
    same(`${after.warnings.length}`, "0", "0 W0021 warnings after extract");
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  }
});

test("extractI18nCatalogs writes missing keys, supports --dry-run, JSON output and idempotence", () => {
  const main = `import { Messages } from "std:i18n";
function main() {
  const m = Messages.for("fr");
  console.log(m.greeting({ name: "Ada" }));
  console.log(m.cartItems({ count: 2 }));
  console.log(m.title());
}
`;
  const enText =
    '{\n  "greeting": "Hello, {name}!",\n  "cart.items": "{count, plural, one {# item} other {# items}}",\n  "title": "Welcome"\n}\n';
  const frBefore = '{\n  "title": "Bienvenue"\n}\n';
  const deBefore =
    '{\n    "title": "Willkommen",\n    "greeting": "Hallo, {name}!"\n}';
  const esBefore =
    '{\n  "greeting": "¡Hola, {name}!",\n  "cart.items": "{count, plural, one {# artículo} other {# artículos}}",\n  "title": "Bienvenido"\n}\n';

  const dir = makePkg(main, [
    ["en", enText],
    ["fr", frBefore],
    ["de", deBefore],
    ["es", esBefore],
  ]);

  try {
    const mainPath = join(dir, "main.fsh");
    const frPath = join(dir, "locales", "fr.json");
    const dePath = join(dir, "locales", "de.json");
    const esPath = join(dir, "locales", "es.json");

    // 1. Before extract, fishc check emits W0021 for fr and de.
    const checkBefore = fishc(dir, ["check", "main.fsh"]);
    assert(
      checkBefore.code === 0 && checkBefore.err.includes("warning[W0021]"),
      `expected W0021 before extract:\n${checkBefore.err}`,
    );

    // 2. --dry-run reports additions without touching any file on disk.
    const dry = extractI18nCatalogs(mainPath, true);
    same(`${dry.addedCount}`, "3", "dry-run reports 3 missing keys");
    const dryText = formatExtractText(dry);
    assert(
      dryText.includes("locales/de.json: would add 1 key: cart.items"),
      `dry-run text for de:\n${dryText}`,
    );
    assert(
      dryText.includes("locales/fr.json: would add 2 keys: greeting, cart.items"),
      `dry-run text for fr:\n${dryText}`,
    );
    const dryJson = formatExtractJson(dry);
    assert(dryJson.includes('"dryRun":true'), `dry-run json: ${dryJson}`);
    assert(dryJson.includes('"addedCount":3'), `dry-run json count: ${dryJson}`);
    same(read(frPath), frBefore, "dry-run leaves fr.json untouched");
    same(read(dePath), deBefore, "dry-run leaves de.json untouched");
    same(read(esPath), esBefore, "dry-run leaves es.json untouched");

    // 3. Real extract writes missing keys, preserving order, indentation and trailing newline.
    const applied = extractI18nCatalogs(mainPath, false);
    same(`${applied.addedCount}`, "3", "applied adds 3 keys");
    const appliedText = formatExtractText(applied);
    assert(
      appliedText.includes("locales/de.json: added 1 key: cart.items"),
      `applied text for de:\n${appliedText}`,
    );
    assert(
      appliedText.includes("locales/fr.json: added 2 keys: greeting, cart.items"),
      `applied text for fr:\n${appliedText}`,
    );

    const expectedFr =
      '{\n  "title": "Bienvenue",\n  "greeting": "[TODO] Hello, {name}!",\n  "cart.items": "[TODO] {count, plural, one {# item} other {# items}}"\n}\n';
    const expectedDe =
      '{\n    "title": "Willkommen",\n    "greeting": "Hallo, {name}!",\n    "cart.items": "[TODO] {count, plural, one {# item} other {# items}}"\n}';
    same(read(frPath), expectedFr, "fr.json updated preserving 2-space indent + trailing newline");
    same(read(dePath), expectedDe, "de.json updated preserving key order + 4-space indent + no trailing newline");
    same(read(esPath), esBefore, "complete es.json untouched");

    // 4. After extract, fishc check is clean with ZERO W0021 warnings.
    const checkAfter = fishc(dir, ["check", "main.fsh"]);
    assert(
      checkAfter.code === 0 && !checkAfter.err.includes("W0021"),
      `expected no W0021 after extract:\n${checkAfter.err}`,
    );

    // 5. Idempotence: re-running extract adds 0 keys and leaves files unchanged.
    const second = extractI18nCatalogs(mainPath, false);
    same(`${second.addedCount}`, "0", "second extract adds 0 keys");
    same(
      formatExtractText(second),
      "all locale catalogs are up to date",
      "idempotent text",
    );
    const secondJson = formatExtractJson(second);
    assert(secondJson.includes('"addedCount":0'), `idempotent json: ${secondJson}`);
    same(read(frPath), expectedFr, "fr.json unchanged on second run");
    same(read(dePath), expectedDe, "de.json unchanged on second run");
  } catch (e) {
    assert(false, `unexpected error: ${e.message}`);
  } finally {
    removed(dir);
  }
});
