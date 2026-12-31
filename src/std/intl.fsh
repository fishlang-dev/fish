// Intl.NumberFormat and Intl.DateTimeFormat for English alone ("en", "en-US", and "en-GB" for
// DateTimeFormat), or no locale. Another locale panics rather than being formatted as English
// under its name, as does an option value JavaScript throws a RangeError or TypeError for, or one
// outside what's here. Numbers round half away from zero on their shortest decimal form, as ICU
// rounds, so 1.005 to two digits is 1.01.
namespace Intl {
  export type DateTimeFormatOptions = {
    weekday?: string;
    year?: string;
    month?: string;
    day?: string;
    hour?: string;
    minute?: string;
    second?: string;
    hour12?: boolean;
    timeZone?: string;
    dateStyle?: string;
    timeStyle?: string;
  };

  export class DateTimeFormat {
    #gb: boolean;
    #options: DateTimeFormatOptions;

    // std isn't lowered as a program is, so its constructor takes no default parameter values.
    constructor(locales?: string | string[], written?: DateTimeFormatOptions) {
      const options: DateTimeFormatOptions = written ?? {};
      this.#gb = __dateEnglishLocale(locales);
      __dateTimeCheck(options);
      this.#options = options;
    }

    format(date: Ref<Date | i64 | undefined>): string {
      const ms =
        date === undefined
          ? Date.now()
          : date instanceof Date
            ? date.getTime()
            : date;
      return __dateTimeFormat(ms, this.#gb, this.#options, false);
    }
  }

  export type NumberFormatOptions = {
    style?: string;
    currency?: string;
    currencyDisplay?: string;
    useGrouping?: boolean;
    minimumIntegerDigits?: i64;
    minimumFractionDigits?: i64;
    maximumFractionDigits?: i64;
  };

  function english(tag: string): void {
    const t = tag.toLowerCase();
    if (t !== "en" && t !== "en-us")
      panic(
        `Intl.NumberFormat formats English only, "en" or "en-US"; "${tag}" isn't supported`,
      );
  }

  // A currency's digits after the point, ISO 4217's minor units, where they aren't two.
  function minorUnits(code: string): i64 {
    switch (code) {
      case "BIF":
      case "CLP":
      case "DJF":
      case "GNF":
      case "ISK":
      case "JPY":
      case "KMF":
      case "KRW":
      case "PYG":
      case "RWF":
      case "UGX":
      case "UYI":
      case "VND":
      case "VUV":
      case "XAF":
      case "XOF":
      case "XPF":
        return 0;
      case "BHD":
      case "IQD":
      case "JOD":
      case "KWD":
      case "LYD":
      case "OMR":
      case "TND":
        return 3;
      case "CLF":
        return 4;
      default:
        return 2;
    }
  }

  // CLDR's English symbol for a currency, or its code.
  function symbolOf(code: string): string {
    switch (code) {
      case "USD":
        return "$";
      case "EUR":
        return "€";
      case "GBP":
        return "£";
      case "JPY":
        return "¥";
      case "CNY":
        return "CN¥";
      case "INR":
        return "₹";
      case "CAD":
        return "CA$";
      case "AUD":
        return "A$";
      case "NZD":
        return "NZ$";
      case "HKD":
        return "HK$";
      case "MXN":
        return "MX$";
      case "BRL":
        return "R$";
      case "KRW":
        return "₩";
      case "ILS":
        return "₪";
      case "TWD":
        return "NT$";
      case "VND":
        return "₫";
      case "PHP":
        return "₱";
      case "XAF":
        return "FCFA";
      case "XCD":
        return "EC$";
      default:
        return code;
    }
  }

  function digitsOption(
    name: string,
    value: i64 | undefined,
    least: i64,
    most: i64,
  ): void {
    if (value !== undefined && (value! < least || value! > most))
      panic(
        `Intl.NumberFormat's ${name} is ${least} to ${most}, not ${value!}`,
      );
  }

  export class NumberFormat {
    #percent: boolean;
    // What a currency's number is written after: its symbol or code, with a no-break space when
    // that ends in a letter, as ICU spaces them.
    #prefix: string;
    #grouping: boolean;
    #minInt: i64;
    #minFrac: i64;
    #maxFrac: i64;

    // std isn't lowered as a program is, so its constructor takes no default parameter values.
    constructor(locales?: string | string[], written?: NumberFormatOptions) {
      const options: NumberFormatOptions = written ?? {};
      if (typeof locales === "string") english(locales);
      else if (locales !== undefined && locales.length > 0)
        english(locales[0]!);
      const style = options.style ?? "decimal";
      if (style !== "decimal" && style !== "percent" && style !== "currency")
        panic(
          `Intl.NumberFormat's style is "decimal", "percent" or "currency", not "${style}"`,
        );
      let minFrac: i64 = 0;
      let maxFrac: i64 = style === "percent" ? 0 : 3;
      let prefix = "";
      if (style === "currency") {
        const given = options.currency ?? "";
        const code = given.toUpperCase();
        let letters = code.length === 3;
        for (let i: usize = 0; i < code.length; i++)
          if (code[i]! < "A" || code[i]! > "Z") letters = false;
        if (given === "")
          panic(
            `Intl.NumberFormat's currency style needs a currency, as in { style: "currency", currency: "USD" }`,
          );
        if (!letters)
          panic(
            `Intl.NumberFormat's currency is three letters, as "USD", not "${given}"`,
          );
        const display = options.currencyDisplay ?? "symbol";
        if (display !== "symbol" && display !== "code")
          panic(
            `Intl.NumberFormat's currencyDisplay is "symbol" or "code" here, not "${display}"`,
          );
        const symbol = display === "code" ? code.clone() : symbolOf(code);
        const last = symbol[symbol.length - 1]!;
        prefix =
          (last >= "A" && last <= "Z") || (last >= "a" && last <= "z")
            ? symbol + " "
            : symbol;
        minFrac = minorUnits(code);
        maxFrac = minFrac;
      }
      digitsOption("minimumIntegerDigits", options.minimumIntegerDigits, 1, 21);
      digitsOption(
        "minimumFractionDigits",
        options.minimumFractionDigits,
        0,
        100,
      );
      digitsOption(
        "maximumFractionDigits",
        options.maximumFractionDigits,
        0,
        100,
      );
      // ECMA-402's SetNumberFormatDigitOptions: one bound given moves the other's default past it.
      const givenMin = options.minimumFractionDigits;
      const givenMax = options.maximumFractionDigits;
      if (givenMin !== undefined && givenMax !== undefined) {
        if (givenMin! > givenMax!)
          panic(
            `Intl.NumberFormat's minimumFractionDigits ${givenMin!} is more than its maximumFractionDigits ${givenMax!}`,
          );
        minFrac = givenMin!;
        maxFrac = givenMax!;
      } else if (givenMin !== undefined) {
        minFrac = givenMin!;
        if (maxFrac < minFrac) maxFrac = minFrac;
      } else if (givenMax !== undefined) {
        maxFrac = givenMax!;
        if (minFrac > maxFrac) minFrac = maxFrac;
      }
      this.#percent = style === "percent";
      this.#prefix = prefix;
      this.#grouping = options.useGrouping ?? true;
      this.#minInt = options.minimumIntegerDigits ?? 1;
      this.#minFrac = minFrac;
      this.#maxFrac = maxFrac;
    }

    format(n: f64): string {
      const negative = n < 0 || (n === 0 && 1 / n < 0);
      const body = Number.isNaN(n)
        ? "NaN"
        : Number.isFinite(n)
          ? this.#digits(Math.abs(n))
          : "∞";
      return (
        (negative ? "-" : "") + this.#prefix + body + (this.#percent ? "%" : "")
      );
    }

    // x, finite and not negative, rounded and written with its grouping and digits.
    #digits(x: f64): string {
      // x's shortest decimal form as digits and the place of its point: 1234.5 is 12345 with four
      // whole digits, 1e-7 is 1 with -6.
      const text = String(x);
      const e = text.indexOf("e");
      const mantissa = e < 0 ? text : text.slice(0, e);
      const dot = mantissa.indexOf(".");
      let digits =
        dot < 0 ? mantissa : mantissa.slice(0, dot) + mantissa.slice(dot + 1);
      let point: i64 = dot < 0 ? (mantissa.length as i64) : dot;
      if (e >= 0) point += parseInt(text.slice(e + 1).replace("+", "")) ?? 0;
      if (this.#percent) point += 2;
      if (point < 1) {
        digits = "0".repeat((1 - point) as usize) + digits;
        point = 1;
      }
      const total = point + this.#maxFrac;
      let kept: i64[] = [];
      for (let i: i64 = 0; i < total; i++)
        kept.push(
          i < (digits.length as i64)
            ? (digits.charCodeAt(i as usize) as i64) - 48
            : 0,
        );
      if (
        (digits.length as i64) > total &&
        digits.charCodeAt(total as usize) >= 53
      ) {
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
      for (let i = point - first; i < this.#minInt; i++) whole += "0";
      for (let i = first; i < point; i++) whole += String(kept[i as usize]!);
      let end = kept.length as i64;
      while (end > point + this.#minFrac && kept[(end - 1) as usize]! === 0)
        end--;
      let fraction = "";
      for (let i = point; i < end; i++) fraction += String(kept[i as usize]!);
      let out = "";
      for (let i: usize = 0; i < whole.length; i++) {
        if (this.#grouping && i > 0 && (whole.length - i) % 3 === 0) out += ",";
        out += whole[i]!;
      }
      return fraction.length > 0 ? out + "." + fraction : out;
    }
  }
}

// Number.prototype.toLocaleString(locales?, options?) through Intl.NumberFormat: no locale
// means English ("en-US"), and any other locale is refused as Intl.NumberFormat refuses it.
function __numberToLocaleString(
  n: f64,
  locales?: string | string[],
  options?: Intl.NumberFormatOptions,
): string {
  return new Intl.NumberFormat(locales, options).format(n);
}
