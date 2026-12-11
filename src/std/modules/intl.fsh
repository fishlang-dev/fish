// Plural rules, imported as std:intl: the CLDR category a number takes in a locale, as
// Intl.PluralRules' select gives it, for cardinals ("1 item", "2 items") and ordinals ("1st",
// "2nd"). The rules are CLDR's for every locale, generated into plurals.fsh by
// scripts/plurals.fsh.

export type PluralCategory = "zero" | "one" | "two" | "few" | "many" | "other";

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
  if (text.length === 0) return 0;
  if (text.length <= 18) return parseInt(text) ?? 0;
  return (
    100000000000000000 + (parseInt(text.slice((text.length as i64) - 17)) ?? 0)
  );
}

function within(x: i64, low: i64, high: i64): boolean {
  return x >= low && x <= high;
}

// A range of n holds only whole numbers: 2..4 holds 3 but not 3.5.
function wholeWithin(x: f64, low: f64, high: f64): boolean {
  return x >= low && x <= high && x === Math.floor(x);
}
