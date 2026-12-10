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
