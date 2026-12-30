declare function fsh_rt_utc_offset(at: i64): i64;

const __dateDays: string[] = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
const __dateMonths: string[] = [
  "Jan",
  "Feb",
  "Mar",
  "Apr",
  "May",
  "Jun",
  "Jul",
  "Aug",
  "Sep",
  "Oct",
  "Nov",
  "Dec",
];

// A point in time as JavaScript's Date holds one, in milliseconds since 1970-01-01T00:00:00Z,
// read in UTC or in the host's local time, as TZ and the system's zoneinfo give it. A time JavaScript would make an Invalid Date of panics where it is made, as Fish
// panics where JavaScript throws a RangeError, so every Date can be written out.
class Date {
  #time: i64;

  // One argument is milliseconds since the epoch or text Date.parse reads; a year and month and any
  // later parts are a local date and time, carried and read as Date.UTC reads them.
  constructor(
    value?: i64 | string,
    monthIndex?: i64,
    day?: i64,
    hours?: i64,
    minutes?: i64,
    seconds?: i64,
    ms?: i64,
  ) {
    this.#time = __dateClip(
      monthIndex === undefined
        ? __dateValue(value)
        : __dateFromLocal(
            __dateMake(
              __dateYear(__dateYearOf(value)),
              monthIndex,
              day ?? 1,
              hours ?? 0,
              minutes ?? 0,
              seconds ?? 0,
              ms ?? 0,
            ),
          ),
    );
  }

  // The time ISO 8601 text, in ECMAScript's date time string format, or an HTTP date names, or
  // undefined for any other text, where JavaScript gives NaN.
  static parse(text: string): i64 | undefined {
    const t = __dateIso(text) ?? __dateHttp(text);
    return t === undefined || t < -8640000000000000 || t > 8640000000000000
      ? undefined
      : t;
  }

  getTime(): i64 {
    return this.#time;
  }
  valueOf(): i64 {
    return this.#time;
  }
  equals(other: Ref<Date>): boolean {
    return this.#time === other.getTime();
  }

  getUTCFullYear(): i64 {
    return __dateCivil(this.#time)[0];
  }
  getUTCMonth(): i64 {
    return __dateCivil(this.#time)[1];
  }
  getUTCDate(): i64 {
    return __dateCivil(this.#time)[2];
  }
  getUTCDay(): i64 {
    return __dateCivil(this.#time)[3];
  }
  getUTCHours(): i64 {
    return __dateCivil(this.#time)[4];
  }
  getUTCMinutes(): i64 {
    return __dateCivil(this.#time)[5];
  }
  getUTCSeconds(): i64 {
    return __dateCivil(this.#time)[6];
  }
  getUTCMilliseconds(): i64 {
    return __dateCivil(this.#time)[7];
  }

  getFullYear(): i64 {
    return __dateLocal(this.#time)[0];
  }
  getMonth(): i64 {
    return __dateLocal(this.#time)[1];
  }
  getDate(): i64 {
    return __dateLocal(this.#time)[2];
  }
  getDay(): i64 {
    return __dateLocal(this.#time)[3];
  }
  getHours(): i64 {
    return __dateLocal(this.#time)[4];
  }
  getMinutes(): i64 {
    return __dateLocal(this.#time)[5];
  }
  getSeconds(): i64 {
    return __dateLocal(this.#time)[6];
  }
  getMilliseconds(): i64 {
    return __dateLocal(this.#time)[7];
  }

  // UTC minus local time in whole minutes, positive west of Greenwich.
  getTimezoneOffset(): i64 {
    return -__dateLocalOffset(this.#time) / 60000;
  }

  // The time of a UTC date and time, a month past 11 or a day past the month's end carried into
  // the next, as JavaScript's Date.UTC counts them; a year from 0 to 99 is one in the 1900s.
  static UTC(
    year: i64,
    monthIndex: i64,
    day?: i64,
    hours?: i64,
    minutes?: i64,
    seconds?: i64,
    ms?: i64,
  ): i64 {
    return __dateClip(
      __dateMake(
        __dateYear(year),
        monthIndex,
        day ?? 1,
        hours ?? 0,
        minutes ?? 0,
        seconds ?? 0,
        ms ?? 0,
      ),
    );
  }

  // The setters change the date in place and give its new time, as JavaScript's do; a part not
  // given keeps its value.
  setTime(this: Mut<this>, ms: i64): i64 {
    this.#time = __dateClip(ms);
    return this.#time;
  }

  setUTCFullYear(this: Mut<this>, year: i64, month?: i64, day?: i64): i64 {
    const c = __dateCivil(this.#time);
    return this.setParts(
      year,
      month ?? c[1],
      day ?? c[2],
      c[4],
      c[5],
      c[6],
      c[7],
    );
  }

  setUTCMonth(this: Mut<this>, month: i64, day?: i64): i64 {
    const c = __dateCivil(this.#time);
    return this.setParts(c[0], month, day ?? c[2], c[4], c[5], c[6], c[7]);
  }

  setUTCDate(this: Mut<this>, day: i64): i64 {
    const c = __dateCivil(this.#time);
    return this.setParts(c[0], c[1], day, c[4], c[5], c[6], c[7]);
  }

  setUTCHours(
    this: Mut<this>,
    hours: i64,
    minutes?: i64,
    seconds?: i64,
    ms?: i64,
  ): i64 {
    const c = __dateCivil(this.#time);
    return this.setParts(
      c[0],
      c[1],
      c[2],
      hours,
      minutes ?? c[5],
      seconds ?? c[6],
      ms ?? c[7],
    );
  }

  setUTCMinutes(this: Mut<this>, minutes: i64, seconds?: i64, ms?: i64): i64 {
    const c = __dateCivil(this.#time);
    return this.setParts(
      c[0],
      c[1],
      c[2],
      c[4],
      minutes,
      seconds ?? c[6],
      ms ?? c[7],
    );
  }

  setUTCSeconds(this: Mut<this>, seconds: i64, ms?: i64): i64 {
    const c = __dateCivil(this.#time);
    return this.setParts(c[0], c[1], c[2], c[4], c[5], seconds, ms ?? c[7]);
  }

  setUTCMilliseconds(this: Mut<this>, ms: i64): i64 {
    const c = __dateCivil(this.#time);
    return this.setParts(c[0], c[1], c[2], c[4], c[5], c[6], ms);
  }

  setFullYear(this: Mut<this>, year: i64, month?: i64, day?: i64): i64 {
    const c = __dateLocal(this.#time);
    return this.setLocalParts(
      year,
      month ?? c[1],
      day ?? c[2],
      c[4],
      c[5],
      c[6],
      c[7],
    );
  }

  setMonth(this: Mut<this>, month: i64, day?: i64): i64 {
    const c = __dateLocal(this.#time);
    return this.setLocalParts(c[0], month, day ?? c[2], c[4], c[5], c[6], c[7]);
  }

  setDate(this: Mut<this>, day: i64): i64 {
    const c = __dateLocal(this.#time);
    return this.setLocalParts(c[0], c[1], day, c[4], c[5], c[6], c[7]);
  }

  setHours(
    this: Mut<this>,
    hours: i64,
    minutes?: i64,
    seconds?: i64,
    ms?: i64,
  ): i64 {
    const c = __dateLocal(this.#time);
    return this.setLocalParts(
      c[0],
      c[1],
      c[2],
      hours,
      minutes ?? c[5],
      seconds ?? c[6],
      ms ?? c[7],
    );
  }

  setMinutes(this: Mut<this>, minutes: i64, seconds?: i64, ms?: i64): i64 {
    const c = __dateLocal(this.#time);
    return this.setLocalParts(
      c[0],
      c[1],
      c[2],
      c[4],
      minutes,
      seconds ?? c[6],
      ms ?? c[7],
    );
  }

  setSeconds(this: Mut<this>, seconds: i64, ms?: i64): i64 {
    const c = __dateLocal(this.#time);
    return this.setLocalParts(
      c[0],
      c[1],
      c[2],
      c[4],
      c[5],
      seconds,
      ms ?? c[7],
    );
  }

  setMilliseconds(this: Mut<this>, ms: i64): i64 {
    const c = __dateLocal(this.#time);
    return this.setLocalParts(c[0], c[1], c[2], c[4], c[5], c[6], ms);
  }

  private setLocalParts(
    this: Mut<this>,
    year: i64,
    month: i64,
    day: i64,
    hours: i64,
    minutes: i64,
    seconds: i64,
    ms: i64,
  ): i64 {
    return this.setTime(
      __dateFromLocal(
        __dateMake(year, month, day, hours, minutes, seconds, ms),
      ),
    );
  }

  private setParts(
    this: Mut<this>,
    year: i64,
    month: i64,
    day: i64,
    hours: i64,
    minutes: i64,
    seconds: i64,
    ms: i64,
  ): i64 {
    return this.setTime(
      __dateMake(year, month, day, hours, minutes, seconds, ms),
    );
  }

  // Years outside 0000 to 9999 take a sign and six digits, as ECMAScript's expanded years do.
  toISOString(): string {
    const c = __dateCivil(this.#time);
    const y = c[0];
    const year =
      y >= 0 && y <= 9999
        ? __datePad(y, 4)
        : (y < 0 ? "-" : "+") + __datePad(y < 0 ? -y : y, 6);
    return (
      year +
      "-" +
      __datePad(c[1] + 1, 2) +
      "-" +
      __datePad(c[2], 2) +
      "T" +
      __datePad(c[4], 2) +
      ":" +
      __datePad(c[5], 2) +
      ":" +
      __datePad(c[6], 2) +
      "." +
      __datePad(c[7], 3) +
      "Z"
    );
  }

  toJSON(): string {
    return this.toISOString();
  }

  // en-US's forms, as "12/8/2026, 3:04:05 PM", in local time or the IANA zone timeZone names; any
  // other locale falls back to en-US, as in a Node built with small-icu. A zone that is no IANA
  // zone panics.
  toLocaleString(_locales?: string, options?: { timeZone?: string }): string {
    const c = __dateZoned(this.#time, options?.timeZone);
    return __dateLocaleDay(c) + ", " + __dateLocaleTime(c);
  }

  toLocaleDateString(
    locales?: string | string[],
    options?: __dateFormatOptions,
  ): string {
    const gb = __dateEnglishLocale(locales);
    const given: __dateFormatOptions = options ?? {};
    if (given.timeStyle !== undefined)
      panic("Date.prototype.toLocaleDateString can't take timeStyle");
    __dateTimeCheck(given);
    return __dateTimeFormat(this.#time, gb, given, true);
  }

  toLocaleTimeString(
    _locales?: string,
    options?: { timeZone?: string },
  ): string {
    return __dateLocaleTime(__dateZoned(this.#time, options?.timeZone));
  }

  // The IMF-fixdate HTTP writes, with a year past four digits or before zero written as
  // ECMAScript's toUTCString writes it.
  toUTCString(): string {
    const c = __dateCivil(this.#time);
    const y = c[0];
    return (
      __dateDays[c[3] as usize] +
      ", " +
      __datePad(c[2], 2) +
      " " +
      __dateMonths[c[1] as usize] +
      " " +
      (y < 0 ? "-" : "") +
      __datePad(y < 0 ? -y : y, 4) +
      " " +
      __datePad(c[4], 2) +
      ":" +
      __datePad(c[5], 2) +
      ":" +
      __datePad(c[6], 2) +
      " GMT"
    );
  }
}

// ECMAScript's MakeDate(MakeDay(year, month, day), MakeTime(...)) in integers: the month carried
// into the year, then the day and each time part added however far past its range it is.
function __dateMake(
  year: i64,
  month: i64,
  day: i64,
  hours: i64,
  minutes: i64,
  seconds: i64,
  ms: i64,
): i64 {
  const m = ((month % 12) + 12) % 12;
  let y = year + (month - m) / 12;
  // Howard Hinnant's days_from_civil: the day count from 1970-01-01 of the month's first day.
  if (m < 2) y -= 1;
  const era = (y >= 0 ? y : y - 399) / 400;
  const yoe = y - era * 400;
  const doy = (153 * (m >= 2 ? m - 2 : m + 10) + 2) / 5;
  const days =
    era * 146097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719468 + day - 1;
  return (
    days * 86400000 + hours * 3600000 + minutes * 60000 + seconds * 1000 + ms
  );
}

// A year as Date's constructor and Date.UTC read one, 0 to 99 in the 1900s.
function __dateYear(year: i64): i64 {
  return year >= 0 && year <= 99 ? 1900 + year : year;
}

// The host's local time minus UTC in milliseconds at a time.
function __dateLocalOffset(ms: i64): i64 {
  const seconds = (ms - (((ms % 1000) + 1000) % 1000)) / 1000;
  return 1000 * unsafe { fsh_rt_utc_offset(seconds) };
}

function __dateLocal(ms: i64): [i64, i64, i64, i64, i64, i64, i64, i64] {
  return __dateCivil(ms + __dateLocalOffset(ms));
}

// Whether a zone name is UTC (handled directly without consulting zoneinfo).
function __dateIsUtc(zone: string | undefined): boolean {
  if (zone === undefined) return false;
  const z = zone.toLowerCase();
  return z === "utc" || z === "etc/utc" || z === "gmt" || z === "etc/gmt";
}

// Offset from UTC in milliseconds in local time or in the IANA zone named.
function __dateOffsetMs(ms: i64, zone: string | undefined): i64 {
  if (zone === undefined) return __dateLocalOffset(ms);
  if (__dateIsUtc(zone)) return 0;
  return __dateZoneOffset(zone, ms);
}

// A time's parts in local time, or in the IANA zone named.
function __dateZoned(
  ms: i64,
  zone: string | undefined,
): [i64, i64, i64, i64, i64, i64, i64, i64] {
  return __dateCivil(ms + __dateOffsetMs(ms, zone));
}

type __dateFormatOptions = {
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

const __dateFullDays: string[] = [
  "Sunday",
  "Monday",
  "Tuesday",
  "Wednesday",
  "Thursday",
  "Friday",
  "Saturday",
];
const __dateNarrowDays: string[] = ["S", "M", "T", "W", "T", "F", "S"];
const __dateFullMonths: string[] = [
  "January",
  "February",
  "March",
  "April",
  "May",
  "June",
  "July",
  "August",
  "September",
  "October",
  "November",
  "December",
];
const __dateNarrowMonths: string[] = [
  "J",
  "F",
  "M",
  "A",
  "M",
  "J",
  "J",
  "A",
  "S",
  "O",
  "N",
  "D",
];

// Validates an English locale tag for Intl.DateTimeFormat and toLocaleDateString.
// Returns true for en-GB (DMY, 24-hour default) and false for en / en-US / default.
function __dateEnglishLocale(
  locales: Ref<string | string[] | undefined>,
): boolean {
  let tag: string;
  if (typeof locales === "string") tag = locales.clone();
  else if (locales !== undefined && locales.length > 0) tag = locales[0]!.clone();
  else return false;
  const t = tag.toLowerCase().replace("_", "-");
  if (t === "en" || t === "en-us") return false;
  if (t === "en-gb") return true;
  panic(
    `Intl.DateTimeFormat formats English only, "en", "en-US" or "en-GB"; "${tag}" isn't supported`,
  );
}

function __dateCheckOption(
  name: string,
  value: string | undefined,
  allowed: Ref<string[]>,
): void {
  if (value === undefined) return;
  for (const a of allowed) {
    if (value === a) return;
  }
  panic(
    `Intl.DateTimeFormat's ${name} must be ${allowed.join(", ")}, not "${value}"`,
  );
}

function __dateTimeCheck(options: Ref<__dateFormatOptions>): void {
  __dateCheckOption("weekday", options.weekday, ["narrow", "short", "long"]);
  __dateCheckOption("year", options.year, ["numeric", "2-digit"]);
  __dateCheckOption("month", options.month, [
    "numeric",
    "2-digit",
    "narrow",
    "short",
    "long",
  ]);
  __dateCheckOption("day", options.day, ["numeric", "2-digit"]);
  __dateCheckOption("hour", options.hour, ["numeric", "2-digit"]);
  __dateCheckOption("minute", options.minute, ["numeric", "2-digit"]);
  __dateCheckOption("second", options.second, ["numeric", "2-digit"]);
  __dateCheckOption("dateStyle", options.dateStyle, [
    "full",
    "long",
    "medium",
    "short",
  ]);
  __dateCheckOption("timeStyle", options.timeStyle, [
    "full",
    "long",
    "medium",
    "short",
  ]);
  const hasStyle =
    options.dateStyle !== undefined || options.timeStyle !== undefined;
  const hasField =
    options.weekday !== undefined ||
    options.year !== undefined ||
    options.month !== undefined ||
    options.day !== undefined ||
    options.hour !== undefined ||
    options.minute !== undefined ||
    options.second !== undefined;
  if (hasStyle && hasField)
    panic(
      "Intl.DateTimeFormat's dateStyle and timeStyle can't be used with individual date or time fields",
    );
  if (options.timeZone !== undefined && !__dateIsUtc(options.timeZone)) {
    __dateZoneOffset(options.timeZone, 0);
  }
}

function __dateGmtOffset(offsetMs: i64, longForm: boolean): string {
  if (offsetMs === 0) return "GMT";
  const sign = offsetMs < 0 ? "-" : "+";
  const absMin = (offsetMs < 0 ? -offsetMs : offsetMs) / 60000;
  const h = absMin / 60;
  const m = absMin % 60;
  if (longForm)
    return "GMT" + sign + __datePad(h, 2) + ":" + __datePad(m, 2);
  return m === 0
    ? "GMT" + sign + String(h)
    : "GMT" + sign + String(h) + ":" + __datePad(m, 2);
}

// Formats an epoch millisecond timestamp in English (en-US or en-GB) matching Bun/ICU output.
function __dateTimeFormat(
  ms: i64,
  gb: boolean,
  options: Ref<__dateFormatOptions>,
  forceDate: boolean,
): string {
  const offsetMs = __dateOffsetMs(ms, options.timeZone);
  const c = __dateCivil(ms + offsetMs);
  const year = c[0];
  const month = c[1];
  const day = c[2];
  const weekday = c[3];
  const hours = c[4];
  const minutes = c[5];
  const seconds = c[6];
  const isUtc = __dateIsUtc(options.timeZone);

  const ds = options.dateStyle;
  const ts = options.timeStyle;
  if (ds !== undefined || ts !== undefined) {
    let dateStr = "";
    if (ds !== undefined) {
      const y2 = __datePad(((year % 100) + 100) % 100, 2);
      if (ds === "full") {
        dateStr = gb
          ? __dateFullDays[weekday as usize]! +
            ", " +
            String(day) +
            " " +
            __dateFullMonths[month as usize]! +
            " " +
            String(year)
          : __dateFullDays[weekday as usize]! +
            ", " +
            __dateFullMonths[month as usize]! +
            " " +
            String(day) +
            ", " +
            String(year);
      } else if (ds === "long") {
        dateStr = gb
          ? String(day) +
            " " +
            __dateFullMonths[month as usize]! +
            " " +
            String(year)
          : __dateFullMonths[month as usize]! +
            " " +
            String(day) +
            ", " +
            String(year);
      } else if (ds === "medium") {
        dateStr = gb
          ? String(day) +
            " " +
            __dateMonths[month as usize]! +
            " " +
            String(year)
          : __dateMonths[month as usize]! +
            " " +
            String(day) +
            ", " +
            String(year);
      } else {
        dateStr = gb
          ? __datePad(day, 2) + "/" + __datePad(month + 1, 2) + "/" + String(year)
          : String(month + 1) + "/" + String(day) + "/" + y2;
      }
    }
    let timeStr = "";
    if (ts !== undefined) {
      const h12 = options.hour12 ?? !gb;
      const hVal = h12 ? (hours % 12 === 0 ? 12 : hours % 12) : hours;
      const hStr = !h12 || gb ? __datePad(hVal, 2) : String(hVal);
      const secPart = ts === "short" ? "" : ":" + __datePad(seconds, 2);
      const period = h12
        ? gb
          ? hours < 12
            ? " am"
            : " pm"
          : hours < 12
            ? " AM"
            : " PM"
        : "";
      let tzPart = "";
      if (ts === "long")
        tzPart = isUtc ? " UTC" : " " + __dateGmtOffset(offsetMs, false);
      else if (ts === "full")
        tzPart = isUtc
          ? " Coordinated Universal Time"
          : " " + __dateGmtOffset(offsetMs, true);
      timeStr = hStr + ":" + __datePad(minutes, 2) + secPart + period + tzPart;
    }
    if (dateStr.length > 0 && timeStr.length > 0) {
      return ds === "short"
        ? dateStr + ", " + timeStr
        : dateStr + " at " + timeStr;
    }
    return dateStr.length > 0 ? dateStr : timeStr;
  }

  let optWeekday = options.weekday;
  let optYear = options.year;
  let optMonth = options.month;
  let optDay = options.day;
  const optHour = options.hour;
  const optMinute = options.minute;
  const optSecond = options.second;

  const hasDate =
    optWeekday !== undefined ||
    optYear !== undefined ||
    optMonth !== undefined ||
    optDay !== undefined;
  const hasTime =
    optHour !== undefined || optMinute !== undefined || optSecond !== undefined;
  if (!hasDate && (!hasTime || forceDate)) {
    optYear = "numeric";
    optMonth = "numeric";
    optDay = "numeric";
  }

  let dateStr = "";
  const alphaMonth =
    optMonth === "long" || optMonth === "short" || optMonth === "narrow";
  if (
    optWeekday !== undefined ||
    optYear !== undefined ||
    optMonth !== undefined ||
    optDay !== undefined
  ) {
    const yStr =
      optYear === "2-digit"
        ? __datePad(((year % 100) + 100) % 100, 2)
        : optYear === "numeric"
          ? String(year)
          : "";
    const wStr =
      optWeekday === "long"
        ? __dateFullDays[weekday as usize]!
        : optWeekday === "short"
          ? __dateDays[weekday as usize]!
          : optWeekday === "narrow"
            ? __dateNarrowDays[weekday as usize]!
            : "";

    if (optMonth !== undefined) {
      if (alphaMonth) {
        const mStr =
          optMonth === "long"
            ? __dateFullMonths[month as usize]!
            : optMonth === "short"
              ? __dateMonths[month as usize]!
              : __dateNarrowMonths[month as usize]!;
        const dStr =
          optDay === "2-digit"
            ? __datePad(day, 2)
            : optDay === "numeric"
              ? String(day)
              : "";
        let core: string;
        if (dStr.length > 0 && yStr.length > 0) {
          core = gb
            ? dStr + " " + mStr + " " + yStr
            : mStr + " " + dStr + ", " + yStr;
        } else if (dStr.length > 0) {
          core = gb ? dStr + " " + mStr : mStr + " " + dStr;
        } else if (yStr.length > 0) {
          core = mStr + " " + yStr;
        } else {
          core = mStr;
        }
        if (wStr.length > 0) {
          dateStr =
            gb && yStr.length === 0 ? wStr + " " + core : wStr + ", " + core;
        } else {
          dateStr = core;
        }
      } else {
        const slashGroup = optDay !== undefined || optYear !== undefined;
        const padSlash = gb && slashGroup;
        const mStr =
          optMonth === "2-digit" || padSlash
            ? __datePad(month + 1, 2)
            : String(month + 1);
        const dStr =
          optDay === "2-digit" || (optDay === "numeric" && padSlash)
            ? __datePad(day, 2)
            : optDay === "numeric"
              ? String(day)
              : "";
        let core: string;
        if (dStr.length > 0 && yStr.length > 0) {
          core = gb
            ? dStr + "/" + mStr + "/" + yStr
            : mStr + "/" + dStr + "/" + yStr;
        } else if (dStr.length > 0) {
          core = gb ? dStr + "/" + mStr : mStr + "/" + dStr;
        } else if (yStr.length > 0) {
          core = mStr + "/" + yStr;
        } else {
          core = mStr;
        }
        if (wStr.length > 0) {
          dateStr =
            gb && yStr.length === 0 ? wStr + " " + core : wStr + ", " + core;
        } else {
          dateStr = core;
        }
      }
    } else {
      const dStr =
        optDay === "2-digit"
          ? __datePad(day, 2)
          : optDay === "numeric"
            ? String(day)
            : "";
      let parts: string[] = [];
      if (wStr.length > 0) parts.push(wStr);
      if (dStr.length > 0) parts.push(dStr);
      if (yStr.length > 0) parts.push(yStr);
      dateStr = parts.join(" ");
    }
  }

  let timeStr = "";
  if (hasTime) {
    const h12 = options.hour12 ?? !gb;
    if (optHour !== undefined) {
      const hVal = h12 ? (hours % 12 === 0 ? 12 : hours % 12) : hours;
      const padHour =
        optHour === "2-digit" ||
        (!h12 &&
          (!gb ||
            (optMinute === undefined && optSecond === undefined) ||
            optMinute === "numeric"));
      const hStr = padHour ? __datePad(hVal, 2) : String(hVal);
      let clock = hStr;
      if (optMinute !== undefined) clock += ":" + __datePad(minutes, 2);
      if (optSecond !== undefined) clock += ":" + __datePad(seconds, 2);
      const period = h12
        ? gb
          ? hours < 12
            ? " am"
            : " pm"
          : hours < 12
            ? " AM"
            : " PM"
        : "";
      timeStr = clock + period;
    } else if (optMinute !== undefined && optSecond !== undefined) {
      timeStr = __datePad(minutes, 2) + ":" + __datePad(seconds, 2);
    } else if (optMinute !== undefined) {
      timeStr = String(minutes);
    } else if (optSecond !== undefined) {
      timeStr = String(seconds);
    }
  }

  if (dateStr.length > 0 && timeStr.length > 0) {
    if (alphaMonth) return dateStr + " at " + timeStr;
    if (optYear === undefined && optMonth === undefined && optDay === undefined)
      return dateStr + " " + timeStr;
    return dateStr + ", " + timeStr;
  }
  return dateStr.length > 0 ? dateStr : timeStr;
}

// ECMAScript's UTC(t): the time a local date and time names, the earlier of the two when the
// clocks went back over it, and read with the offset from before the change when they skipped it.
function __dateFromLocal(wall: i64): i64 {
  const before = __dateLocalOffset(wall - 86400000);
  const after = __dateLocalOffset(wall + 86400000);
  const early = wall - before;
  const late = wall - after;
  const earlyFits = __dateLocalOffset(early) === before;
  if (__dateLocalOffset(late) === after && (!earlyFits || late < early))
    return late;
  return early;
}

function __dateLocaleDay(
  c: Ref<[i64, i64, i64, i64, i64, i64, i64, i64]>,
): string {
  return String(c[1] + 1) + "/" + String(c[2]) + "/" + String(c[0]);
}

function __dateLocaleTime(
  c: Ref<[i64, i64, i64, i64, i64, i64, i64, i64]>,
): string {
  const h = c[4] % 12 === 0 ? 12 : c[4] % 12;
  return (
    String(h) +
    ":" +
    __datePad(c[5], 2) +
    ":" +
    __datePad(c[6], 2) +
    (c[4] < 12 ? " AM" : " PM")
  );
}

// A time a Date can hold, or a panic where JavaScript would make an Invalid Date.
function __dateClip(time: i64): i64 {
  assert(
    time >= -8640000000000000 && time <= 8640000000000000,
    "a Date holds a time within 8640000000000000 milliseconds of 1970-01-01, so " +
      String(time) +
      " can't be one",
  );
  return time;
}

function __datePad(n: i64, width: usize): string {
  return String(n).padStart(width, "0");
}

// A time's year, month from 0, day of the month, weekday from Sunday, hours, minutes, seconds
// and milliseconds in UTC.
function __dateCivil(ms: i64): [i64, i64, i64, i64, i64, i64, i64, i64] {
  let days = ms / 86400000;
  let rest = ms % 86400000;
  if (rest < 0) {
    days -= 1;
    rest += 86400000;
  }
  // Howard Hinnant's days_from_civil, run backwards: the date of a day count from 1970-01-01.
  const z = days + 719468;
  const era = (z >= 0 ? z : z - 146096) / 146097;
  const doe = z - era * 146097;
  const yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
  const doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
  const mp = (5 * doy + 2) / 153;
  const day = doy - (153 * mp + 2) / 5 + 1;
  const month = mp < 10 ? mp + 3 : mp - 9;
  const year = yoe + era * 400 + (month <= 2 ? 1 : 0);
  // 1970-01-01 was a Thursday.
  const weekday = ((days % 7) + 11) % 7;
  const seconds = rest / 1000;
  return [
    year,
    month - 1,
    day,
    weekday,
    seconds / 3600,
    (seconds / 60) % 60,
    seconds % 60,
    rest % 1000,
  ];
}

// The time one argument to Date's constructor names: now, milliseconds, or text Date.parse reads.
function __dateValue(value: i64 | string | undefined): i64 {
  if (value === undefined) return Date.now();
  if (typeof value !== "string") return value;
  const t = Date.parse(value);
  assert(
    t !== undefined,
    "Invalid Date: '" + value + "' is neither ISO 8601 nor an HTTP date",
  );
  return t!;
}

function __dateYearOf(value: i64 | string | undefined): i64 {
  if (value === undefined) return 0;
  if (typeof value !== "string") return value;
  const year = parseInt(value);
  assert(
    year !== undefined,
    "Invalid Date: the year '" + value + "' isn't a number",
  );
  return year!;
}

// The number count digits at at write, or -1 where any isn't a digit.
function __dateDigits(text: string, at: i64, count: i64): i64 {
  if (at < 0 || at + count > (text.length as i64)) return -1;
  let n: i64 = 0;
  for (let i = at; i < at + count; i++) {
    const c = text.charCodeAt(i as usize) as i64;
    if (c < 48 || c > 57) return -1;
    n = n * 10 + c - 48;
  }
  return n;
}

function __dateMonthDays(year: i64, month: i64): i64 {
  if (month === 2)
    return year % 4 === 0 && (year % 100 !== 0 || year % 400 === 0) ? 29 : 28;
  return month === 4 || month === 6 || month === 9 || month === 11 ? 30 : 31;
}

// ECMAScript's date time string format: YYYY, YYYY-MM or YYYY-MM-DD, a year past 9999 or before 0
// as six digits with a sign, then optionally THH:mm, :ss and a fraction, and Z or +HH:mm. A date
// alone is UTC and a date and time with no offset local time, as ECMAScript reads them.
function __dateIso(text: string): i64 | undefined {
  const sign = text.slice(0, 1);
  const wide = sign === "+" || sign === "-";
  let at: i64 = wide ? 7 : 4;
  let year = __dateDigits(text, wide ? 1 : 0, wide ? 6 : 4);
  if (year < 0 || (sign === "-" && year === 0)) return undefined;
  if (sign === "-") year = -year;
  let month: i64 = 1;
  let day: i64 = 1;
  if (text.slice(at, at + 1) === "-") {
    month = __dateDigits(text, at + 1, 2);
    at += 3;
    if (text.slice(at, at + 1) === "-") {
      day = __dateDigits(text, at + 1, 2);
      at += 3;
    }
  }
  if (month < 1 || month > 12 || day < 1 || day > __dateMonthDays(year, month))
    return undefined;
  const date = __dateMake(year, month - 1, day, 0, 0, 0, 0);
  if (at === (text.length as i64)) return date;
  if (text.slice(at, at + 1) !== "T" || text.slice(at + 3, at + 4) !== ":")
    return undefined;
  const hour = __dateDigits(text, at + 1, 2);
  const minute = __dateDigits(text, at + 4, 2);
  at += 6;
  let second: i64 = 0;
  let ms: i64 = 0;
  if (text.slice(at, at + 1) === ":") {
    second = __dateDigits(text, at + 1, 2);
    at += 3;
    if (text.slice(at, at + 1) === ".") {
      // Digits past the millisecond are read and dropped, up to nanoseconds.
      const start = at + 1;
      let scale: i64 = 100;
      at = start;
      while (at - start < 9 && __dateDigits(text, at, 1) >= 0) {
        ms += __dateDigits(text, at, 1) * scale;
        scale /= 10;
        at += 1;
      }
      if (at === start) return undefined;
    }
  }
  if (
    hour < 0 ||
    hour > 24 ||
    minute < 0 ||
    minute > 59 ||
    second < 0 ||
    second > 59 ||
    (hour === 24 && minute + second + ms > 0)
  )
    return undefined;
  const wall = date + hour * 3600000 + minute * 60000 + second * 1000 + ms;
  const zone = text.slice(at);
  if (zone === "") return __dateFromLocal(wall);
  if (zone === "Z") return wall;
  const east = zone.slice(0, 1) === "+";
  const hours = __dateDigits(zone, 1, 2);
  const minutes = __dateDigits(zone, 4, 2);
  if (
    zone.length !== 6 ||
    (!east && zone.slice(0, 1) !== "-") ||
    zone.slice(3, 4) !== ":" ||
    hours < 0 ||
    hours > 23 ||
    minutes < 0 ||
    minutes > 59
  )
    return undefined;
  const offset = (hours * 60 + minutes) * 60000;
  return east ? wall - offset : wall + offset;
}

// An HTTP date, in the three forms RFC 9110 has recipients read: IMF-fixdate, as in
// "Sun, 06 Nov 1994 08:49:37 GMT", RFC 850's "Sunday, 06-Nov-94 08:49:37 GMT" and asctime's
// "Sun Nov  6 08:49:37 1994".
function __dateHttp(text: string): i64 | undefined {
  const days = "Sun,Mon,Tue,Wed,Thu,Fri,Sat".split(",");
  if (
    text.length === 29 &&
    days.includes(text.slice(0, 3)) &&
    text.slice(3, 5) === ", " &&
    text.slice(7, 8) === " " &&
    text.slice(11, 12) === " " &&
    text.slice(16, 17) === " " &&
    text.slice(25) === " GMT"
  ) {
    return __dateHttpTime(
      __dateDigits(text, 12, 4),
      text.slice(8, 11),
      __dateDigits(text, 5, 2),
      text.slice(17, 25),
    );
  }
  if (
    text.length === 24 &&
    days.includes(text.slice(0, 3)) &&
    text.slice(3, 4) === " " &&
    text.slice(7, 8) === " " &&
    text.slice(10, 11) === " " &&
    text.slice(19, 20) === " "
  ) {
    const day =
      text.slice(8, 9) === " "
        ? __dateDigits(text, 9, 1)
        : __dateDigits(text, 8, 2);
    return __dateHttpTime(
      __dateDigits(text, 20, 4),
      text.slice(4, 7),
      day,
      text.slice(11, 19),
    );
  }
  const comma = text.indexOf(", ") as i64;
  const rest = text.slice(comma + 2);
  if (
    comma < 0 ||
    !"Sunday,Monday,Tuesday,Wednesday,Thursday,Friday,Saturday"
      .split(",")
      .includes(text.slice(0, comma)) ||
    rest.length !== 22 ||
    rest.slice(2, 3) !== "-" ||
    rest.slice(6, 7) !== "-" ||
    rest.slice(9, 10) !== " " ||
    rest.slice(18) !== " GMT"
  )
    return undefined;
  const yy = __dateDigits(rest, 7, 2);
  if (yy < 0) return undefined;
  // A two-digit year more than 50 years ahead is the last one before now with those digits.
  const now = __dateCivil(Date.now())[0];
  const year = now - (now % 100) + yy;
  return __dateHttpTime(
    year > now + 50 ? year - 100 : year,
    rest.slice(3, 6),
    __dateDigits(rest, 0, 2),
    rest.slice(10, 18),
  );
}

function __dateHttpTime(
  year: i64,
  monthName: string,
  day: i64,
  clock: string,
): i64 | undefined {
  const month = "Jan,Feb,Mar,Apr,May,Jun,Jul,Aug,Sep,Oct,Nov,Dec"
    .split(",")
    .indexOf(monthName) as i64;
  const hour = __dateDigits(clock, 0, 2);
  const minute = __dateDigits(clock, 3, 2);
  const second = __dateDigits(clock, 6, 2);
  if (
    year < 0 ||
    month < 0 ||
    day < 1 ||
    day > __dateMonthDays(year, month + 1) ||
    clock.slice(2, 3) !== ":" ||
    clock.slice(5, 6) !== ":" ||
    hour < 0 ||
    hour > 23 ||
    minute < 0 ||
    minute > 59 ||
    second < 0 ||
    second > 60
  )
    return undefined;
  return __dateMake(year, month, day, hour, minute, second, 0);
}
