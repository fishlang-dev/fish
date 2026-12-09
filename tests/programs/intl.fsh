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
