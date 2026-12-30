// Internationalization helpers, imported as std:intl and exposed on the global Intl namespace:
// Intl.PluralRules (CLDR cardinal and ordinal categories, generated into plurals.fsh by
// scripts/plurals.fsh) and Intl.Segmenter (grapheme cluster segmentation over Unicode UAX #29
// tables).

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
