// Unit tests for Intl.RelativeTimeFormat and Intl.ListFormat (and std:intl exports)
// scoped to English locales, covering all styles, types, units, numeric modes,
// formatToParts(), resolvedOptions(), supportedLocalesOf(), and RangeError validation.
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
    `[package]\nname = "intl-rtf-list-test"\nversion = "0.1.0"\n`,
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

test("RelativeTimeFormat and ListFormat full English suite", () => {
  const dir = scratch("fish-intl-rtf-list-");
  try {
    writeIntlModule(dir);
    runSuite(
      dir,
      "suite.fsh",
      `import {
  RelativeTimeFormat,
  ListFormat,
  type RelativeTimeFormatOptions,
  type ResolvedRelativeTimeFormatOptions,
  type RelativeTimeFormatPart,
  type ListFormatOptions,
  type ResolvedListFormatOptions,
  type ListFormatPart,
} from "./intl_mod.fsh";

function sameStr(got: string, want: string, label: string): void {
  assert(got === want, label + ": got " + got + ", want " + want);
}

function sameList(got: Ref<string[]>, want: Ref<string[]>, label: string): void {
  sameStr(got.join("|"), want.join("|"), label);
}

function makeRTF(
  locales?: string | string[],
  options?: RelativeTimeFormatOptions,
): RelativeTimeFormat {
  try {
    return new RelativeTimeFormat(locales, options);
  } catch (e) {
    panic("unexpected RangeError: " + e.message);
  }
}

function fmtRTF(
  rtf: Ref<RelativeTimeFormat>,
  value: f64,
  unit: string,
): string {
  try {
    return rtf.format(value, unit);
  } catch (e) {
    panic("unexpected RangeError in format: " + e.message);
  }
}

function partsRTF(
  rtf: Ref<RelativeTimeFormat>,
  value: f64,
  unit: string,
): RelativeTimeFormatPart[] {
  try {
    return rtf.formatToParts(value, unit);
  } catch (e) {
    panic("unexpected RangeError in formatToParts: " + e.message);
  }
}

function makeLF(
  locales?: string | string[],
  options?: ListFormatOptions,
): ListFormat {
  try {
    return new ListFormat(locales, options);
  } catch (e) {
    panic("unexpected RangeError: " + e.message);
  }
}

test("RelativeTimeFormat numeric: always across all units and styles", () => {
  const longRtf = makeRTF("en");
  sameStr(fmtRTF(longRtf, -3, "day"), "3 days ago", "long -3 day");
  sameStr(fmtRTF(longRtf, -3, "days"), "3 days ago", "long -3 days");
  sameStr(fmtRTF(longRtf, -1, "day"), "1 day ago", "long -1 day");
  sameStr(fmtRTF(longRtf, 1, "day"), "in 1 day", "long 1 day");
  sameStr(fmtRTF(longRtf, 2, "hour"), "in 2 hours", "long 2 hour");
  sameStr(fmtRTF(longRtf, 2, "hours"), "in 2 hours", "long 2 hours");
  sameStr(fmtRTF(longRtf, 0, "second"), "in 0 seconds", "long +0 second");
  sameStr(fmtRTF(longRtf, -0.0, "second"), "0 seconds ago", "long -0 second");
  sameStr(fmtRTF(longRtf, -1, "year"), "1 year ago", "long -1 year");
  sameStr(fmtRTF(longRtf, 2, "years"), "in 2 years", "long 2 years");
  sameStr(fmtRTF(longRtf, -1, "quarter"), "1 quarter ago", "long -1 quarter");
  sameStr(fmtRTF(longRtf, 3, "quarters"), "in 3 quarters", "long 3 quarters");
  sameStr(fmtRTF(longRtf, -1, "month"), "1 month ago", "long -1 month");
  sameStr(fmtRTF(longRtf, 4, "months"), "in 4 months", "long 4 months");
  sameStr(fmtRTF(longRtf, -1, "week"), "1 week ago", "long -1 week");
  sameStr(fmtRTF(longRtf, 5, "weeks"), "in 5 weeks", "long 5 weeks");
  sameStr(fmtRTF(longRtf, -1, "minute"), "1 minute ago", "long -1 minute");
  sameStr(fmtRTF(longRtf, 6, "minutes"), "in 6 minutes", "long 6 minutes");
  sameStr(fmtRTF(longRtf, 1.5, "day"), "in 1.5 days", "long 1.5 day");
  sameStr(fmtRTF(longRtf, -1.5, "hour"), "1.5 hours ago", "long -1.5 hour");
  sameStr(fmtRTF(longRtf, 1234.5, "day"), "in 1,234.5 days", "long grouped decimal");
  sameStr(fmtRTF(longRtf, 1000000, "second"), "in 1,000,000 seconds", "long million");

  const shortRtf = makeRTF("en-US", { style: "short" });
  sameStr(fmtRTF(shortRtf, -2, "year"), "2 yr. ago", "short -2 year");
  sameStr(fmtRTF(shortRtf, 1, "year"), "in 1 yr.", "short 1 year");
  sameStr(fmtRTF(shortRtf, -1, "quarter"), "1 qtr. ago", "short -1 quarter");
  sameStr(fmtRTF(shortRtf, 2, "quarter"), "in 2 qtrs.", "short 2 quarter");
  sameStr(fmtRTF(shortRtf, -2, "month"), "2 mo. ago", "short -2 month");
  sameStr(fmtRTF(shortRtf, 2, "week"), "in 2 wk.", "short 2 week");
  sameStr(fmtRTF(shortRtf, -1, "day"), "1 day ago", "short -1 day");
  sameStr(fmtRTF(shortRtf, 3, "day"), "in 3 days", "short 3 day");
  sameStr(fmtRTF(shortRtf, -1, "hour"), "1 hr. ago", "short -1 hour");
  sameStr(fmtRTF(shortRtf, 2, "minute"), "in 2 min.", "short 2 minute");
  sameStr(fmtRTF(shortRtf, -5, "second"), "5 sec. ago", "short -5 second");

  const narrowRtf = makeRTF("en-GB", { style: "narrow" });
  sameStr(fmtRTF(narrowRtf, -2, "year"), "2y ago", "narrow -2 year");
  sameStr(fmtRTF(narrowRtf, 1, "quarter"), "in 1q", "narrow 1 quarter");
  sameStr(fmtRTF(narrowRtf, -3, "month"), "3mo ago", "narrow -3 month");
  sameStr(fmtRTF(narrowRtf, 2, "week"), "in 2w", "narrow 2 week");
  sameStr(fmtRTF(narrowRtf, -4, "day"), "4d ago", "narrow -4 day");
  sameStr(fmtRTF(narrowRtf, 2, "hour"), "in 2h", "narrow 2 hour");
  sameStr(fmtRTF(narrowRtf, -1, "minute"), "1m ago", "narrow -1 minute");
  sameStr(fmtRTF(narrowRtf, 0, "second"), "in 0s", "narrow 0 second");
  sameStr(fmtRTF(narrowRtf, -0.0, "second"), "0s ago", "narrow -0 second");
});

test("RelativeTimeFormat numeric: auto across all units and styles", () => {
  const autoLong = makeRTF("en", { numeric: "auto", style: "long" });
  sameStr(fmtRTF(autoLong, -1, "day"), "yesterday", "auto long -1 day");
  sameStr(fmtRTF(autoLong, 0, "day"), "today", "auto long 0 day");
  sameStr(fmtRTF(autoLong, -0.0, "day"), "today", "auto long -0 day");
  sameStr(fmtRTF(autoLong, 1, "day"), "tomorrow", "auto long 1 day");
  sameStr(fmtRTF(autoLong, -2, "day"), "2 days ago", "auto long -2 day");
  sameStr(fmtRTF(autoLong, 2, "day"), "in 2 days", "auto long 2 day");

  sameStr(fmtRTF(autoLong, -1, "week"), "last week", "auto long -1 week");
  sameStr(fmtRTF(autoLong, 0, "week"), "this week", "auto long 0 week");
  sameStr(fmtRTF(autoLong, 1, "week"), "next week", "auto long 1 week");

  sameStr(fmtRTF(autoLong, -1, "month"), "last month", "auto long -1 month");
  sameStr(fmtRTF(autoLong, 0, "month"), "this month", "auto long 0 month");
  sameStr(fmtRTF(autoLong, 1, "month"), "next month", "auto long 1 month");

  sameStr(fmtRTF(autoLong, -1, "quarter"), "last quarter", "auto long -1 quarter");
  sameStr(fmtRTF(autoLong, 0, "quarter"), "this quarter", "auto long 0 quarter");
  sameStr(fmtRTF(autoLong, 1, "quarter"), "next quarter", "auto long 1 quarter");

  sameStr(fmtRTF(autoLong, -1, "year"), "last year", "auto long -1 year");
  sameStr(fmtRTF(autoLong, 0, "year"), "this year", "auto long 0 year");
  sameStr(fmtRTF(autoLong, 1, "year"), "next year", "auto long 1 year");

  sameStr(fmtRTF(autoLong, 0, "hour"), "this hour", "auto long 0 hour");
  sameStr(fmtRTF(autoLong, -1, "hour"), "1 hour ago", "auto long -1 hour");
  sameStr(fmtRTF(autoLong, 1, "hour"), "in 1 hour", "auto long 1 hour");

  sameStr(fmtRTF(autoLong, 0, "minute"), "this minute", "auto long 0 minute");
  sameStr(fmtRTF(autoLong, -1, "minute"), "1 minute ago", "auto long -1 minute");
  sameStr(fmtRTF(autoLong, 1, "minute"), "in 1 minute", "auto long 1 minute");

  sameStr(fmtRTF(autoLong, 0, "second"), "now", "auto long 0 second");
  sameStr(fmtRTF(autoLong, -0.0, "second"), "now", "auto long -0 second");
  sameStr(fmtRTF(autoLong, -1, "second"), "1 second ago", "auto long -1 second");
  sameStr(fmtRTF(autoLong, 1, "second"), "in 1 second", "auto long 1 second");

  const autoShort = makeRTF("en", { numeric: "auto", style: "short" });
  sameStr(fmtRTF(autoShort, -1, "year"), "last yr.", "auto short -1 year");
  sameStr(fmtRTF(autoShort, 0, "year"), "this yr.", "auto short 0 year");
  sameStr(fmtRTF(autoShort, 1, "year"), "next yr.", "auto short 1 year");
  sameStr(fmtRTF(autoShort, -1, "quarter"), "last qtr.", "auto short -1 quarter");
  sameStr(fmtRTF(autoShort, 0, "month"), "this mo.", "auto short 0 month");
  sameStr(fmtRTF(autoShort, 1, "week"), "next wk.", "auto short 1 week");
  sameStr(fmtRTF(autoShort, -1, "day"), "yesterday", "auto short -1 day");
  sameStr(fmtRTF(autoShort, 0, "second"), "now", "auto short 0 second");
  sameStr(fmtRTF(autoShort, -1, "hour"), "1 hr. ago", "auto short -1 hour");

  const autoNarrow = makeRTF("en", { numeric: "auto", style: "narrow" });
  sameStr(fmtRTF(autoNarrow, -1, "week"), "last wk.", "auto narrow -1 week");
  sameStr(fmtRTF(autoNarrow, 0, "day"), "today", "auto narrow 0 day");
  sameStr(fmtRTF(autoNarrow, 0, "hour"), "this hour", "auto narrow 0 hour");
  sameStr(fmtRTF(autoNarrow, 1, "hour"), "in 1h", "auto narrow 1 hour");
  sameStr(fmtRTF(autoNarrow, 0, "second"), "now", "auto narrow 0 second");
});

test("RelativeTimeFormat formatToParts()", () => {
  const rtf = makeRTF("en", { numeric: "always", style: "long" });
  const pFuture = partsRTF(rtf, 1234.5, "days");
  assert(pFuture.length === 7, "1234.5 days has 7 parts");
  sameStr(pFuture[0]!.type, "literal", "part 0 type");
  sameStr(pFuture[0]!.value, "in ", "part 0 value");
  assert(pFuture[0]!.unit === undefined, "part 0 has no unit");
  sameStr(pFuture[1]!.type, "integer", "part 1 type");
  sameStr(pFuture[1]!.value, "1", "part 1 value");
  sameStr(pFuture[1]!.unit!, "day", "part 1 singular unit");
  sameStr(pFuture[2]!.type, "group", "part 2 type");
  sameStr(pFuture[2]!.value, ",", "part 2 value");
  sameStr(pFuture[2]!.unit!, "day", "part 2 unit");
  sameStr(pFuture[3]!.type, "integer", "part 3 type");
  sameStr(pFuture[3]!.value, "234", "part 3 value");
  sameStr(pFuture[4]!.type, "decimal", "part 4 type");
  sameStr(pFuture[4]!.value, ".", "part 4 value");
  sameStr(pFuture[5]!.type, "fraction", "part 5 type");
  sameStr(pFuture[5]!.value, "5", "part 5 value");
  sameStr(pFuture[6]!.type, "literal", "part 6 type");
  sameStr(pFuture[6]!.value, " days", "part 6 value");
  assert(pFuture[6]!.unit === undefined, "part 6 has no unit");

  const pPast = partsRTF(rtf, -3, "hours");
  assert(pPast.length === 2, "-3 hours has 2 parts");
  sameStr(pPast[0]!.type, "integer", "past part 0 type");
  sameStr(pPast[0]!.value, "3", "past part 0 value");
  sameStr(pPast[0]!.unit!, "hour", "past part 0 unit");
  sameStr(pPast[1]!.type, "literal", "past part 1 type");
  sameStr(pPast[1]!.value, " hours ago", "past part 1 value");

  const autoRtf = makeRTF("en", { numeric: "auto" });
  const pAuto = partsRTF(autoRtf, -1, "day");
  assert(pAuto.length === 1, "yesterday has 1 literal part");
  sameStr(pAuto[0]!.type, "literal", "auto part type");
  sameStr(pAuto[0]!.value, "yesterday", "auto part value");
  assert(pAuto[0]!.unit === undefined, "auto part has no unit");
});

test("RelativeTimeFormat resolvedOptions, supportedLocalesOf, and validation", () => {
  const defOpts: ResolvedRelativeTimeFormatOptions = makeRTF().resolvedOptions();
  sameStr(defOpts.locale, "en", "default locale");
  sameStr(defOpts.style, "long", "default style");
  sameStr(defOpts.numeric, "always", "default numeric");
  sameStr(defOpts.numberingSystem, "latn", "default numberingSystem");

  const customOpts = makeRTF("en-US-u-ca-gregory", {
    style: "short",
    numeric: "auto",
  }).resolvedOptions();
  sameStr(customOpts.locale, "en-US", "stripped locale");
  sameStr(customOpts.style, "short", "short style");
  sameStr(customOpts.numeric, "auto", "auto numeric");

  sameStr(
    makeRTF(["de-DE", "en-gb"]).resolvedOptions().locale,
    "en-GB",
    "fallback list picks English locale",
  );

  let sup: string[] = [];
  try {
    sup = RelativeTimeFormat.supportedLocalesOf([
      "de-DE",
      "en-us",
      "EN-US",
      "fr-FR",
      "en-gb",
    ]);
  } catch (e) {
    panic("unexpected RangeError: " + e.message);
  }
  sameList(sup, ["en-US", "en-GB"], "RTF supportedLocalesOf filters English only");

  let caughtFrench = false;
  try {
    const _bad = new RelativeTimeFormat("fr-FR");
  } catch (e) {
    caughtFrench = e instanceof RangeError;
  }
  assert(caughtFrench, "non-English locale fr-FR throws RangeError");

  let caughtListNonEn = false;
  try {
    const _bad = new RelativeTimeFormat(["de-DE", "ja"]);
  } catch (e) {
    caughtListNonEn = e instanceof RangeError;
  }
  assert(caughtListNonEn, "non-English locale list throws RangeError");

  let caughtUnit = false;
  try {
    const _s = makeRTF("en").format(1, "century");
  } catch (e) {
    caughtUnit = e instanceof RangeError;
  }
  assert(caughtUnit, "invalid unit throws RangeError");

  let caughtNaN = false;
  try {
    const _s = makeRTF("en").format(Number.NaN, "day");
  } catch (e) {
    caughtNaN = e instanceof RangeError;
  }
  assert(caughtNaN, "NaN throws RangeError");

  let caughtInf = false;
  try {
    const _s = makeRTF("en").format(Number.POSITIVE_INFINITY, "day");
  } catch (e) {
    caughtInf = e instanceof RangeError;
  }
  assert(caughtInf, "+Infinity throws RangeError");

  let caughtNegInf = false;
  try {
    const _s = makeRTF("en").format(Number.NEGATIVE_INFINITY, "day");
  } catch (e) {
    caughtNegInf = e instanceof RangeError;
  }
  assert(caughtNegInf, "-Infinity throws RangeError");

  let caughtStyle = false;
  try {
    const _bad = new RelativeTimeFormat("en", { style: "wide" });
  } catch (e) {
    caughtStyle = e instanceof RangeError;
  }
  assert(caughtStyle, "invalid style throws RangeError");

  let caughtNumeric = false;
  try {
    const _bad = new RelativeTimeFormat("en", { numeric: "never" });
  } catch (e) {
    caughtNumeric = e instanceof RangeError;
  }
  assert(caughtNumeric, "invalid numeric throws RangeError");

  let caughtMatcher = false;
  try {
    const _bad = new RelativeTimeFormat("en", { localeMatcher: "fuzzy" });
  } catch (e) {
    caughtMatcher = e instanceof RangeError;
  }
  assert(caughtMatcher, "invalid localeMatcher throws RangeError");

  let caughtBadTag = false;
  try {
    const _bad = new RelativeTimeFormat("123-bad");
  } catch (e) {
    caughtBadTag = e instanceof RangeError;
  }
  assert(caughtBadTag, "invalid language tag throws RangeError");
});

test("ListFormat conjunction, disjunction, unit across all styles and sizes", () => {
  const empty: string[] = [];
  const one = ["a"];
  const two = ["a", "b"];
  const three = ["a", "b", "c"];
  const four = ["a", "b", "c", "d"];

  const conjLong = makeLF("en");
  sameStr(conjLong.format(empty), "", "conj long 0");
  sameStr(conjLong.format(one), "a", "conj long 1");
  sameStr(conjLong.format(two), "a and b", "conj long 2");
  sameStr(conjLong.format(three), "a, b, and c", "conj long 3");
  sameStr(conjLong.format(four), "a, b, c, and d", "conj long 4");

  const conjShort = makeLF("en-US", { type: "conjunction", style: "short" });
  sameStr(conjShort.format(two), "a & b", "conj short 2");
  sameStr(conjShort.format(three), "a, b, & c", "conj short 3");
  sameStr(conjShort.format(four), "a, b, c, & d", "conj short 4");

  const conjNarrow = makeLF("en", { type: "conjunction", style: "narrow" });
  sameStr(conjNarrow.format(two), "a, b", "conj narrow 2");
  sameStr(conjNarrow.format(three), "a, b, c", "conj narrow 3");
  sameStr(conjNarrow.format(four), "a, b, c, d", "conj narrow 4");

  const disjLong = makeLF("en", { type: "disjunction", style: "long" });
  sameStr(disjLong.format(empty), "", "disj long 0");
  sameStr(disjLong.format(one), "a", "disj long 1");
  sameStr(disjLong.format(two), "a or b", "disj long 2");
  sameStr(disjLong.format(three), "a, b, or c", "disj long 3");
  sameStr(disjLong.format(four), "a, b, c, or d", "disj long 4");

  const disjShort = makeLF("en", { type: "disjunction", style: "short" });
  sameStr(disjShort.format(two), "a or b", "disj short 2");
  sameStr(disjShort.format(three), "a, b, or c", "disj short 3");

  const disjNarrow = makeLF("en", { type: "disjunction", style: "narrow" });
  sameStr(disjNarrow.format(two), "a or b", "disj narrow 2");
  sameStr(disjNarrow.format(three), "a, b, or c", "disj narrow 3");

  const unitLong = makeLF("en", { type: "unit", style: "long" });
  sameStr(unitLong.format(two), "a, b", "unit long 2");
  sameStr(unitLong.format(three), "a, b, c", "unit long 3");

  const unitShort = makeLF("en", { type: "unit", style: "short" });
  sameStr(unitShort.format(two), "a, b", "unit short 2");
  sameStr(unitShort.format(three), "a, b, c", "unit short 3");

  const unitNarrow = makeLF("en", { type: "unit", style: "narrow" });
  sameStr(unitNarrow.format(two), "a b", "unit narrow 2");
  sameStr(unitNarrow.format(three), "a b c", "unit narrow 3");
  sameStr(unitNarrow.format(four), "a b c d", "unit narrow 4");
});

test("ListFormat formatToParts(), resolvedOptions(), supportedLocalesOf(), and validation", () => {
  const lf = makeLF("en", { type: "conjunction", style: "long" });
  const emptyPartsList: string[] = [];
  assert(lf.formatToParts(emptyPartsList).length === 0, "empty formatToParts");

  const oneParts: ListFormatPart[] = lf.formatToParts(["only"]);
  assert(oneParts.length === 1, "1 item formatToParts length");
  sameStr(oneParts[0]!.type, "element", "1 item type");
  sameStr(oneParts[0]!.value, "only", "1 item value");

  const twoParts = lf.formatToParts(["a", "b"]);
  assert(twoParts.length === 3, "2 items formatToParts length");
  sameStr(twoParts[0]!.type, "element", "2 items p0 type");
  sameStr(twoParts[0]!.value, "a", "2 items p0 val");
  sameStr(twoParts[1]!.type, "literal", "2 items p1 type");
  sameStr(twoParts[1]!.value, " and ", "2 items p1 val");
  sameStr(twoParts[2]!.type, "element", "2 items p2 type");
  sameStr(twoParts[2]!.value, "b", "2 items p2 val");

  const threeParts = lf.formatToParts(["a", "b", "c"]);
  assert(threeParts.length === 5, "3 items formatToParts length");
  sameStr(threeParts[0]!.value, "a", "3 items p0");
  sameStr(threeParts[1]!.type, "literal", "3 items p1 type");
  sameStr(threeParts[1]!.value, ", ", "3 items p1 val");
  sameStr(threeParts[2]!.value, "b", "3 items p2");
  sameStr(threeParts[3]!.type, "literal", "3 items p3 type");
  sameStr(threeParts[3]!.value, ", and ", "3 items p3 val");
  sameStr(threeParts[4]!.value, "c", "3 items p4");

  const opts: ResolvedListFormatOptions = makeLF().resolvedOptions();
  sameStr(opts.locale, "en", "default LF locale");
  sameStr(opts.type, "conjunction", "default LF type");
  sameStr(opts.style, "long", "default LF style");

  const customOpts = makeLF("en-au", {
    type: "disjunction",
    style: "short",
  }).resolvedOptions();
  sameStr(customOpts.locale, "en-AU", "canonicalized en-AU");
  sameStr(customOpts.type, "disjunction", "disjunction type");
  sameStr(customOpts.style, "short", "short style");

  let sup: string[] = [];
  try {
    sup = ListFormat.supportedLocalesOf(["es-ES", "en-us", "EN-US", "en-CA"]);
  } catch (e) {
    panic("unexpected RangeError: " + e.message);
  }
  sameList(sup, ["en-US", "en-CA"], "LF supportedLocalesOf");

  let caughtNonEn = false;
  try {
    const _bad = new ListFormat("de-DE");
  } catch (e) {
    caughtNonEn = e instanceof RangeError;
  }
  assert(caughtNonEn, "ListFormat refuses non-English locale");

  let caughtType = false;
  try {
    const _bad = new ListFormat("en", { type: "invalid" });
  } catch (e) {
    caughtType = e instanceof RangeError;
  }
  assert(caughtType, "ListFormat invalid type throws RangeError");

  let caughtStyle = false;
  try {
    const _bad = new ListFormat("en", { style: "wide" });
  } catch (e) {
    caughtStyle = e instanceof RangeError;
  }
  assert(caughtStyle, "ListFormat invalid style throws RangeError");

  let caughtMatcher = false;
  try {
    const _bad = new ListFormat("en", { localeMatcher: "exact" });
  } catch (e) {
    caughtMatcher = e instanceof RangeError;
  }
  assert(caughtMatcher, "ListFormat invalid localeMatcher throws RangeError");

  let caughtSupMatcher = false;
  try {
    const _bad = ListFormat.supportedLocalesOf("en", { localeMatcher: "bad" });
  } catch (e) {
    caughtSupMatcher = e instanceof RangeError;
  }
  assert(caughtSupMatcher, "ListFormat supportedLocalesOf invalid matcher throws RangeError");
});
`,
    );
  } finally {
    removed(dir);
  }
});

test("global Intl.RelativeTimeFormat and Intl.ListFormat namespace wrapper compiles and runs", () => {
  const dir = scratch("fish-intl-global-rtf-list-");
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

test("Intl.RelativeTimeFormat and Intl.ListFormat work through namespace Intl", () => {
  try {
    const rtf = new Intl.RelativeTimeFormat("en-US", { numeric: "auto" });
    assert(rtf.format(-3, "day") === "3 days ago", "3 days ago");
    assert(rtf.format(2, "hour") === "in 2 hours", "in 2 hours");
    assert(rtf.format(-1, "day") === "yesterday", "yesterday");
    const rtfOpts: Intl.ResolvedRelativeTimeFormatOptions = rtf.resolvedOptions();
    assert(rtfOpts.locale === "en-US", "rtf locale");
    assert(rtfOpts.numeric === "auto", "rtf numeric");

    const lf = new Intl.ListFormat("en", { type: "conjunction", style: "long" });
    assert(lf.format(["a", "b", "c"]) === "a, b, and c", "a, b, and c");
    const lfOpts: Intl.ResolvedListFormatOptions = lf.resolvedOptions();
    assert(lfOpts.locale === "en", "lf locale");
    assert(lfOpts.type === "conjunction", "lf type");

    const sup = Intl.ListFormat.supportedLocalesOf(["fr", "en-us", "en-GB"]);
    assert(sup.join(",") === "en-US,en-GB", "supportedLocalesOf");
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
