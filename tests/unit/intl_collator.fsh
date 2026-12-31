// Unit tests for Intl.Collator (and std:intl exports), covering sensitivity modes,
// numeric natural sort (including arbitrarily long digit sequences and leading zeros),
// ignorePunctuation, caseFirst, resolvedOptions(), supportedLocalesOf(), and RangeError validation.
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
    `[package]\nname = "intl-collator-test"\nversion = "0.1.0"\n`,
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

test("Collator full suite", () => {
  const dir = scratch("fish-intl-collator-");
  try {
    writeIntlModule(dir);
    runSuite(
      dir,
      "suite.fsh",
      `import {
  Collator,
  type CollatorOptions,
  type ResolvedCollatorOptions,
} from "./intl_mod.fsh";

function sameStr(got: string, want: string, label: string): void {
  assert(got === want, label + ": got " + got + ", want " + want);
}

function sameI64(got: i64, want: i64, label: string): void {
  assert(got === want, label + ": got " + String(got) + ", want " + String(want));
}

function sameList(got: Ref<string[]>, want: Ref<string[]>, label: string): void {
  sameStr(got.join("|"), want.join("|"), label);
}

function makeCollator(
  locales?: string | string[],
  options?: CollatorOptions,
): Collator {
  try {
    return new Collator(locales, options);
  } catch (e) {
    panic("unexpected RangeError: " + e.message);
  }
}

function sortWith(items: string[], col: Ref<Collator>): string[] {
  let out: string[] = [];
  for (const s of items) out.push(s.clone());
  // Simple insertion sort so comparator behavior is exercised deterministically.
  for (let i: usize = 1; i < out.length; i++) {
    let j = i;
    while (j > 0 && col.compare(out[j - 1]!, out[j]!) > 0) {
      const tmp = out[j - 1]!.clone();
      out[j - 1] = out[j]!.clone();
      out[j] = tmp;
      j--;
    }
  }
  return out;
}

test("Collator default variant ordering and multi-level sorting", () => {
  const col = makeCollator("en");
  sameI64(col.compare("a", "a"), 0, "equal ascii");
  sameI64(col.compare("a", "b"), -1, "a < b");
  sameI64(col.compare("b", "a"), 1, "b > a");
  sameI64(col.compare("apple", "Banana"), -1, "case-folded primary: apple < Banana");
  sameI64(col.compare("Banana", "apple"), 1, "Banana > apple");
  sameI64(col.compare("resume", "r\u00e9sum\u00e9"), -1, "resume < r\u00e9sum\u00e9");
  sameI64(col.compare("r\u00e9sum\u00e9", "resumes"), -1, "r\u00e9sum\u00e9 < resumes");
  sameI64(col.compare("\u00e9", "e\u0301"), 0, "NFC and NFD accented e are equal");
  sameI64(col.compare("a", "A"), -1, "default caseFirst puts lowercase before uppercase");
  sameI64(col.compare("a", "\u00e1"), -1, "variant distinguishes accent");

  const sorted = sortWith(["Banana", "apricot", "Apple", "apple"], col);
  sameList(sorted, ["apple", "Apple", "apricot", "Banana"], "default variant sort");
});

test("Collator sensitivity: base, accent, case, variant", () => {
  const base = makeCollator("en", { sensitivity: "base" });
  sameI64(base.compare("e", "\u00e9"), 0, "base: e == \u00e9");
  sameI64(base.compare("e", "E"), 0, "base: e == E");
  sameI64(base.compare("\u00e9", "E"), 0, "base: \u00e9 == E");
  sameI64(base.compare("a", "b"), -1, "base: a < b");

  const accent = makeCollator("en", { sensitivity: "accent" });
  sameI64(accent.compare("a", "A"), 0, "accent: a == A");
  sameI64(accent.compare("\u00e9", "\u00c9"), 0, "accent: \u00e9 == \u00c9");
  sameI64(accent.compare("a", "\u00e1"), -1, "accent: a < \u00e1");
  sameI64(accent.compare("\u00e1", "a"), 1, "accent: \u00e1 > a");

  const cased = makeCollator("en", { sensitivity: "case" });
  sameI64(cased.compare("a", "\u00e1"), 0, "case: a == \u00e1");
  sameI64(cased.compare("A", "\u00c1"), 0, "case: A == \u00c1");
  sameI64(cased.compare("a", "A"), -1, "case: a < A (default caseFirst)");
  sameI64(cased.compare("A", "a"), 1, "case: A > a");

  const variant = makeCollator("en", { sensitivity: "variant" });
  sameI64(variant.compare("a", "A"), -1, "variant: a != A");
  sameI64(variant.compare("a", "\u00e1"), -1, "variant: a != \u00e1");
  sameI64(variant.compare("\u00e1", "\u00c1"), -1, "variant: \u00e1 != \u00c1");
});

test("Collator numeric: true natural sort", () => {
  const nat = makeCollator("en", { numeric: true });
  const files = sortWith(["file10", "file2", "file1", "file20"], nat);
  sameList(files, ["file1", "file2", "file10", "file20"], "natural sort filenames");

  sameI64(nat.compare("file2", "file10"), -1, "file2 < file10");
  sameI64(nat.compare("file10", "file2"), 1, "file10 > file2");
  sameI64(nat.compare("item9", "item10"), -1, "item9 < item10");
  sameI64(nat.compare("v1.2.10", "v1.2.2"), 1, "semver-like natural order");
  sameI64(nat.compare("a!", "a2"), -1, "punctuation vs digit compares directly");

  // Arbitrarily long 30+ digit sequences without 64-bit integer overflow.
  const n30a = "n999999999999999999999999999999";
  const n31 = "n1000000000000000000000000000000";
  sameI64(nat.compare(n30a, n31), -1, "30 nines < 10^30");
  sameI64(nat.compare(n31, n30a), 1, "10^30 > 30 nines");

  const bigA = "id123456789012345678901234567890";
  const bigB = "id123456789012345678901234567891";
  sameI64(nat.compare(bigA, bigB), -1, "30-digit diff at last digit");
  sameI64(nat.compare(bigA, bigA), 0, "30-digit equal");

  // Leading zeros tie-break consistently and antisymmetrically.
  const z1 = nat.compare("01", "1");
  const z2 = nat.compare("1", "01");
  assert(z1 !== 0 && z1 === -z2, "01 vs 1 tie-breaks antisymmetrically");
  sameI64(nat.compare("01", "01"), 0, "01 == 01");
  sameI64(nat.compare("1", "01"), -1, "1 < 01");
  sameI64(nat.compare("01", "001"), -1, "01 < 001");
  sameI64(nat.compare("a1", "a01"), -1, "a1 < a01");
  sameI64(nat.compare("a1a", "a01b"), -1, "primary diff a < b beats leading zero");
  sameI64(nat.compare("a01a", "a1b"), -1, "primary diff a < b beats leading zero reversed");

  // Numeric combined with caseFirst.
  const natUpper = makeCollator("en", { numeric: true, caseFirst: "upper" });
  sameI64(natUpper.compare("file01A", "file1a"), -1, "numeric + caseFirst upper aligns suffix");
  const natLower = makeCollator("en", { numeric: true, caseFirst: "lower" });
  sameI64(natLower.compare("file01A", "file1a"), 1, "numeric + caseFirst lower aligns suffix");
});

test("Collator ignorePunctuation and caseFirst", () => {
  const ign = makeCollator("en", { ignorePunctuation: true });
  sameI64(ign.compare("a-b", "ab"), 0, "ignorePunctuation strips hyphen");
  sameI64(ign.compare("hello, world!", "hello world"), 0, "ignorePunctuation strips comma and bang");
  sameI64(ign.compare("foo\u2014bar", "foobar"), 0, "ignorePunctuation strips Unicode punctuation");
  sameI64(ign.compare("a-b", "ac"), -1, "ignorePunctuation still orders remaining text");

  const upper = makeCollator("en", { caseFirst: "upper" });
  sameI64(upper.compare("A", "a"), -1, "caseFirst upper: A < a");
  sameI64(upper.compare("a", "A"), 1, "caseFirst upper: a > A");
  sameI64(upper.compare("Apple", "apple"), -1, "caseFirst upper: Apple < apple");
  sameI64(upper.compare("Banana", "apple"), 1, "caseFirst upper still orders primary first");

  const lower = makeCollator("en", { caseFirst: "lower" });
  sameI64(lower.compare("a", "A"), -1, "caseFirst lower: a < A");
  sameI64(lower.compare("A", "a"), 1, "caseFirst lower: A > a");

  const caseUpper = makeCollator("en", { sensitivity: "case", caseFirst: "upper" });
  sameI64(caseUpper.compare("\u00c9", "\u00e9"), -1, "sensitivity case + caseFirst upper");
});

test("Collator resolvedOptions, supportedLocalesOf, and validation", () => {
  const defOpts: ResolvedCollatorOptions = makeCollator().resolvedOptions();
  sameStr(defOpts.locale, "en", "default locale");
  sameStr(defOpts.usage, "sort", "default usage");
  sameStr(defOpts.sensitivity, "variant", "default sensitivity");
  assert(!defOpts.ignorePunctuation, "default ignorePunctuation is false");
  sameStr(defOpts.collation, "default", "default collation");
  assert(!defOpts.numeric, "default numeric is false");
  sameStr(defOpts.caseFirst, "false", "default caseFirst");

  const customOpts = makeCollator("de-de-u-co-phonebk", {
    usage: "search",
    sensitivity: "base",
    ignorePunctuation: true,
    numeric: true,
    caseFirst: "upper",
    localeMatcher: "lookup",
  }).resolvedOptions();
  sameStr(customOpts.locale, "de-DE", "canonicalized stripped locale");
  sameStr(customOpts.usage, "search", "search usage");
  sameStr(customOpts.sensitivity, "base", "base sensitivity");
  assert(customOpts.ignorePunctuation, "ignorePunctuation true");
  assert(customOpts.numeric, "numeric true");
  sameStr(customOpts.caseFirst, "upper", "caseFirst upper");

  let sup: string[] = [];
  try {
    sup = Collator.supportedLocalesOf(["en-us", "EN-US", "fr-fr", "sv"]);
  } catch (e) {
    panic("unexpected RangeError: " + e.message);
  }
  sameList(sup, ["en-US", "fr-FR", "sv"], "supportedLocalesOf canonicalizes and deduplicates");

  let caughtUsage = false;
  try {
    const _bad = new Collator("en", { usage: "filter" });
  } catch (e) {
    caughtUsage = e instanceof RangeError;
  }
  assert(caughtUsage, "invalid usage throws RangeError");

  let caughtSensitivity = false;
  try {
    const _bad = new Collator("en", { sensitivity: "exact" });
  } catch (e) {
    caughtSensitivity = e instanceof RangeError;
  }
  assert(caughtSensitivity, "invalid sensitivity throws RangeError");

  let caughtCaseFirst = false;
  try {
    const _bad = new Collator("en", { caseFirst: "mixed" });
  } catch (e) {
    caughtCaseFirst = e instanceof RangeError;
  }
  assert(caughtCaseFirst, "invalid caseFirst throws RangeError");

  let caughtMatcher = false;
  try {
    const _bad = new Collator("en", { localeMatcher: "exact" });
  } catch (e) {
    caughtMatcher = e instanceof RangeError;
  }
  assert(caughtMatcher, "invalid localeMatcher throws RangeError");

  let caughtSupMatcher = false;
  try {
    const _bad = Collator.supportedLocalesOf("en", { localeMatcher: "bad" });
  } catch (e) {
    caughtSupMatcher = e instanceof RangeError;
  }
  assert(caughtSupMatcher, "supportedLocalesOf invalid localeMatcher throws RangeError");

  let caughtLocale = false;
  try {
    const _bad = new Collator("not_a_valid_locale_123456789");
  } catch (e) {
    caughtLocale = e instanceof RangeError;
  }
  assert(caughtLocale, "invalid locale tag throws RangeError");
});
`,
    );
  } finally {
    removed(dir);
  }
});

test("global Intl.Collator namespace wrapper compiles and runs", () => {
  const dir = scratch("fish-intl-global-collator-");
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

test("Intl.Collator works through namespace Intl", () => {
  try {
    const nat = new Intl.Collator("en-US", { numeric: true });
    assert(nat.compare("file2", "file10") === -1, "file2 < file10");
    assert(nat.compare("file10", "file2") === 1, "file10 > file2");
    const opts: Intl.ResolvedCollatorOptions = nat.resolvedOptions();
    assert(opts.locale === "en-US", "locale");
    assert(opts.numeric, "numeric");
    assert(opts.sensitivity === "variant", "sensitivity");

    const base = new Intl.Collator("en", { sensitivity: "base" });
    assert(base.compare("e", "\u00e9") === 0, "e == \u00e9");
    assert(base.compare("e", "E") === 0, "e == E");

    const sup = Intl.Collator.supportedLocalesOf(["en-us", "fr-FR"]);
    assert(sup.join(",") === "en-US,fr-FR", "supportedLocalesOf");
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
