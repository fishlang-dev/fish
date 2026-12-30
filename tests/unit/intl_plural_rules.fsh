// Unit tests for Intl.PluralRules / std:intl's PluralRules across CLDR cardinal and ordinal
// locales, digit formatting options, resolvedOptions(), supportedLocalesOf(), edge cases,
// and RangeError validation.
import { join } from "std:path";
import { fishc, read, removed, root, scratch, write } from "./support.fsh";

function writeIntlModule(dir: string): void {
  const intlSrc = read(join(root(), "src/std/modules/intl.fsh"));
  const pluralsSrc = read(join(root(), "src/std/modules/plurals.fsh"));
  write(join(dir, "intl_mod.fsh"), intlSrc + "\n" + pluralsSrc);
}

function runSuite(dir: string, name: string, source: string): void {
  write(
    join(dir, "fish.toml"),
    `[package]\nname = "intl-plural-rules-test"\nversion = "0.1.0"\n`,
  );
  const file = join(dir, name);
  write(file, source);
  const res = fishc(dir, ["test", file]);
  if (res.code !== 0) {
    assert(
      false,
      `${name} failed (exit ${res.code}):\nstdout:\n${res.out}\nstderr:\n${res.err}`,
    );
  }
}

test("PluralRules cardinal, ordinal, digit options, resolvedOptions, supportedLocalesOf, and edge cases", () => {
  const dir = scratch("fish-intl-plural-rules-");
  try {
    writeIntlModule(dir);
    runSuite(
      dir,
      "suite.fsh",
      `import {
  PluralRules,
  ordinalCategory,
  pluralCategory,
  type PluralCategory,
  type PluralRulesOptions,
  type ResolvedPluralRulesOptions,
} from "./intl_mod.fsh";

function sameStr(got: string, want: string, label: string): void {
  assert(got === want, label + ": got " + got + ", want " + want);
}

function sameList(got: Ref<string[]>, want: Ref<string[]>, label: string): void {
  sameStr(got.join(","), want.join(","), label);
}

function sameCats(
  got: Ref<PluralCategory[]>,
  want: Ref<string[]>,
  label: string,
): void {
  sameStr(got.join(","), want.join(","), label);
}

function makePR(
  locales?: string | string[],
  options?: PluralRulesOptions,
): PluralRules {
  try {
    return new PluralRules(locales, options);
  } catch (e) {
    panic("unexpected RangeError: " + e.message);
  }
}

function supportedPR(
  locales: string | string[],
  options?: PluralRulesOptions,
): string[] {
  try {
    return PluralRules.supportedLocalesOf(locales, options);
  } catch (e) {
    panic("unexpected RangeError: " + e.message);
  }
}

test("cardinal rules across diverse CLDR locales", () => {
  const en = makePR("en");
  sameStr(en.select(1), "one", "en 1");
  sameStr(en.select(0), "other", "en 0");
  sameStr(en.select(2), "other", "en 2");
  sameStr(en.select(11), "other", "en 11");
  sameStr(en.select(1.0), "one", "en 1.0");
  sameStr(en.select(1.5), "other", "en 1.5");

  const fr = makePR("fr");
  sameStr(fr.select(0), "one", "fr 0");
  sameStr(fr.select(1), "one", "fr 1");
  sameStr(fr.select(1.5), "one", "fr 1.5");
  sameStr(fr.select(2), "other", "fr 2");
  sameStr(fr.select(1000000), "many", "fr 1000000");

  const ru = makePR("ru");
  sameStr(ru.select(1), "one", "ru 1");
  sameStr(ru.select(21), "one", "ru 21");
  sameStr(ru.select(2), "few", "ru 2");
  sameStr(ru.select(3), "few", "ru 3");
  sameStr(ru.select(24), "few", "ru 24");
  sameStr(ru.select(5), "many", "ru 5");
  sameStr(ru.select(11), "many", "ru 11");
  sameStr(ru.select(14), "many", "ru 14");
  sameStr(ru.select(1.5), "other", "ru 1.5");

  const pl = makePR("pl");
  sameStr(pl.select(1), "one", "pl 1");
  sameStr(pl.select(2), "few", "pl 2");
  sameStr(pl.select(22), "few", "pl 22");
  sameStr(pl.select(12), "many", "pl 12");
  sameStr(pl.select(25), "many", "pl 25");
  sameStr(pl.select(1.5), "other", "pl 1.5");

  const cs = makePR("cs");
  sameStr(cs.select(1), "one", "cs 1");
  sameStr(cs.select(2), "few", "cs 2");
  sameStr(cs.select(4), "few", "cs 4");
  sameStr(cs.select(5), "other", "cs 5");
  sameStr(cs.select(1.5), "many", "cs 1.5");

  const ar = makePR("ar");
  sameStr(ar.select(0), "zero", "ar 0");
  sameStr(ar.select(1), "one", "ar 1");
  sameStr(ar.select(2), "two", "ar 2");
  sameStr(ar.select(3), "few", "ar 3");
  sameStr(ar.select(105), "few", "ar 105");
  sameStr(ar.select(11), "many", "ar 11");
  sameStr(ar.select(99), "many", "ar 99");
  sameStr(ar.select(100), "other", "ar 100");

  const ja = makePR("ja");
  sameStr(ja.select(0), "other", "ja 0");
  sameStr(ja.select(1), "other", "ja 1");
  sameStr(ja.select(2), "other", "ja 2");

  const zh = makePR("zh-Hans-CN");
  sameStr(zh.select(0), "other", "zh 0");
  sameStr(zh.select(1), "other", "zh 1");
  sameStr(zh.select(100), "other", "zh 100");

  const cy = makePR("cy");
  sameStr(cy.select(0), "zero", "cy 0");
  sameStr(cy.select(1), "one", "cy 1");
  sameStr(cy.select(2), "two", "cy 2");
  sameStr(cy.select(3), "few", "cy 3");
  sameStr(cy.select(6), "many", "cy 6");
  sameStr(cy.select(4), "other", "cy 4");

  const ptBR = makePR("pt-BR");
  const ptPT = makePR("pt-PT");
  sameStr(ptBR.select(0), "one", "pt-BR 0");
  sameStr(ptPT.select(0), "other", "pt-PT 0");

  sameStr(pluralCategory("en", 1), "one", "pluralCategory still works");
  sameStr(ordinalCategory("en", 22), "two", "ordinalCategory still works");
});

test("ordinal rules across diverse CLDR locales", () => {
  const en = makePR("en", { type: "ordinal" });
  sameStr(en.select(0), "other", "en ord 0");
  sameStr(en.select(1), "one", "en ord 1st");
  sameStr(en.select(2), "two", "en ord 2nd");
  sameStr(en.select(3), "few", "en ord 3rd");
  sameStr(en.select(4), "other", "en ord 4th");
  sameStr(en.select(11), "other", "en ord 11th");
  sameStr(en.select(12), "other", "en ord 12th");
  sameStr(en.select(13), "other", "en ord 13th");
  sameStr(en.select(21), "one", "en ord 21st");
  sameStr(en.select(22), "two", "en ord 22nd");
  sameStr(en.select(23), "few", "en ord 23rd");
  sameStr(en.select(101), "one", "en ord 101st");
  sameStr(en.select(111), "other", "en ord 111th");

  const fr = makePR("fr", { type: "ordinal" });
  sameStr(fr.select(1), "one", "fr ord 1");
  sameStr(fr.select(2), "other", "fr ord 2");
  sameStr(fr.select(21), "other", "fr ord 21");

  const cy = makePR("cy", { type: "ordinal" });
  sameStr(cy.select(0), "zero", "cy ord 0");
  sameStr(cy.select(7), "zero", "cy ord 7");
  sameStr(cy.select(1), "one", "cy ord 1");
  sameStr(cy.select(2), "two", "cy ord 2");
  sameStr(cy.select(3), "few", "cy ord 3");
  sameStr(cy.select(4), "few", "cy ord 4");
  sameStr(cy.select(5), "many", "cy ord 5");
  sameStr(cy.select(6), "many", "cy ord 6");
  sameStr(cy.select(10), "other", "cy ord 10");

  const it = makePR("it", { type: "ordinal" });
  sameStr(it.select(1), "other", "it ord 1");
  sameStr(it.select(8), "many", "it ord 8");
  sameStr(it.select(11), "many", "it ord 11");
  sameStr(it.select(80), "many", "it ord 80");
  sameStr(it.select(800), "many", "it ord 800");
  sameStr(it.select(10), "other", "it ord 10");

  const sv = makePR("sv", { type: "ordinal" });
  sameStr(sv.select(1), "one", "sv ord 1");
  sameStr(sv.select(2), "one", "sv ord 2");
  sameStr(sv.select(3), "other", "sv ord 3");
  sameStr(sv.select(11), "other", "sv ord 11");
  sameStr(sv.select(12), "other", "sv ord 12");
  sameStr(sv.select(21), "one", "sv ord 21");
  sameStr(sv.select(22), "one", "sv ord 22");
});

test("resolvedOptions() and pluralCategories", () => {
  const def = makePR().resolvedOptions();
  sameStr(def.locale, "en", "default locale");
  sameStr(def.type, "cardinal", "default type");
  assert(def.minimumIntegerDigits === 1, "default minInt");
  assert(def.minimumFractionDigits === 0, "default minFrac");
  assert(def.maximumFractionDigits === 3, "default maxFrac");
  assert(def.minimumSignificantDigits === undefined, "default minSig");
  assert(def.maximumSignificantDigits === undefined, "default maxSig");
  sameCats(def.pluralCategories, ["one", "other"], "en cardinal cats");

  const enOrd = makePR("en-US", { type: "ordinal" }).resolvedOptions();
  sameStr(enOrd.locale, "en-US", "en-US locale");
  sameStr(enOrd.type, "ordinal", "ordinal type");
  sameCats(enOrd.pluralCategories, ["one", "two", "few", "other"], "en ord cats");

  const arCats = makePR("ar").resolvedOptions().pluralCategories;
  sameCats(arCats, ["zero", "one", "two", "few", "many", "other"], "ar cardinal cats");

  const jaCats = makePR("ja").resolvedOptions().pluralCategories;
  sameCats(jaCats, ["other"], "ja cardinal cats");

  const frCats = makePR("fr").resolvedOptions().pluralCategories;
  sameCats(frCats, ["one", "many", "other"], "fr cardinal cats");

  const ruCats = makePR("ru").resolvedOptions().pluralCategories;
  sameCats(ruCats, ["one", "few", "many", "other"], "ru cardinal cats");

  const itOrdCats = makePR("it", { type: "ordinal" }).resolvedOptions().pluralCategories;
  sameCats(itOrdCats, ["many", "other"], "it ordinal cats");

  const cyOrdCats = makePR("cy", { type: "ordinal" }).resolvedOptions().pluralCategories;
  sameCats(cyOrdCats, ["zero", "one", "two", "few", "many", "other"], "cy ordinal cats");

  const sig = makePR("en", {
    minimumSignificantDigits: 2,
    maximumSignificantDigits: 4,
  }).resolvedOptions();
  assert(sig.minimumSignificantDigits === 2, "minSig 2");
  assert(sig.maximumSignificantDigits === 4, "maxSig 4");
  assert(sig.minimumFractionDigits === undefined, "sig omits minFrac");
  assert(sig.maximumFractionDigits === undefined, "sig omits maxFrac");

  const fracRaised = makePR("en", { minimumFractionDigits: 5 }).resolvedOptions();
  assert(fracRaised.minimumFractionDigits === 5, "minFrac 5");
  assert(fracRaised.maximumFractionDigits === 5, "maxFrac raised to 5");
});

test("digit formatting options affect CLDR v, f, t operands", () => {
  const enMinFrac1 = makePR("en", { minimumFractionDigits: 1 });
  sameStr(enMinFrac1.select(1), "other", "en 1 formatted as 1.0 has v=1 -> other");
  sameStr(enMinFrac1.select(1.0), "other", "en 1.0 formatted as 1.0 -> other");

  const enMaxFrac0 = makePR("en", { maximumFractionDigits: 0 });
  sameStr(enMaxFrac0.select(1.4), "one", "en 1.4 rounded to 1 -> one");
  sameStr(enMaxFrac0.select(1.5), "other", "en 1.5 rounded to 2 -> other");

  const enDefault = makePR("en");
  sameStr(enDefault.select(1.0004), "one", "en 1.0004 rounded to 3 frac -> 1 -> one");
  sameStr(enDefault.select(1.0005), "other", "en 1.0005 rounded to 1.001 -> other");

  const enMinSig2 = makePR("en", { minimumSignificantDigits: 2 });
  sameStr(enMinSig2.select(1), "other", "en 1 with minSig=2 -> 1.0 -> other");

  const enMaxSig1 = makePR("en", { maximumSignificantDigits: 1 });
  sameStr(enMaxSig1.select(1.2), "one", "en 1.2 with maxSig=1 -> 1 -> one");

  const enMinInt19 = makePR("en", { minimumIntegerDigits: 19 });
  sameStr(enMinInt19.select(1), "one", "en 1 with minInt=19 strips leading zeros -> one");
  sameStr(enMinInt19.select(0), "other", "en 0 with minInt=19 -> other");
  sameStr(enMinInt19.select(2), "other", "en 2 with minInt=19 -> other");

  const ruMinInt19 = makePR("ru", { minimumIntegerDigits: 19 });
  sameStr(ruMinInt19.select(21), "one", "ru 21 with minInt=19 -> one");

  const enMinFrac19 = makePR("en", { minimumFractionDigits: 19 });
  sameStr(enMinFrac19.select(1), "other", "en 1 with minFrac=19 -> other");
  const srMinFrac19 = makePR("sr", { minimumFractionDigits: 19 });
  sameStr(srMinFrac19.select(0), "other", "sr 0 with minFrac=19 has f=0 -> other");
  sameStr(srMinFrac19.select(0.0000000000000000001), "one", "sr 1e-19 with minFrac=19 has f=1 -> one");

  const frDef = makePR("fr");
  sameStr(frDef.select(1e25), "many", "fr 1e25 -> many");
  sameStr(enDefault.select(1e25), "other", "en 1e25 -> other");
  sameStr(enDefault.select(1e-7), "other", "en 1e-7 default maxFrac=3 -> other");
  const arDef = makePR("ar");
  sameStr(arDef.select(1e-7), "zero", "ar 1e-7 rounded to 0 -> zero");
  const arMaxFrac7 = makePR("ar", { maximumFractionDigits: 7 });
  sameStr(arMaxFrac7.select(1e-7), "other", "ar 1e-7 with maxFrac=7 -> other");
  const srMaxFrac7 = makePR("sr", { maximumFractionDigits: 7 });
  sameStr(srMaxFrac7.select(1e-7), "one", "sr 1e-7 with maxFrac=7 has f=1 -> one");
});

test("supportedLocalesOf and locale negotiation", () => {
  sameList(
    supportedPR(["zz-ZZ", "en-us", "fr-ca", "EN-US", "xx", "pt-pt"]),
    ["en-US", "fr-CA", "pt-PT"],
    "supportedLocalesOf",
  );
  sameList(
    supportedPR("ar-eg"),
    ["ar-EG"],
    "supportedLocalesOf single string",
  );
  sameStr(
    makePR(["xx-YY", "de-DE"]).resolvedOptions().locale,
    "de-DE",
    "fallback skips unsupported locale",
  );
  sameStr(
    makePR(["xx-YY"]).resolvedOptions().locale,
    "en",
    "all unsupported falls back to en",
  );
  sameStr(
    makePR("en-US-u-ca-gregory").resolvedOptions().locale,
    "en-US",
    "extensions stripped from resolved locale",
  );
});

test("negative numbers, NaN, Infinity, and invalid options throwing RangeError", () => {
  const en = makePR("en");
  sameStr(en.select(-1), "one", "en -1");
  sameStr(en.select(-0), "other", "en -0");
  sameStr(en.select(-2), "other", "en -2");
  sameStr(en.select(Number.NaN), "other", "en NaN");
  sameStr(en.select(Number.POSITIVE_INFINITY), "other", "en +Inf");
  sameStr(en.select(Number.NEGATIVE_INFINITY), "other", "en -Inf");

  const ru = makePR("ru");
  sameStr(ru.select(-21), "one", "ru -21");
  sameStr(ru.select(-3), "few", "ru -3");
  sameStr(ru.select(-5), "many", "ru -5");

  let caughtType = false;
  try {
    const _bad = new PluralRules("en", { type: "invalid" });
  } catch (e) {
    caughtType = e instanceof RangeError;
  }
  assert(caughtType, "invalid type throws RangeError");

  let caughtMatcher = false;
  try {
    const _bad = new PluralRules("en", { localeMatcher: "fuzzy" });
  } catch (e) {
    caughtMatcher = e instanceof RangeError;
  }
  assert(caughtMatcher, "invalid localeMatcher throws RangeError");

  let caughtFracOrder = false;
  try {
    const _bad = new PluralRules("en", {
      minimumFractionDigits: 3,
      maximumFractionDigits: 1,
    });
  } catch (e) {
    caughtFracOrder = e instanceof RangeError;
  }
  assert(caughtFracOrder, "minFrac > maxFrac throws RangeError");

  let caughtSigRange = false;
  try {
    const _bad = new PluralRules("en", { minimumSignificantDigits: 0 });
  } catch (e) {
    caughtSigRange = e instanceof RangeError;
  }
  assert(caughtSigRange, "minSig < 1 throws RangeError");

  let caughtLocale = false;
  try {
    const _bad = new PluralRules("123-bad");
  } catch (e) {
    caughtLocale = e instanceof RangeError;
  }
  assert(caughtLocale, "invalid language tag throws RangeError");

  let caughtSupportedLocale = false;
  try {
    const _bad = PluralRules.supportedLocalesOf("");
  } catch (e) {
    caughtSupportedLocale = e instanceof RangeError;
  }
  assert(caughtSupportedLocale, "supportedLocalesOf empty tag throws RangeError");
});
`,
    );
  } finally {
    removed(dir);
  }
});

test("global Intl.PluralRules namespace wrapper compiles and runs identically", () => {
  const dir = scratch("fish-intl-global-plural-rules-");
  try {
    const intlSrc = read(join(root(), "src/std/modules/intl.fsh"));
    const pluralsSrc = read(join(root(), "src/std/modules/plurals.fsh"));
    runSuite(
      dir,
      "global_ns.fsh",
      `namespace Intl {
${intlSrc}
${pluralsSrc}
}

test("Intl.PluralRules works through namespace Intl", () => {
  try {
    const pr = new Intl.PluralRules("en", { type: "ordinal" });
    assert(pr.select(1) === "one", "1st");
    assert(pr.select(2) === "two", "2nd");
    assert(pr.select(3) === "few", "3rd");
    assert(pr.select(11) === "other", "11th");
    const opts: Intl.ResolvedPluralRulesOptions = pr.resolvedOptions();
    assert(opts.locale === "en", "locale");
    assert(opts.type === "ordinal", "type");
    assert(opts.pluralCategories.join(",") === "one,two,few,other", "cats");
    const sup = Intl.PluralRules.supportedLocalesOf(["xx", "fr-FR", "cy"]);
    assert(sup.join(",") === "fr-FR,cy", "supportedLocalesOf");
  } catch (e) {
    assert(false, e.message);
  }
});
`,
    );
  } finally {
    removed(dir);
  }
});
