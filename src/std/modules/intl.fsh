// Internationalization helpers, imported as std:intl and exposed on the global Intl namespace:
// Intl.PluralRules (CLDR cardinal and ordinal categories, generated into plurals.fsh by
// scripts/plurals.fsh), Intl.Segmenter (grapheme cluster segmentation over Unicode UAX #29
// tables), Intl.RelativeTimeFormat (English), Intl.ListFormat (English), and Intl.Collator
// (Unicode root ordering over NFD and case folding without per-locale CLDR tailoring).

export type PluralCategory = "zero" | "one" | "two" | "few" | "many" | "other";

export type PluralRuleType = "cardinal" | "ordinal";

export type SegmenterGranularity = "grapheme" | "word" | "sentence";

export type SegmenterOptions = {
  localeMatcher?: string;
  granularity?: string;
};

export type ResolvedSegmenterOptions = {
  locale: string;
  granularity: SegmenterGranularity;
};

export type SegmentData = {
  segment: string;
  index: i64;
  input: string;
};

export type RelativeTimeFormatStyle = "long" | "short" | "narrow";

export type RelativeTimeFormatNumeric = "always" | "auto";

export type RelativeTimeFormatUnit =
  | "year"
  | "years"
  | "quarter"
  | "quarters"
  | "month"
  | "months"
  | "week"
  | "weeks"
  | "day"
  | "days"
  | "hour"
  | "hours"
  | "minute"
  | "minutes"
  | "second"
  | "seconds";

export type RelativeTimeFormatOptions = {
  localeMatcher?: string;
  numeric?: string;
  style?: string;
};

export type ResolvedRelativeTimeFormatOptions = {
  locale: string;
  style: RelativeTimeFormatStyle;
  numeric: RelativeTimeFormatNumeric;
  numberingSystem: string;
};

export type RelativeTimeFormatPart = {
  type: string;
  value: string;
  unit?: string;
};

export type ListFormatType = "conjunction" | "disjunction" | "unit";

export type ListFormatStyle = "long" | "short" | "narrow";

export type ListFormatOptions = {
  localeMatcher?: string;
  type?: string;
  style?: string;
};

export type ResolvedListFormatOptions = {
  locale: string;
  type: ListFormatType;
  style: ListFormatStyle;
};

export type ListFormatPart = {
  type: "element" | "literal";
  value: string;
};

export type CollatorUsage = "sort" | "search";

export type CollatorSensitivity = "base" | "accent" | "case" | "variant";

export type CollatorCaseFirst = "upper" | "lower" | "false";

export type CollatorOptions = {
  usage?: string;
  localeMatcher?: string;
  numeric?: boolean;
  caseFirst?: string;
  sensitivity?: string;
  ignorePunctuation?: boolean;
};

export type ResolvedCollatorOptions = {
  locale: string;
  usage: CollatorUsage;
  sensitivity: CollatorSensitivity;
  ignorePunctuation: boolean;
  collation: string;
  numeric: boolean;
  caseFirst: CollatorCaseFirst;
};

export type PluralRulesOptions = {
  localeMatcher?: string;
  type?: string;
  minimumIntegerDigits?: i64;
  minimumFractionDigits?: i64;
  maximumFractionDigits?: i64;
  minimumSignificantDigits?: i64;
  maximumSignificantDigits?: i64;
};

export type ResolvedPluralRulesOptions = {
  locale: string;
  type: PluralRuleType;
  minimumIntegerDigits: i64;
  minimumFractionDigits?: i64;
  maximumFractionDigits?: i64;
  minimumSignificantDigits?: i64;
  maximumSignificantDigits?: i64;
  pluralCategories: PluralCategory[];
};

// CLDR's operands of a decimal number: its absolute value n, integer digits i, visible fraction
// digit count v and those digits f, the same with trailing zeros dropped (w and t), and the
// compact exponent e, always 0 here.
type PluralOperands = {
  n: f64;
  i: i64;
  v: i64;
  w: i64;
  f: i64;
  t: i64;
  e: i64;
};

// The cardinal category of n in a locale, such as "one" for 1 in "en" and "few" for 3 in "ru".
// n is read as written: the shortest decimal for a number, or a string such as "1.50" whose
// trailing zeros count as visible fraction digits. A locale falls back by subtags (`pt-BR` to
// `pt`), and one CLDR doesn't name, or text that isn't a number, gives "other".
export function pluralCategory(
  locale: string,
  n: i64 | f64 | string,
): PluralCategory {
  const o = operandsOf(n);
  if (o === null) return "other";
  let tag = locale.replaceAll("_", "-").toLowerCase();
  while (true) {
    const found = cardinalRule(tag, o);
    if (found !== undefined) return found;
    const cut = tag.lastIndexOf("-");
    if (cut < 0) return "other";
    tag = tag.slice(0, cut);
  }
}

// The ordinal category of n in a locale, such as "two" for 22 in "en" (22nd), as pluralCategory
// reads n and the locale.
export function ordinalCategory(
  locale: string,
  n: i64 | f64 | string,
): PluralCategory {
  const o = operandsOf(n);
  if (o === null) return "other";
  let tag = locale.replaceAll("_", "-").toLowerCase();
  while (true) {
    const found = ordinalRule(tag, o);
    if (found !== undefined) return found;
    const cut = tag.lastIndexOf("-");
    if (cut < 0) return "other";
    tag = tag.slice(0, cut);
  }
}

export class PluralRules {
  #locale: string;
  #ruleTag: string;
  #type: PluralRuleType;
  #minInt: i64;
  #useSig: boolean;
  #minFrac: i64;
  #maxFrac: i64;
  #minSig: i64;
  #maxSig: i64;

  // std isn't lowered as a program is, so its constructor takes no default parameter values.
  constructor(
    locales?: string | string[],
    written?: PluralRulesOptions,
  ) throws RangeError {
    const options: PluralRulesOptions = written ?? {};
    const matcher = options.localeMatcher ?? "best fit";
    if (matcher !== "lookup" && matcher !== "best fit")
      throw new RangeError(
        `Intl.PluralRules's localeMatcher must be "lookup" or "best fit", not "${matcher}"`,
      );
    const rawType = options.type ?? "cardinal";
    let kind: PluralRuleType = "cardinal";
    if (rawType === "ordinal") kind = "ordinal";
    else if (rawType !== "cardinal")
      throw new RangeError(
        `Intl.PluralRules's type must be "cardinal" or "ordinal", not "${rawType}"`,
      );
    checkPluralDigitRange(
      "minimumIntegerDigits",
      options.minimumIntegerDigits,
      1,
      21,
    );
    checkPluralDigitRange(
      "minimumFractionDigits",
      options.minimumFractionDigits,
      0,
      100,
    );
    checkPluralDigitRange(
      "maximumFractionDigits",
      options.maximumFractionDigits,
      0,
      100,
    );
    checkPluralDigitRange(
      "minimumSignificantDigits",
      options.minimumSignificantDigits,
      1,
      21,
    );
    checkPluralDigitRange(
      "maximumSignificantDigits",
      options.maximumSignificantDigits,
      1,
      21,
    );
    const givenMinFrac = options.minimumFractionDigits;
    const givenMaxFrac = options.maximumFractionDigits;
    const givenMinSig = options.minimumSignificantDigits;
    const givenMaxSig = options.maximumSignificantDigits;
    if (
      givenMinFrac !== undefined &&
      givenMaxFrac !== undefined &&
      givenMinFrac! > givenMaxFrac!
    )
      throw new RangeError(
        `Intl.PluralRules's minimumFractionDigits ${givenMinFrac!} is more than its maximumFractionDigits ${givenMaxFrac!}`,
      );
    const useSig = givenMinSig !== undefined || givenMaxSig !== undefined;
    let minFrac: i64 = 0;
    let maxFrac: i64 = 3;
    let minSig: i64 = 1;
    let maxSig: i64 = 21;
    if (useSig) {
      minSig = givenMinSig ?? 1;
      maxSig = givenMaxSig ?? 21;
      if (minSig > maxSig)
        throw new RangeError(
          `Intl.PluralRules's minimumSignificantDigits ${minSig} is more than its maximumSignificantDigits ${maxSig}`,
        );
    } else if (givenMinFrac !== undefined && givenMaxFrac !== undefined) {
      minFrac = givenMinFrac!;
      maxFrac = givenMaxFrac!;
    } else if (givenMinFrac !== undefined) {
      minFrac = givenMinFrac!;
      if (maxFrac < minFrac) maxFrac = minFrac;
    } else if (givenMaxFrac !== undefined) {
      maxFrac = givenMaxFrac!;
      if (minFrac > maxFrac) minFrac = maxFrac;
    }
    const requested = canonicalizeIntlLocales(locales);
    let resolved = "en";
    for (const tag of requested) {
      const base = stripLocaleExtensions(tag);
      if (isSupportedPluralLocale(base)) {
        resolved = base;
        break;
      }
    }
    this.#locale = resolved.clone();
    this.#ruleTag =
      findPluralRuleTag(resolved, kind === "ordinal") ?? "";
    this.#type = kind;
    this.#minInt = options.minimumIntegerDigits ?? 1;
    this.#useSig = useSig;
    this.#minFrac = minFrac;
    this.#maxFrac = maxFrac;
    this.#minSig = minSig;
    this.#maxSig = maxSig;
  }

  select(n: f64): PluralCategory {
    if (Number.isNaN(n) || !Number.isFinite(n)) return "other";
    const x = n === 0 ? 0.0 : Math.abs(n);
    const formatted = this.#useSig
      ? formatPluralSignificant(x, this.#minSig, this.#maxSig)
      : formatPluralFraction(x, this.#minInt, this.#minFrac, this.#maxFrac);
    const o = operandsOf(formatted);
    if (o === null) return "other";
    if (this.#ruleTag === "") return "other";
    if (this.#type === "ordinal")
      return ordinalRule(this.#ruleTag, o) ?? "other";
    return cardinalRule(this.#ruleTag, o) ?? "other";
  }

  resolvedOptions(): ResolvedPluralRulesOptions {
    const kind: PluralRuleType =
      this.#type === "ordinal" ? "ordinal" : "cardinal";
    const cats: PluralCategory[] =
      this.#ruleTag === ""
        ? ["other"]
        : kind === "ordinal"
          ? ordinalCategories(this.#ruleTag)
          : cardinalCategories(this.#ruleTag);
    if (this.#useSig) {
      return {
        locale: this.#locale.clone(),
        type: kind,
        minimumIntegerDigits: this.#minInt,
        minimumSignificantDigits: this.#minSig,
        maximumSignificantDigits: this.#maxSig,
        pluralCategories: cats,
      };
    }
    return {
      locale: this.#locale.clone(),
      type: kind,
      minimumIntegerDigits: this.#minInt,
      minimumFractionDigits: this.#minFrac,
      maximumFractionDigits: this.#maxFrac,
      pluralCategories: cats,
    };
  }

  static supportedLocalesOf(
    locales: string | string[],
    options?: PluralRulesOptions,
  ): string[] throws RangeError {
    if (options !== undefined && options!.localeMatcher !== undefined) {
      const matcher = options!.localeMatcher!;
      if (matcher !== "lookup" && matcher !== "best fit")
        throw new RangeError(
          `Intl.PluralRules's localeMatcher must be "lookup" or "best fit", not "${matcher}"`,
        );
    }
    const requested = canonicalizeIntlLocales(locales);
    let out: string[] = [];
    for (const tag of requested) {
      const base = stripLocaleExtensions(tag);
      if (isSupportedPluralLocale(base) && !out.includes(tag)) out.push(tag);
    }
    return out;
  }
}

export class Segments {
  #input: string;
  #segments: string[];
  #indices: i64[];

  constructor(input: string) {
    const clusters = input.graphemes();
    let indices: i64[] = [];
    let offset: i64 = 0;
    for (let i: usize = 0; i < clusters.length; i++) {
      indices.push(offset);
      offset += clusters[i]!.length as i64;
    }
    this.#input = input.clone();
    this.#segments = clusters;
    this.#indices = indices;
  }

  [Symbol.iterator](): Generator<SegmentData> {
    let segs: string[] = [];
    for (let i: usize = 0; i < this.#segments.length; i++)
      segs.push(this.#segments[i]!.clone());
    let idxs: i64[] = [];
    for (let i: usize = 0; i < this.#indices.length; i++)
      idxs.push(this.#indices[i]!);
    return yieldSegments(this.#input.clone(), segs, idxs);
  }

  containing(index?: i64): SegmentData | undefined {
    const raw = index ?? 0;
    const len = this.#input.length as i64;
    if (raw < 0 || raw >= len) return undefined;
    let lo: i64 = 0;
    let hi: i64 = (this.#indices.length as i64) - 1;
    let found: i64 = 0;
    while (lo <= hi) {
      const mid = lo + ((hi - lo) >> 1);
      if (this.#indices[mid as usize]! <= raw) {
        found = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return {
      segment: this.#segments[found as usize]!.clone(),
      index: this.#indices[found as usize]!,
      input: this.#input.clone(),
    };
  }
}

export class Segmenter {
  #locale: string;
  #granularity: SegmenterGranularity;

  // std isn't lowered as a program is, so its constructor takes no default parameter values.
  constructor(
    locales?: string | string[],
    written?: SegmenterOptions,
  ) throws RangeError {
    const options: SegmenterOptions = written ?? {};
    const matcher = options.localeMatcher ?? "best fit";
    if (matcher !== "lookup" && matcher !== "best fit")
      throw new RangeError(
        `Intl.Segmenter's localeMatcher must be "lookup" or "best fit", not "${matcher}"`,
      );
    const rawGranularity = options.granularity ?? "grapheme";
    if (rawGranularity === "word" || rawGranularity === "sentence")
      throw new RangeError(
        `Intl.Segmenter granularity "${rawGranularity}" is not supported until word and sentence break tables are generated; only "grapheme" is supported`,
      );
    if (rawGranularity !== "grapheme")
      throw new RangeError(
        `Intl.Segmenter's granularity must be "grapheme", "word", or "sentence", not "${rawGranularity}"`,
      );
    const requested = canonicalizeIntlLocales(locales);
    let resolved = "en";
    if (requested.length > 0) {
      resolved = stripLocaleExtensions(requested[0]!);
    }
    this.#locale = resolved.clone();
    this.#granularity = "grapheme";
  }

  segment(input: string): Segments {
    return new Segments(input);
  }

  resolvedOptions(): ResolvedSegmenterOptions {
    return {
      locale: this.#locale.clone(),
      granularity: this.#granularity,
    };
  }

  static supportedLocalesOf(
    locales: string | string[],
    options?: SegmenterOptions,
  ): string[] throws RangeError {
    if (options !== undefined && options!.localeMatcher !== undefined) {
      const matcher = options!.localeMatcher!;
      if (matcher !== "lookup" && matcher !== "best fit")
        throw new RangeError(
          `Intl.Segmenter's localeMatcher must be "lookup" or "best fit", not "${matcher}"`,
        );
    }
    const requested = canonicalizeIntlLocales(locales);
    let out: string[] = [];
    for (const tag of requested) {
      if (!out.includes(tag)) out.push(tag);
    }
    return out;
  }
}

export class RelativeTimeFormat {
  #locale: string;
  #style: RelativeTimeFormatStyle;
  #numeric: RelativeTimeFormatNumeric;

  // std isn't lowered as a program is, so its constructor takes no default parameter values.
  constructor(
    locales?: string | string[],
    written?: RelativeTimeFormatOptions,
  ) throws RangeError {
    const options: RelativeTimeFormatOptions = written ?? {};
    const matcher = options.localeMatcher ?? "best fit";
    if (matcher !== "lookup" && matcher !== "best fit")
      throw new RangeError(
        `Intl.RelativeTimeFormat's localeMatcher must be "lookup" or "best fit", not "${matcher}"`,
      );
    const rawNumeric = options.numeric ?? "always";
    let numeric: RelativeTimeFormatNumeric = "always";
    if (rawNumeric === "auto") numeric = "auto";
    else if (rawNumeric !== "always")
      throw new RangeError(
        `Intl.RelativeTimeFormat's numeric must be "always" or "auto", not "${rawNumeric}"`,
      );
    const rawStyle = options.style ?? "long";
    let style: RelativeTimeFormatStyle = "long";
    if (rawStyle === "short") style = "short";
    else if (rawStyle === "narrow") style = "narrow";
    else if (rawStyle !== "long")
      throw new RangeError(
        `Intl.RelativeTimeFormat's style must be "long", "short", or "narrow", not "${rawStyle}"`,
      );
    this.#locale = resolveEnglishIntlLocale("RelativeTimeFormat", locales);
    this.#style = style;
    this.#numeric = numeric;
  }

  format(value: f64, unit: string): string throws RangeError {
    const parts = this.formatToParts(value, unit);
    let out = "";
    for (const part of parts) out += part.value;
    return out;
  }

  formatToParts(
    value: f64,
    unit: string,
  ): RelativeTimeFormatPart[] throws RangeError {
    if (Number.isNaN(value) || !Number.isFinite(value))
      throw new RangeError(
        `Value need to be finite number for Intl.RelativeTimeFormat`,
      );
    const singular = normalizeRelativeTimeUnit(unit);
    if (this.#numeric === "auto") {
      const autoWord = autoRelativeWord(singular, this.#style, value);
      if (autoWord !== undefined) {
        return [{ type: "literal", value: autoWord! }];
      }
    }
    const past = value < 0 || (value === 0 && 1 / value < 0);
    const absVal = value === 0 ? 0.0 : Math.abs(value);
    const formatted = formatPluralFraction(absVal, 1, 0, 3);
    const dot = formatted.indexOf(".");
    const whole = dot < 0 ? formatted : formatted.slice(0, dot);
    const fraction = dot < 0 ? "" : formatted.slice(dot + 1);
    const isOne = whole === "1" && fraction.length === 0;
    const label = relativeUnitLabel(singular, this.#style, isOne);
    const space = this.#style === "narrow" ? "" : " ";
    let parts: RelativeTimeFormatPart[] = [];
    if (!past) {
      parts.push({ type: "literal", value: "in " });
      appendRelativeNumberParts(parts, whole, fraction, singular);
      parts.push({ type: "literal", value: space + label });
    } else {
      appendRelativeNumberParts(parts, whole, fraction, singular);
      parts.push({ type: "literal", value: space + label + " ago" });
    }
    return parts;
  }

  resolvedOptions(): ResolvedRelativeTimeFormatOptions {
    return {
      locale: this.#locale.clone(),
      style: this.#style,
      numeric: this.#numeric,
      numberingSystem: "latn",
    };
  }

  static supportedLocalesOf(
    locales: string | string[],
    options?: RelativeTimeFormatOptions,
  ): string[] throws RangeError {
    return supportedEnglishIntlLocales(
      "RelativeTimeFormat",
      locales,
      options !== undefined ? options!.localeMatcher : undefined,
    );
  }
}

export class ListFormat {
  #locale: string;
  #type: ListFormatType;
  #style: ListFormatStyle;

  // std isn't lowered as a program is, so its constructor takes no default parameter values.
  constructor(
    locales?: string | string[],
    written?: ListFormatOptions,
  ) throws RangeError {
    const options: ListFormatOptions = written ?? {};
    const matcher = options.localeMatcher ?? "best fit";
    if (matcher !== "lookup" && matcher !== "best fit")
      throw new RangeError(
        `Intl.ListFormat's localeMatcher must be "lookup" or "best fit", not "${matcher}"`,
      );
    const rawType = options.type ?? "conjunction";
    let kind: ListFormatType = "conjunction";
    if (rawType === "disjunction") kind = "disjunction";
    else if (rawType === "unit") kind = "unit";
    else if (rawType !== "conjunction")
      throw new RangeError(
        `Intl.ListFormat's type must be "conjunction", "disjunction", or "unit", not "${rawType}"`,
      );
    const rawStyle = options.style ?? "long";
    let style: ListFormatStyle = "long";
    if (rawStyle === "short") style = "short";
    else if (rawStyle === "narrow") style = "narrow";
    else if (rawStyle !== "long")
      throw new RangeError(
        `Intl.ListFormat's style must be "long", "short", or "narrow", not "${rawStyle}"`,
      );
    this.#locale = resolveEnglishIntlLocale("ListFormat", locales);
    this.#type = kind;
    this.#style = style;
  }

  format(list: Ref<string[]>): string {
    const parts = this.formatToParts(list);
    let out = "";
    for (const part of parts) out += part.value;
    return out;
  }

  formatToParts(list: Ref<string[]>): ListFormatPart[] {
    const n = list.length;
    if (n === 0) return [];
    if (n === 1) return [{ type: "element", value: list[0]!.clone() }];
    if (n === 2) {
      return [
        { type: "element", value: list[0]!.clone() },
        { type: "literal", value: listPairSeparator(this.#type, this.#style) },
        { type: "element", value: list[1]!.clone() },
      ];
    }
    const midSep = listMiddleSeparator(this.#type, this.#style);
    const endSep = listEndSeparator(this.#type, this.#style);
    let parts: ListFormatPart[] = [];
    for (let i: usize = 0; i < n; i++) {
      parts.push({ type: "element", value: list[i]!.clone() });
      if (i + 2 < n) {
        parts.push({ type: "literal", value: midSep.clone() });
      } else if (i + 1 < n) {
        parts.push({ type: "literal", value: endSep.clone() });
      }
    }
    return parts;
  }

  resolvedOptions(): ResolvedListFormatOptions {
    return {
      locale: this.#locale.clone(),
      type: this.#type,
      style: this.#style,
    };
  }

  static supportedLocalesOf(
    locales: string | string[],
    options?: ListFormatOptions,
  ): string[] throws RangeError {
    return supportedEnglishIntlLocales(
      "ListFormat",
      locales,
      options !== undefined ? options!.localeMatcher : undefined,
    );
  }
}

// String comparison using Unicode root ordering (localeCompare with NFD decomposition and
// case folding), plus sensitivity, ignorePunctuation, caseFirst, and numeric natural sort.
// Per-locale CLDR collation tailoring (such as Swedish or German phonebook order) is not
// implemented; all canonicalized BCP-47 locales share this root ordering.
export class Collator {
  #locale: string;
  #usage: CollatorUsage;
  #sensitivity: CollatorSensitivity;
  #ignorePunctuation: boolean;
  #numeric: boolean;
  #caseFirst: CollatorCaseFirst;

  // std isn't lowered as a program is, so its constructor takes no default parameter values.
  constructor(
    locales?: string | string[],
    written?: CollatorOptions,
  ) throws RangeError {
    const options: CollatorOptions = written ?? {};
    const matcher = options.localeMatcher ?? "best fit";
    if (matcher !== "lookup" && matcher !== "best fit")
      throw new RangeError(
        `Intl.Collator's localeMatcher must be "lookup" or "best fit", not "${matcher}"`,
      );
    const rawUsage = options.usage ?? "sort";
    let usage: CollatorUsage = "sort";
    if (rawUsage === "search") usage = "search";
    else if (rawUsage !== "sort")
      throw new RangeError(
        `Intl.Collator's usage must be "sort" or "search", not "${rawUsage}"`,
      );
    const rawSensitivity = options.sensitivity ?? "variant";
    let sensitivity: CollatorSensitivity = "variant";
    if (rawSensitivity === "base") sensitivity = "base";
    else if (rawSensitivity === "accent") sensitivity = "accent";
    else if (rawSensitivity === "case") sensitivity = "case";
    else if (rawSensitivity !== "variant")
      throw new RangeError(
        `Intl.Collator's sensitivity must be "base", "accent", "case", or "variant", not "${rawSensitivity}"`,
      );
    const rawCaseFirst = options.caseFirst ?? "false";
    let caseFirst: CollatorCaseFirst = "false";
    if (rawCaseFirst === "upper") caseFirst = "upper";
    else if (rawCaseFirst === "lower") caseFirst = "lower";
    else if (rawCaseFirst !== "false")
      throw new RangeError(
        `Intl.Collator's caseFirst must be "upper", "lower", or "false", not "${rawCaseFirst}"`,
      );
    const requested = canonicalizeIntlLocales(locales);
    let resolved = "en";
    if (requested.length > 0) {
      resolved = stripLocaleExtensions(requested[0]!);
    }
    this.#locale = resolved.clone();
    this.#usage = usage;
    this.#sensitivity = sensitivity;
    this.#ignorePunctuation = options.ignorePunctuation ?? false;
    this.#numeric = options.numeric ?? false;
    this.#caseFirst = caseFirst;
  }

  compare(a: string, b: string): i64 {
    const left = this.#ignorePunctuation ? stripCollatorPunctuation(a) : a;
    const right = this.#ignorePunctuation ? stripCollatorPunctuation(b) : b;
    const nfdA = left.normalize("NFD");
    const nfdB = right.normalize("NFD");

    // Level 1: base characters (combining marks stripped, case-folded).
    const strippedA = stripCombiningMarks(nfdA);
    const strippedB = stripCombiningMarks(nfdB);
    const baseCmp = compareCollationLevel(
      strippedA.toLowerCase(),
      strippedB.toLowerCase(),
      this.#numeric,
      false,
      false,
    );
    if (baseCmp !== 0) return baseCmp;

    // Level 2: diacritics/accents (NFD preserved, case-folded).
    if (this.#sensitivity === "accent" || this.#sensitivity === "variant") {
      const accentCmp = compareCollationLevel(
        nfdA.toLowerCase(),
        nfdB.toLowerCase(),
        this.#numeric,
        false,
        false,
      );
      if (accentCmp !== 0) return accentCmp;
    }

    // Level 3: case (marks stripped for "case", preserved for "variant").
    if (this.#sensitivity === "case" || this.#sensitivity === "variant") {
      const upperFirst = this.#caseFirst === "upper";
      const caseA = this.#sensitivity === "case" ? strippedA : nfdA;
      const caseB = this.#sensitivity === "case" ? strippedB : nfdB;
      const caseCmp = compareCollationLevel(
        caseA,
        caseB,
        this.#numeric,
        true,
        upperFirst,
      );
      if (caseCmp !== 0) return caseCmp;
    }

    // Deterministic tie-break for numerically equal digit runs with different leading zeros
    // (e.g. "1" < "01" < "001").
    if (this.#numeric) {
      return compareNumericTieBreak(strippedA, strippedB);
    }
    return 0;
  }

  resolvedOptions(): ResolvedCollatorOptions {
    return {
      locale: this.#locale.clone(),
      usage: this.#usage,
      sensitivity: this.#sensitivity,
      ignorePunctuation: this.#ignorePunctuation,
      collation: "default",
      numeric: this.#numeric,
      caseFirst: this.#caseFirst,
    };
  }

  static supportedLocalesOf(
    locales: string | string[],
    options?: CollatorOptions,
  ): string[] throws RangeError {
    if (options !== undefined && options!.localeMatcher !== undefined) {
      const matcher = options!.localeMatcher!;
      if (matcher !== "lookup" && matcher !== "best fit")
        throw new RangeError(
          `Intl.Collator's localeMatcher must be "lookup" or "best fit", not "${matcher}"`,
        );
    }
    const requested = canonicalizeIntlLocales(locales);
    let out: string[] = [];
    for (const tag of requested) {
      if (!out.includes(tag)) out.push(tag);
    }
    return out;
  }
}

function isEnglishLocale(base: string): boolean {
  return base === "en" || base.startsWith("en-");
}

function resolveEnglishIntlLocale(
  className: string,
  locales: Ref<string | string[] | undefined>,
): string throws RangeError {
  const requested = canonicalizeIntlLocales(locales);
  if (requested.length === 0) return "en";
  for (const tag of requested) {
    const base = stripLocaleExtensions(tag);
    if (isEnglishLocale(base)) return base;
  }
  throw new RangeError(
    `Intl.${className} formats English only ("en", "en-US", "en-GB", etc.); "${requested[0]!}" isn't supported`,
  );
}

function supportedEnglishIntlLocales(
  className: string,
  locales: string | string[],
  localeMatcher: string | undefined,
): string[] throws RangeError {
  if (
    localeMatcher !== undefined &&
    localeMatcher !== "lookup" &&
    localeMatcher !== "best fit"
  )
    throw new RangeError(
      `Intl.${className}'s localeMatcher must be "lookup" or "best fit", not "${localeMatcher}"`,
    );
  const requested = canonicalizeIntlLocales(locales);
  let out: string[] = [];
  for (const tag of requested) {
    const base = stripLocaleExtensions(tag);
    if (isEnglishLocale(base) && !out.includes(tag)) out.push(tag);
  }
  return out;
}

function normalizeRelativeTimeUnit(raw: string): string throws RangeError {
  switch (raw) {
    case "year":
    case "years":
      return "year";
    case "quarter":
    case "quarters":
      return "quarter";
    case "month":
    case "months":
      return "month";
    case "week":
    case "weeks":
      return "week";
    case "day":
    case "days":
      return "day";
    case "hour":
    case "hours":
      return "hour";
    case "minute":
    case "minutes":
      return "minute";
    case "second":
    case "seconds":
      return "second";
    default:
      throw new RangeError(
        `Invalid unit argument for Intl.RelativeTimeFormat: "${raw}"`,
      );
  }
}

function autoRelativeWord(
  unit: string,
  style: RelativeTimeFormatStyle,
  value: f64,
): string | undefined {
  if (value === 0) {
    switch (unit) {
      case "second":
        return "now";
      case "minute":
        return "this minute";
      case "hour":
        return "this hour";
      case "day":
        return "today";
      case "week":
        return style === "long" ? "this week" : "this wk.";
      case "month":
        return style === "long" ? "this month" : "this mo.";
      case "quarter":
        return style === "long" ? "this quarter" : "this qtr.";
      case "year":
        return style === "long" ? "this year" : "this yr.";
      default:
        return undefined;
    }
  }
  if (value === -1) {
    switch (unit) {
      case "day":
        return "yesterday";
      case "week":
        return style === "long" ? "last week" : "last wk.";
      case "month":
        return style === "long" ? "last month" : "last mo.";
      case "quarter":
        return style === "long" ? "last quarter" : "last qtr.";
      case "year":
        return style === "long" ? "last year" : "last yr.";
      default:
        return undefined;
    }
  }
  if (value === 1) {
    switch (unit) {
      case "day":
        return "tomorrow";
      case "week":
        return style === "long" ? "next week" : "next wk.";
      case "month":
        return style === "long" ? "next month" : "next mo.";
      case "quarter":
        return style === "long" ? "next quarter" : "next qtr.";
      case "year":
        return style === "long" ? "next year" : "next yr.";
      default:
        return undefined;
    }
  }
  return undefined;
}

function relativeUnitLabel(
  unit: string,
  style: RelativeTimeFormatStyle,
  isOne: boolean,
): string {
  if (style === "narrow") {
    switch (unit) {
      case "year":
        return "y";
      case "quarter":
        return "q";
      case "month":
        return "mo";
      case "week":
        return "w";
      case "day":
        return "d";
      case "hour":
        return "h";
      case "minute":
        return "m";
      default:
        return "s";
    }
  }
  if (style === "short") {
    switch (unit) {
      case "year":
        return "yr.";
      case "quarter":
        return isOne ? "qtr." : "qtrs.";
      case "month":
        return "mo.";
      case "week":
        return "wk.";
      case "day":
        return isOne ? "day" : "days";
      case "hour":
        return "hr.";
      case "minute":
        return "min.";
      default:
        return "sec.";
    }
  }
  switch (unit) {
    case "year":
      return isOne ? "year" : "years";
    case "quarter":
      return isOne ? "quarter" : "quarters";
    case "month":
      return isOne ? "month" : "months";
    case "week":
      return isOne ? "week" : "weeks";
    case "day":
      return isOne ? "day" : "days";
    case "hour":
      return isOne ? "hour" : "hours";
    case "minute":
      return isOne ? "minute" : "minutes";
    default:
      return isOne ? "second" : "seconds";
  }
}

function appendRelativeNumberParts(
  parts: Mut<RelativeTimeFormatPart[]>,
  whole: string,
  fraction: string,
  unit: string,
): void {
  const len = whole.length;
  if (len <= 3) {
    parts.push({ type: "integer", value: whole.clone(), unit: unit.clone() });
  } else {
    const rem = len % 3;
    const firstLen: usize = rem === 0 ? 3 : rem;
    parts.push({
      type: "integer",
      value: whole.slice(0, firstLen as i64),
      unit: unit.clone(),
    });
    for (let pos: usize = firstLen; pos < len; pos += 3) {
      parts.push({ type: "group", value: ",", unit: unit.clone() });
      parts.push({
        type: "integer",
        value: whole.slice(pos as i64, (pos + 3) as i64),
        unit: unit.clone(),
      });
    }
  }
  if (fraction.length > 0) {
    parts.push({ type: "decimal", value: ".", unit: unit.clone() });
    parts.push({
      type: "fraction",
      value: fraction.clone(),
      unit: unit.clone(),
    });
  }
}

function listPairSeparator(
  kind: ListFormatType,
  style: ListFormatStyle,
): string {
  if (kind === "disjunction") return " or ";
  if (kind === "unit") return style === "narrow" ? " " : ", ";
  if (style === "long") return " and ";
  if (style === "short") return " & ";
  return ", ";
}

function listMiddleSeparator(
  kind: ListFormatType,
  style: ListFormatStyle,
): string {
  if (kind === "unit" && style === "narrow") return " ";
  return ", ";
}

function listEndSeparator(
  kind: ListFormatType,
  style: ListFormatStyle,
): string {
  if (kind === "disjunction") return ", or ";
  if (kind === "unit") return style === "narrow" ? " " : ", ";
  if (style === "long") return ", and ";
  if (style === "short") return ", & ";
  return ", ";
}

function* yieldSegments(
  input: string,
  segments: string[],
  indices: i64[],
): Generator<SegmentData> {
  for (let i: usize = 0; i < segments.length; i++) {
    yield {
      segment: segments[i]!.clone(),
      index: indices[i]!,
      input: input.clone(),
    };
  }
}

function checkPluralDigitRange(
  name: string,
  value: i64 | undefined,
  least: i64,
  most: i64,
): void throws RangeError {
  if (value !== undefined && (value! < least || value! > most))
    throw new RangeError(
      `Intl.PluralRules's ${name} must be between ${least} and ${most}, not ${value!}`,
    );
}

function isAsciiDigit(code: i64): boolean {
  return code >= 48 && code <= 57;
}

function signOrder(n: i64): i64 {
  if (n < 0) return -1;
  if (n > 0) return 1;
  return 0;
}

function stripCollatorPunctuation(s: string): string {
  return s.replace(/\p{P}+/gu, "");
}

function stripCombiningMarks(s: string): string {
  return s.replace(/\p{Mn}+/gu, "");
}

// Compares two non-empty ASCII digit runs by numeric value without integer overflow.
function compareDigitRuns(a: string, b: string): i64 {
  let ia: usize = 0;
  while (ia < a.length && a.charCodeAt(ia) === 48) ia++;
  let ib: usize = 0;
  while (ib < b.length && b.charCodeAt(ib) === 48) ib++;
  const lenA = a.length - ia;
  const lenB = b.length - ib;
  if (lenA !== lenB) return lenA < lenB ? -1 : 1;
  for (let i: usize = 0; i < lenA; i++) {
    const ca = a.charCodeAt(ia + i);
    const cb = b.charCodeAt(ib + i);
    if (ca !== cb) return ca < cb ? -1 : 1;
  }
  return 0;
}

function compareCollationLevel(
  a: string,
  b: string,
  numeric: boolean,
  checkCase: boolean,
  upperFirst: boolean,
): i64 {
  if (!numeric && !checkCase) return signOrder(a.localeCompare(b));
  let ia: usize = 0;
  let ib: usize = 0;
  while (ia < a.length && ib < b.length) {
    if (
      numeric &&
      isAsciiDigit(a.charCodeAt(ia) as i64) &&
      isAsciiDigit(b.charCodeAt(ib) as i64)
    ) {
      let ea = ia + 1;
      while (ea < a.length && isAsciiDigit(a.charCodeAt(ea) as i64)) ea++;
      let eb = ib + 1;
      while (eb < b.length && isAsciiDigit(b.charCodeAt(eb) as i64)) eb++;
      const numCmp = compareDigitRuns(
        a.slice(ia as i64, ea as i64),
        b.slice(ib as i64, eb as i64),
      );
      if (numCmp !== 0) return numCmp;
      ia = ea;
      ib = eb;
      continue;
    }
    const cpA = a.codePointAt(ia)!;
    const cpB = b.codePointAt(ib)!;
    const stepA: usize = cpA > 0xffff ? 2 : 1;
    const stepB: usize = cpB > 0xffff ? 2 : 1;
    if (cpA !== cpB) {
      if (checkCase) {
        const chA = a.slice(ia as i64, (ia + stepA) as i64);
        const chB = b.slice(ib as i64, (ib + stepB) as i64);
        if (chA.toLowerCase() === chB.toLowerCase()) {
          const aUpper = chA !== chA.toLowerCase();
          const bUpper = chB !== chB.toLowerCase();
          if (aUpper !== bUpper) {
            if (upperFirst) return aUpper ? -1 : 1;
            return aUpper ? 1 : -1;
          }
        }
      }
      return cpA < cpB ? -1 : 1;
    }
    ia += stepA;
    ib += stepB;
  }
  if (ia < a.length) return 1;
  if (ib < b.length) return -1;
  return 0;
}

function compareNumericTieBreak(a: string, b: string): i64 {
  let ia: usize = 0;
  let ib: usize = 0;
  while (ia < a.length && ib < b.length) {
    if (
      isAsciiDigit(a.charCodeAt(ia) as i64) &&
      isAsciiDigit(b.charCodeAt(ib) as i64)
    ) {
      let ea = ia + 1;
      while (ea < a.length && isAsciiDigit(a.charCodeAt(ea) as i64)) ea++;
      let eb = ib + 1;
      while (eb < b.length && isAsciiDigit(b.charCodeAt(eb) as i64)) eb++;
      const lenA = ea - ia;
      const lenB = eb - ib;
      if (lenA !== lenB) return lenA < lenB ? -1 : 1;
      ia = ea;
      ib = eb;
      continue;
    }
    const cpA = a.codePointAt(ia)!;
    const cpB = b.codePointAt(ib)!;
    ia += cpA > 0xffff ? 2 : 1;
    ib += cpB > 0xffff ? 2 : 1;
  }
  return 0;
}

function isAsciiLetter(code: i64): boolean {
  return (code >= 65 && code <= 90) || (code >= 97 && code <= 122);
}

function isAsciiAlnum(code: i64): boolean {
  return isAsciiLetter(code) || (code >= 48 && code <= 57);
}

function allAsciiLetters(s: string): boolean {
  for (let i: usize = 0; i < s.length; i++)
    if (!isAsciiLetter(s.charCodeAt(i) as i64)) return false;
  return s.length > 0;
}

function allAsciiAlnum(s: string): boolean {
  for (let i: usize = 0; i < s.length; i++)
    if (!isAsciiAlnum(s.charCodeAt(i) as i64)) return false;
  return s.length > 0;
}

function canonicalizeIntlLocale(raw: string): string throws RangeError {
  const normalized = raw.replaceAll("_", "-");
  if (normalized.length === 0)
    throw new RangeError(`Invalid language tag: "${raw}"`);
  const parts = normalized.split("-");
  const first = parts[0]!;
  if (first.length < 2 || first.length > 8 || !allAsciiLetters(first))
    throw new RangeError(`Invalid language tag: "${raw}"`);
  let out: string[] = [first.toLowerCase()];
  let afterSingleton = false;
  for (let i: usize = 1; i < parts.length; i++) {
    const part = parts[i]!;
    if (part.length < 1 || part.length > 8 || !allAsciiAlnum(part))
      throw new RangeError(`Invalid language tag: "${raw}"`);
    if (part.length === 1) {
      afterSingleton = true;
      out.push(part.toLowerCase());
    } else if (afterSingleton) {
      out.push(part.toLowerCase());
    } else if (part.length === 4 && allAsciiLetters(part)) {
      out.push(part.slice(0, 1).toUpperCase() + part.slice(1).toLowerCase());
    } else if (part.length === 2 && allAsciiLetters(part)) {
      out.push(part.toUpperCase());
    } else {
      out.push(part.toLowerCase());
    }
  }
  return out.join("-");
}

function canonicalizeIntlLocales(
  locales: Ref<string | string[] | undefined>,
): string[] throws RangeError {
  let out: string[] = [];
  if (typeof locales === "string") {
    out.push(canonicalizeIntlLocale(locales));
  } else if (locales !== undefined) {
    for (const tag of locales!) out.push(canonicalizeIntlLocale(tag));
  }
  return out;
}

function stripLocaleExtensions(tag: string): string {
  const parts = tag.split("-");
  let end: usize = parts.length;
  for (let i: usize = 1; i < parts.length; i++) {
    if (parts[i]!.length === 1) {
      end = i;
      break;
    }
  }
  return parts.slice(0, end as i64).join("-");
}

function findPluralRuleTag(
  locale: string,
  ordinal: boolean,
): string | undefined {
  const zero: PluralOperands = { n: 0.0, i: 0, v: 0, w: 0, f: 0, t: 0, e: 0 };
  let tag = locale.toLowerCase();
  while (true) {
    const found = ordinal ? ordinalRule(tag, zero) : cardinalRule(tag, zero);
    if (found !== undefined) return tag;
    const cut = tag.lastIndexOf("-");
    if (cut < 0) return undefined;
    tag = tag.slice(0, cut);
  }
}

function isSupportedPluralLocale(locale: string): boolean {
  return (
    findPluralRuleTag(locale, false) !== undefined ||
    findPluralRuleTag(locale, true) !== undefined
  );
}

// Formats finite non-negative x with fraction digit bounds (half away from zero).
function formatPluralFraction(
  x: f64,
  minInt: i64,
  minFrac: i64,
  maxFrac: i64,
): string {
  const text = String(x);
  const e = text.indexOf("e");
  const mantissa = e < 0 ? text : text.slice(0, e);
  const dot = mantissa.indexOf(".");
  let d =
    dot < 0 ? mantissa : mantissa.slice(0, dot) + mantissa.slice(dot + 1);
  let point: i64 = dot < 0 ? (mantissa.length as i64) : dot;
  if (e >= 0) point += parseInt(text.slice(e + 1).replace("+", "")) ?? 0;
  if (point < 1) {
    d = "0".repeat((1 - point) as usize) + d;
    point = 1;
  }
  const total = point + maxFrac;
  let kept: i64[] = [];
  for (let i: i64 = 0; i < total; i++)
    kept.push(
      i < (d.length as i64) ? (d.charCodeAt(i as usize) as i64) - 48 : 0,
    );
  if ((d.length as i64) > total && d.charCodeAt(total as usize) >= 53) {
    let i = total - 1;
    while (i >= 0 && kept[i as usize]! === 9) {
      kept[i as usize] = 0;
      i--;
    }
    if (i < 0) {
      kept.unshift(1);
      point++;
    } else kept[i as usize] = kept[i as usize]! + 1;
  }
  let first: i64 = 0;
  while (first < point - 1 && kept[first as usize]! === 0) first++;
  let whole = "";
  for (let i = point - first; i < minInt; i++) whole += "0";
  for (let i = first; i < point; i++) whole += String(kept[i as usize]!);
  let end = kept.length as i64;
  while (end > point + minFrac && kept[(end - 1) as usize]! === 0) end--;
  let fraction = "";
  for (let i = point; i < end; i++) fraction += String(kept[i as usize]!);
  return fraction.length > 0 ? whole + "." + fraction : whole;
}

// Formats finite non-negative x with significant digit bounds (half away from zero).
function formatPluralSignificant(x: f64, minSig: i64, maxSig: i64): string {
  if (x === 0) {
    if (minSig <= 1) return "0";
    return "0." + "0".repeat((minSig - 1) as usize);
  }
  const text = String(x);
  const e = text.indexOf("e");
  const mantissa = e < 0 ? text : text.slice(0, e);
  const dot = mantissa.indexOf(".");
  const raw =
    dot < 0 ? mantissa : mantissa.slice(0, dot) + mantissa.slice(dot + 1);
  let point: i64 = dot < 0 ? (mantissa.length as i64) : dot;
  if (e >= 0) point += parseInt(text.slice(e + 1).replace("+", "")) ?? 0;
  let lead: i64 = 0;
  while (lead < (raw.length as i64) && raw.charCodeAt(lead as usize) === 48)
    lead++;
  const sig = raw.slice(lead);
  let exp = point - 1 - lead;
  const take = (sig.length as i64) < maxSig ? (sig.length as i64) : maxSig;
  let kept: i64[] = [];
  for (let i: i64 = 0; i < take; i++)
    kept.push((sig.charCodeAt(i as usize) as i64) - 48);
  if ((sig.length as i64) > maxSig && sig.charCodeAt(maxSig as usize) >= 53) {
    let i = take - 1;
    while (i >= 0 && kept[i as usize]! === 9) {
      kept[i as usize] = 0;
      i--;
    }
    if (i < 0) {
      kept.unshift(1);
      kept.pop();
      exp++;
    } else kept[i as usize] = kept[i as usize]! + 1;
  }
  while ((kept.length as i64) > minSig && kept[kept.length - 1]! === 0)
    kept.pop();
  while ((kept.length as i64) < minSig) kept.push(0);
  let sDigits = "";
  for (let i: usize = 0; i < kept.length; i++) sDigits += String(kept[i]!);
  const len = kept.length as i64;
  if (exp >= len - 1)
    return sDigits + "0".repeat((exp - (len - 1)) as usize);
  if (exp >= 0)
    return sDigits.slice(0, exp + 1) + "." + sDigits.slice(exp + 1);
  return "0." + "0".repeat((-exp - 1) as usize) + sDigits;
}

function operandsOf(n: i64 | f64 | string): PluralOperands | null {
  // A union says whether it holds an i64 or an f64 only through its text, so both are read back
  // from JSON's, the shortest decimal that gives the number.
  let s = typeof n === "string" ? n.trim() : JSON.stringify(n);
  if (s.startsWith("-") || s.startsWith("+")) s = s.slice(1);
  s = positional(s);
  if (!/^[0-9]+(\.[0-9]+)?$/.test(s)) return null;
  const dot = s.indexOf(".");
  const whole = dot < 0 ? s : s.slice(0, dot);
  const fraction = dot < 0 ? "" : s.slice(dot + 1);
  const trimmed = fraction.replace(/0+$/, "");
  const value = parseFloat(s);
  if (value === null) return null;
  return {
    n: value,
    i: digits(whole),
    v: fraction.length as i64,
    w: trimmed.length as i64,
    f: digits(fraction),
    t: digits(trimmed),
    e: 0,
  };
}

// "1.5e+21" or "1e-7" written out without the exponent; anything else as it is.
function positional(s: string): string {
  const at = s.toLowerCase().indexOf("e");
  if (at < 0) return s;
  const exponent = parseInt(s.slice(at + 1));
  if (exponent === null) return s;
  const mantissa = s.slice(0, at);
  const dot = mantissa.indexOf(".");
  const all = mantissa.replace(".", "");
  const point = (dot < 0 ? (mantissa.length as i64) : dot) + exponent;
  if (point <= 0) return "0." + "0".repeat(-point as usize) + all;
  if (point >= (all.length as i64))
    return all + "0".repeat((point - (all.length as i64)) as usize);
  return all.slice(0, point) + "." + all.slice(point);
}

// Digits as an i64. Past 18 digits only the last 17 are kept, above 10^17 so the value stays
// nonzero and large, which every rule's comparisons and moduli (at most 10^6) still read right.
function digits(text: string): i64 {
  const trimmed = text.replace(/^0+/, "");
  if (trimmed.length === 0) return 0;
  if (trimmed.length <= 18) return parseInt(trimmed) ?? 0;
  return (
    100000000000000000 +
    (parseInt(trimmed.slice((trimmed.length as i64) - 17)) ?? 0)
  );
}

function within(x: i64, low: i64, high: i64): boolean {
  return x >= low && x <= high;
}

// A range of n holds only whole numbers: 2..4 holds 3 but not 3.5.
function wholeWithin(x: f64, low: f64, high: f64): boolean {
  return x >= low && x <= high && x === Math.floor(x);
}
