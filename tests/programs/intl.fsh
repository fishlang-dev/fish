// case: intl_number_format_decimal
// expect: 1,234,567.891
// expect: -1,234.5
// expect: -0
// expect: 1,000,000,000,000,000,000,000
// expect: 1.01
// expect: 0
// expect: NaN
// expect: -∞
// expect: 1,000
// expect: 1234.5
// expect: 005
// expect: 99.999
// expect: 3 -3
function main(): void {
  const plain = new Intl.NumberFormat("en-US");
  console.log(plain.format(1234567.891));
  console.log(plain.format(-1234.5));
  console.log(plain.format(-0));
  console.log(plain.format(1e21));
  console.log(new Intl.NumberFormat("en", { maximumFractionDigits: 2 }).format(1.005));
  console.log(plain.format(0.0000001));
  console.log(plain.format(Number.NaN));
  console.log(plain.format(Number.NEGATIVE_INFINITY));
  console.log(new Intl.NumberFormat().format(999.9999));
  console.log(new Intl.NumberFormat("en-US", { useGrouping: false }).format(1234.5));
  console.log(new Intl.NumberFormat("en-US", { minimumIntegerDigits: 3 }).format(5));
  console.log(new Intl.NumberFormat(["en-US", "de"], { minimumFractionDigits: 2 }).format(99.999));
  const whole = new Intl.NumberFormat("en", { maximumFractionDigits: 0 });
  console.log(whole.format(2.5), whole.format(-2.5));
}
// case: intl_number_format_percent
// expect: 26%
// expect: -50.0%
// expect: ∞%
function main(): void {
  console.log(new Intl.NumberFormat(undefined, { style: "percent" }).format(0.256));
  console.log(new Intl.NumberFormat("en-US", { style: "percent", minimumFractionDigits: 1 }).format(-0.5));
  console.log(new Intl.NumberFormat("en-US", { style: "percent" }).format(Number.POSITIVE_INFINITY));
}
// case: intl_number_format_currency
// expect: $1,234.50
// expect: -€0.01
// expect: ¥1,235
// expect: CHF 1.00
// expect: USD 1.00
// expect: BHD 1.000
// expect: $1.5
function main(): void {
  const usd = new Intl.NumberFormat("en-US", { style: "currency", currency: "USD" });
  console.log(usd.format(1234.5));
  console.log(new Intl.NumberFormat("en-US", { style: "currency", currency: "eur" }).format(-0.005));
  console.log(new Intl.NumberFormat("en-US", { style: "currency", currency: "JPY" }).format(1234.5));
  console.log(new Intl.NumberFormat("en-US", { style: "currency", currency: "CHF" }).format(1));
  console.log(new Intl.NumberFormat("en-US", { style: "currency", currency: "USD", currencyDisplay: "code" }).format(1));
  console.log(new Intl.NumberFormat("en-US", { style: "currency", currency: "BHD" }).format(1));
  console.log(new Intl.NumberFormat("en-US", { style: "currency", currency: "USD", minimumFractionDigits: 0 }).format(1.5));
}
// case: intl_number_format_options_type
// expect: 12.35
function show(n: f64, options: Intl.NumberFormatOptions): string {
  return new Intl.NumberFormat("en-US", options).format(n);
}
function main(): void {
  console.log(show(12.345, { maximumFractionDigits: 2 }));
}
// case: intl_number_format_other_locale
// panic: Intl.NumberFormat formats English only, "en" or "en-US"; "de-DE" isn't supported
function main(): void {
  console.log(new Intl.NumberFormat("de-DE").format(1));
}
// case: intl_number_format_digit_range
// panic: Intl.NumberFormat's minimumFractionDigits 3 is more than its maximumFractionDigits 1
function main(): void {
  console.log(new Intl.NumberFormat("en", { minimumFractionDigits: 3, maximumFractionDigits: 1 }).format(1));
}
// case: intl_other_member
// error: namespace 'Intl' has no member 'Collator'
function main(): void {
  console.log(new Intl.Collator("en").compare("a", "b"));
}
// case: intl_own_namespace
// expect: mine
namespace Intl {
  export class NumberFormat {
    format(n: f64): string {
      return "mine";
    }
  }
}
function main(): void {
  console.log(new Intl.NumberFormat().format(1));
}
// case: intl_cardinal_locales
// expect: en one other other other
// expect: fr one one other many
// expect: ru one few many many other
// expect: ar zero one two few many other
// expect: ja other other other
// expect: pl one few many many other
// Each locale's cardinal categories for whole numbers, CLDR's rules generated for every locale.
import { pluralCategory } from "std:intl";
function main() {
  console.log("en", pluralCategory("en", 1), pluralCategory("en", 0), pluralCategory("en", 2), pluralCategory("en", 11));
  console.log("fr", pluralCategory("fr", 0), pluralCategory("fr", 1), pluralCategory("fr", 2), pluralCategory("fr", 1000000));
  console.log("ru", pluralCategory("ru", 21), pluralCategory("ru", 3), pluralCategory("ru", 5), pluralCategory("ru", 11), pluralCategory("ru", 1.5));
  console.log("ar", pluralCategory("ar", 0), pluralCategory("ar", 1), pluralCategory("ar", 2), pluralCategory("ar", 105), pluralCategory("ar", 11), pluralCategory("ar", 100));
  console.log("ja", pluralCategory("ja", 0), pluralCategory("ja", 1), pluralCategory("ja", 2));
  console.log("pl", pluralCategory("pl", 1), pluralCategory("pl", 22), pluralCategory("pl", 12), pluralCategory("pl", 25), pluralCategory("pl", 1.5));
}
// case: intl_decimal_operands
// expect: en other other one other
// expect: fr one one other
// expect: ru other other few one
// expect: pl other other
// expect: ar zero one other few
// Decimals: a number reads as its shortest decimal, and a string's trailing zeros are visible
// fraction digits, so "1.0" is not "one" in English but 1.0 is.
import { pluralCategory } from "std:intl";
function main() {
  console.log("en", pluralCategory("en", 1.5), pluralCategory("en", "1.0"), pluralCategory("en", 1.0), pluralCategory("en", "1.50"));
  console.log("fr", pluralCategory("fr", 0.5), pluralCategory("fr", 1.99), pluralCategory("fr", 2.5));
  console.log("ru", pluralCategory("ru", 2.5), pluralCategory("ru", "1.0"), pluralCategory("ru", 22), pluralCategory("ru", 101));
  console.log("pl", pluralCategory("pl", 0.5), pluralCategory("pl", "2.0"));
  console.log("ar", pluralCategory("ar", "0.0"), pluralCategory("ar", "1.00"), pluralCategory("ar", 0.5), pluralCategory("ar", "3.0"));
}
// case: intl_ordinals
// expect: en one two few other other few
// expect: fr one other other
// expect: ru other other
// expect: pl other other
// expect: ja other
// expect: ar other other
// Ordinal categories: 1st, 22nd, 103rd, 11th and 12th in English; only "1er" differs in French.
import { ordinalCategory } from "std:intl";
function main() {
  console.log("en", ordinalCategory("en", 1), ordinalCategory("en", 22), ordinalCategory("en", 103), ordinalCategory("en", 11), ordinalCategory("en", 12), ordinalCategory("en", 3));
  console.log("fr", ordinalCategory("fr", 1), ordinalCategory("fr", 2), ordinalCategory("fr", 11));
  console.log("ru", ordinalCategory("ru", 1), ordinalCategory("ru", 3));
  console.log("pl", ordinalCategory("pl", 1), ordinalCategory("pl", 2));
  console.log("ja", ordinalCategory("ja", 1));
  console.log("ar", ordinalCategory("ar", 1), ordinalCategory("ar", 2));
}
// case: intl_locale_fallback
// expect: one other
// expect: one one one
// expect: other other other
// expect: one many few
// A locale falls back by subtags, any case and either separator; one CLDR doesn't name, or text
// that isn't a number, is "other". Integer variables, negative numbers and exponents read as
// their value.
import { pluralCategory } from "std:intl";
function main() {
  console.log(pluralCategory("pt-BR", 0), pluralCategory("pt-PT", 0));
  console.log(pluralCategory("en-US", 1), pluralCategory("EN_gb", 1), pluralCategory("ru-Cyrl-RU", 1));
  console.log(pluralCategory("tlh", 1), pluralCategory("en", "abc"), pluralCategory("en", ""));
  const count = 21;
  const small: i32 = -3;
  console.log(pluralCategory("ru", count), pluralCategory("fr", 1e21), pluralCategory("ru", small as i64));
}
