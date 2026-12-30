// Unit tests for Intl.Segmenter / std:intl's Segmenter by grapheme cluster,
// covering ASCII, empty strings, CRLF, combining marks, Hangul, Regional Indicator
// flag pairs, Emoji ZWJ sequences, Indic conjuncts, containing(), resolvedOptions(),
// supportedLocalesOf(), and refusal of word/sentence/unknown granularities.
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
    `[package]\nname = "intl-segmenter-test"\nversion = "0.1.0"\n`,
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

test("Segmenter grapheme clustering, indices, containing(), resolvedOptions(), and validation", () => {
  const dir = scratch("fish-intl-segmenter-");
  try {
    writeIntlModule(dir);
    runSuite(
      dir,
      "suite.fsh",
      `import {
  Segmenter,
  Segments,
  type SegmentData,
  type SegmenterOptions,
  type ResolvedSegmenterOptions,
} from "./intl_mod.fsh";

function sameStr(got: string, want: string, label: string): void {
  assert(got === want, label + ": got " + got + ", want " + want);
}

function makeSeg(
  locales?: string | string[],
  options?: SegmenterOptions,
): Segmenter {
  try {
    return new Segmenter(locales, options);
  } catch (e) {
    panic("unexpected RangeError: " + e.message);
  }
}

function collect(seg: Ref<Segmenter>, input: string): SegmentData[] {
  let out: SegmentData[] = [];
  for (const item of seg.segment(input)) out.push(item);
  return out;
}

test("ASCII and empty string segmentation", () => {
  const seg = makeSeg("en", { granularity: "grapheme" });

  const empty = collect(seg, "");
  assert(empty.length === 0, "empty string yields 0 segments");

  const ascii = collect(seg, "hello");
  assert(ascii.length === 5, "hello yields 5 segments");
  const expected = ["h", "e", "l", "l", "o"];
  for (let i: usize = 0; i < ascii.length; i++) {
    sameStr(ascii[i]!.segment, expected[i]!, "ascii segment");
    assert(ascii[i]!.index === (i as i64), "ascii index");
    sameStr(ascii[i]!.input, "hello", "ascii input");
  }
});

test("CRLF stays one grapheme while standalone CR and LF split", () => {
  const seg = makeSeg();
  const input = "a\\r\\nb\\nc\\rd";
  const items = collect(seg, input);
  assert(items.length === 7, "CRLF test segment count");
  sameStr(items[0]!.segment, "a", "seg 0");
  assert(items[0]!.index === 0, "idx 0");
  sameStr(items[1]!.segment, "\\r\\n", "seg 1 is CRLF");
  assert(items[1]!.index === 1, "idx 1");
  sameStr(items[2]!.segment, "b", "seg 2");
  assert(items[2]!.index === 3, "idx 2");
  sameStr(items[3]!.segment, "\\n", "seg 3");
  assert(items[3]!.index === 4, "idx 3");
  sameStr(items[4]!.segment, "c", "seg 4");
  assert(items[4]!.index === 5, "idx 4");
  sameStr(items[5]!.segment, "\\r", "seg 5");
  assert(items[5]!.index === 6, "idx 5");
  sameStr(items[6]!.segment, "d", "seg 6");
  assert(items[6]!.index === 7, "idx 6");
  for (const item of items) sameStr(item.input, input, "CRLF input preserved");
});

test("combining marks, Hangul Jamo, and Indic conjuncts", () => {
  const seg = makeSeg("en");

  const combining = "e\\u{301}x";
  const combItems = collect(seg, combining);
  assert(combItems.length === 2, "e+acute+x yields 2 graphemes");
  sameStr(combItems[0]!.segment, "e\\u{301}", "combining seg 0");
  assert(combItems[0]!.index === 0, "combining idx 0");
  sameStr(combItems[0]!.input, combining, "combining input 0");
  sameStr(combItems[1]!.segment, "x", "combining seg 1");
  assert(combItems[1]!.index === 2, "combining idx 1");
  sameStr(combItems[1]!.input, combining, "combining input 1");

  const hangul = "\\u{1100}\\u{1161}\\u{11A8}!";
  const hangulItems = collect(seg, hangul);
  assert(hangulItems.length === 2, "Hangul LVT + ! yields 2 graphemes");
  sameStr(hangulItems[0]!.segment, "\\u{1100}\\u{1161}\\u{11A8}", "hangul seg 0");
  assert(hangulItems[0]!.index === 0, "hangul idx 0");
  sameStr(hangulItems[1]!.segment, "!", "hangul seg 1");
  assert(hangulItems[1]!.index === 3, "hangul idx 1");

  const conjunct = "\\u{915}\\u{94D}\\u{937}\\u{93F}";
  const conjItems = collect(seg, conjunct);
  assert(conjItems.length === 1, "Indic conjunct yields 1 grapheme");
  sameStr(conjItems[0]!.segment, conjunct, "conjunct seg 0");
  assert(conjItems[0]!.index === 0, "conjunct idx 0");
});

test("Regional Indicator flag pairs and Emoji ZWJ sequences", () => {
  const seg = makeSeg();

  const flags = "🇺🇸🇺🇸";
  const flagItems = collect(seg, flags);
  assert(flagItems.length === 2, "two US flags yield 2 graphemes");
  sameStr(flagItems[0]!.segment, "🇺🇸", "flag 0");
  assert(flagItems[0]!.index === 0, "flag 0 index");
  sameStr(flagItems[0]!.input, flags, "flag 0 input");
  sameStr(flagItems[1]!.segment, "🇺🇸", "flag 1");
  assert(flagItems[1]!.index === 4, "flag 1 index (4 UTF-16 code units)");
  sameStr(flagItems[1]!.input, flags, "flag 1 input");

  const surrounded = "a🇺🇸b";
  const surrItems = collect(seg, surrounded);
  assert(surrItems.length === 3, "a + flag + b yields 3 graphemes");
  sameStr(surrItems[0]!.segment, "a", "surr 0");
  assert(surrItems[0]!.index === 0, "surr 0 idx");
  sameStr(surrItems[1]!.segment, "🇺🇸", "surr 1");
  assert(surrItems[1]!.index === 1, "surr 1 idx");
  sameStr(surrItems[2]!.segment, "b", "surr 2");
  assert(surrItems[2]!.index === 5, "surr 2 idx");

  const family = "👨‍👩‍👧‍👦";
  const famItems = collect(seg, family);
  assert(famItems.length === 1, "family ZWJ emoji yields 1 grapheme");
  sameStr(famItems[0]!.segment, family, "family seg");
  assert(famItems[0]!.index === 0, "family idx");
  sameStr(famItems[0]!.input, family, "family input");

  const familyNext = "👨‍👩‍👧‍👦!";
  const famNextItems = collect(seg, familyNext);
  assert(famNextItems.length === 2, "family + ! yields 2 graphemes");
  assert(famNextItems[0]!.index === 0, "familyNext idx 0");
  sameStr(famNextItems[1]!.segment, "!", "familyNext seg 1");
  assert(famNextItems[1]!.index === 11, "familyNext idx 1 is 11 UTF-16 code units");

  const skinTone = "\\u{1F44D}\\u{1F3FD}x";
  const skinItems = collect(seg, skinTone);
  assert(skinItems.length === 2, "skin tone emoji + x yields 2 graphemes");
  assert(skinItems[0]!.index === 0, "skin idx 0");
  assert(skinItems[1]!.index === 4, "skin idx 1");
});

test("Segments iterable reuse, Array.from, spread, and containing()", () => {
  const seg = makeSeg();
  const input = "e\\u{301}🇺🇸x";
  const segments: Segments = seg.segment(input);

  // Iterating twice over the same Segments instance yields identical results.
  let firstPass: string[] = [];
  for (const s of segments) firstPass.push(s.segment);
  let secondPass: string[] = [];
  for (const s of segments) secondPass.push(s.segment);
  sameStr(firstPass.join("|"), secondPass.join("|"), "reusable Segments");

  const fromArr = Array.from(seg.segment(input));
  assert(fromArr.length === 3, "Array.from yields 3 segments");
  sameStr(fromArr[1]!.segment, "🇺🇸", "Array.from segment 1");
  assert(fromArr[1]!.index === 2, "Array.from index 1");

  const spreadArr = [...seg.segment(input)];
  assert(spreadArr.length === 3, "spread yields 3 segments");
  sameStr(spreadArr[2]!.segment, "x", "spread segment 2");
  assert(spreadArr[2]!.index === 6, "spread index 2");

  const atDefault = segments.containing();
  assert(atDefault !== undefined, "containing() defaults to 0");
  sameStr(atDefault!.segment, "e\\u{301}", "containing() seg");
  assert(atDefault!.index === 0, "containing() idx");

  const atCombining = segments.containing(1);
  assert(atCombining !== undefined, "containing(1) inside combining cluster");
  sameStr(atCombining!.segment, "e\\u{301}", "containing(1) seg");
  assert(atCombining!.index === 0, "containing(1) idx");

  const atFlagMid = segments.containing(4);
  assert(atFlagMid !== undefined, "containing(4) inside flag");
  sameStr(atFlagMid!.segment, "🇺🇸", "containing(4) seg");
  assert(atFlagMid!.index === 2, "containing(4) idx");
  sameStr(atFlagMid!.input, input, "containing(4) input");

  const atEnd = segments.containing(6);
  assert(atEnd !== undefined, "containing(6) is x");
  sameStr(atEnd!.segment, "x", "containing(6) seg");
  assert(atEnd!.index === 6, "containing(6) idx");

  assert(segments.containing(-1) === undefined, "containing(-1) is undefined");
  assert(segments.containing(7) === undefined, "containing(len) is undefined");
  assert(seg.segment("").containing(0) === undefined, "empty containing(0) is undefined");
});

test("resolvedOptions(), defaults, and supportedLocalesOf()", () => {
  const defOpts: ResolvedSegmenterOptions = makeSeg().resolvedOptions();
  sameStr(defOpts.locale, "en", "default locale");
  sameStr(defOpts.granularity, "grapheme", "default granularity");

  const jaOpts = makeSeg("ja-jp").resolvedOptions();
  sameStr(jaOpts.locale, "ja-JP", "canonicalized locale");
  sameStr(jaOpts.granularity, "grapheme", "grapheme granularity");

  const extOpts = makeSeg("en-US-u-ca-gregory").resolvedOptions();
  sameStr(extOpts.locale, "en-US", "extensions stripped");

  const listOpts = makeSeg(["fr-FR", "de-DE"]).resolvedOptions();
  sameStr(listOpts.locale, "fr-FR", "first locale in list");

  let sup: string[] = [];
  try {
    sup = Segmenter.supportedLocalesOf(["en-us", "EN-US", "ja-jp"]);
  } catch (e) {
    panic("unexpected RangeError: " + e.message);
  }
  sameStr(sup.join(","), "en-US,ja-JP", "supportedLocalesOf deduplicates");
});

test("refuses word, sentence, unknown granularity, and invalid options", () => {
  let caughtWord = false;
  let wordMsg = "";
  try {
    const _bad = new Segmenter("en", { granularity: "word" });
  } catch (e) {
    caughtWord = e instanceof RangeError;
    wordMsg = e.message;
  }
  assert(caughtWord, "granularity word throws RangeError");
  assert(wordMsg.includes("word"), "word error mentions word");

  let caughtSentence = false;
  let sentenceMsg = "";
  try {
    const _bad = new Segmenter("en", { granularity: "sentence" });
  } catch (e) {
    caughtSentence = e instanceof RangeError;
    sentenceMsg = e.message;
  }
  assert(caughtSentence, "granularity sentence throws RangeError");
  assert(sentenceMsg.includes("sentence"), "sentence error mentions sentence");

  let caughtUnknown = false;
  try {
    const _bad = new Segmenter("en", { granularity: "line" });
  } catch (e) {
    caughtUnknown = e instanceof RangeError;
  }
  assert(caughtUnknown, "unknown granularity throws RangeError");

  let caughtMatcher = false;
  try {
    const _bad = new Segmenter("en", { localeMatcher: "fuzzy" });
  } catch (e) {
    caughtMatcher = e instanceof RangeError;
  }
  assert(caughtMatcher, "invalid localeMatcher throws RangeError");

  let caughtLocale = false;
  try {
    const _bad = new Segmenter("123-bad");
  } catch (e) {
    caughtLocale = e instanceof RangeError;
  }
  assert(caughtLocale, "invalid locale throws RangeError");

  let caughtSupLocale = false;
  try {
    const _bad = Segmenter.supportedLocalesOf("");
  } catch (e) {
    caughtSupLocale = e instanceof RangeError;
  }
  assert(caughtSupLocale, "supportedLocalesOf invalid tag throws RangeError");
});
`,
    );
  } finally {
    removed(dir);
  }
});

test("global Intl.Segmenter namespace wrapper compiles and runs identically", () => {
  const dir = scratch("fish-intl-global-segmenter-");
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

test("Intl.Segmenter works through namespace Intl", () => {
  try {
    const seg = new Intl.Segmenter("en-US", { granularity: "grapheme" });
    const opts: Intl.ResolvedSegmenterOptions = seg.resolvedOptions();
    assert(opts.locale === "en-US", "locale");
    assert(opts.granularity === "grapheme", "granularity");

    let parts: string[] = [];
    let indices: i64[] = [];
    for (const s of seg.segment("e\\u{301}👨‍👩‍👧‍👦🇺🇸")) {
      parts.push(s.segment);
      indices.push(s.index);
    }
    assert(parts.length === 3, "3 graphemes");
    assert(parts[0]! === "e\\u{301}", "part 0");
    assert(indices[0]! === 0, "idx 0");
    assert(parts[1]! === "👨‍👩‍👧‍👦", "part 1");
    assert(indices[1]! === 2, "idx 1");
    assert(parts[2]! === "🇺🇸", "part 2");
    assert(indices[2]! === 13, "idx 2");

    const sup = Intl.Segmenter.supportedLocalesOf(["en-us", "fr-fr"]);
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
