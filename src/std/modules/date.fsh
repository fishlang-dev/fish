// Dates written by a pattern and date arithmetic, imported as std:date: date-fns's format and
// calendar arithmetic in local time, UTC or a named IANA time zone.

declare function fsh_rt_utc_offset(at: i64): i64;
declare function fsh_rt_zone_offset(name: Ptr<u8>, length: i64, at: i64): i64;

const MONTHS =
  "January,February,March,April,May,June,July,August,September,October,November,December".split(
    ",",
  );
const WEEKDAYS =
  "Sunday,Monday,Tuesday,Wednesday,Thursday,Friday,Saturday".split(",");

export type DateOptions = {
  timeZone?: string;
};

export type WeekOptions = {
  weekStartsOn?: i64;
  timeZone?: string;
};

// date written by pattern, as date-fns's format writes it: a run of one token letter is a field,
// as "yyyy-MM-dd HH:mm" is, text in single quotes is written as it is, and '' is a quote. Any other
// ASCII letter panics, where date-fns throws a RangeError, so a letter meant as text is quoted.
export function format(
  date: Ref<Date>,
  pattern: string,
  options?: DateOptions,
): string {
  const ms = date.getTime();
  const offMs = resolveOffsetMs(ms, options?.timeZone);
  const parts = civilParts(ms + offMs);
  let out = "";
  let i: i64 = 0;
  const end = pattern.length as i64;
  while (i < end) {
    const c = pattern.slice(i, i + 1);
    if (c === "'") {
      let j = i + 1;
      while (
        j < end &&
        !(
          pattern.slice(j, j + 1) === "'" && pattern.slice(j + 1, j + 2) !== "'"
        )
      ) {
        out += pattern.slice(j, j + 1);
        j += pattern.slice(j, j + 2) === "''" ? 2 : 1;
      }
      // '' alone, outside a quoted run, is one quote.
      if (j === i + 1 && pattern.slice(j, j + 1) === "'") out += "'";
      i = j + 1;
      continue;
    }
    let run: i64 = 1;
    while (pattern.slice(i + run, i + run + 1) === c) run += 1;
    out += field(parts, offMs, c, run);
    i += run;
  }
  return out;
}

// Add calendar days in the target time zone, keeping wall-clock time across DST transitions.
export function addDays(
  date: Ref<Date>,
  amount: i64,
  options?: DateOptions,
): Date {
  const zone = options?.timeZone;
  const ms = date.getTime();
  const c = zonedParts(ms, zone);
  if (amount === 0) return new Date(ms);
  return new Date(
    fromZone(makeTime(c[0], c[1], c[2] + amount, c[4], c[5], c[6], c[7]), zone),
  );
}

export function subDays(
  date: Ref<Date>,
  amount: i64,
  options?: DateOptions,
): Date {
  return addDays(date, -amount, options);
}

export function addWeeks(
  date: Ref<Date>,
  amount: i64,
  options?: DateOptions,
): Date {
  return addDays(date, amount * 7, options);
}

export function subWeeks(
  date: Ref<Date>,
  amount: i64,
  options?: DateOptions,
): Date {
  return addDays(date, -amount * 7, options);
}

// Add calendar months in the target time zone, clamping the day of month to the target month's
// length (e.g. Jan 31 + 1 month -> Feb 28 or Feb 29).
export function addMonths(
  date: Ref<Date>,
  amount: i64,
  options?: DateOptions,
): Date {
  const zone = options?.timeZone;
  const ms = date.getTime();
  const c = zonedParts(ms, zone);
  if (amount === 0) return new Date(ms);
  const totalMonths = c[0] * 12 + c[1] + amount;
  const targetMonth = ((totalMonths % 12) + 12) % 12;
  const targetYear = (totalMonths - targetMonth) / 12;
  const maxDay = monthDays(targetYear, targetMonth + 1);
  const day = c[2] > maxDay ? maxDay : c[2];
  return new Date(
    fromZone(
      makeTime(targetYear, targetMonth, day, c[4], c[5], c[6], c[7]),
      zone,
    ),
  );
}

export function subMonths(
  date: Ref<Date>,
  amount: i64,
  options?: DateOptions,
): Date {
  return addMonths(date, -amount, options);
}

export function addYears(
  date: Ref<Date>,
  amount: i64,
  options?: DateOptions,
): Date {
  return addMonths(date, amount * 12, options);
}

export function subYears(
  date: Ref<Date>,
  amount: i64,
  options?: DateOptions,
): Date {
  return addMonths(date, -amount * 12, options);
}

export function startOfDay(date: Ref<Date>, options?: DateOptions): Date {
  const zone = options?.timeZone;
  const c = zonedParts(date.getTime(), zone);
  return new Date(fromZone(makeTime(c[0], c[1], c[2], 0, 0, 0, 0), zone));
}

export function endOfDay(date: Ref<Date>, options?: DateOptions): Date {
  const zone = options?.timeZone;
  const c = zonedParts(date.getTime(), zone);
  return new Date(fromZone(makeTime(c[0], c[1], c[2], 23, 59, 59, 999), zone));
}

export function startOfWeek(date: Ref<Date>, options?: WeekOptions): Date {
  const zone = options?.timeZone;
  const weekStartsOn = checkWeekStartsOn(options?.weekStartsOn ?? 0);
  const c = zonedParts(date.getTime(), zone);
  const back = (c[3] - weekStartsOn + 7) % 7;
  return new Date(
    fromZone(makeTime(c[0], c[1], c[2] - back, 0, 0, 0, 0), zone),
  );
}

export function endOfWeek(date: Ref<Date>, options?: WeekOptions): Date {
  const zone = options?.timeZone;
  const weekStartsOn = checkWeekStartsOn(options?.weekStartsOn ?? 0);
  const c = zonedParts(date.getTime(), zone);
  const back = (c[3] - weekStartsOn + 7) % 7;
  const forward = 6 - back;
  return new Date(
    fromZone(makeTime(c[0], c[1], c[2] + forward, 23, 59, 59, 999), zone),
  );
}

export function startOfMonth(date: Ref<Date>, options?: DateOptions): Date {
  const zone = options?.timeZone;
  const c = zonedParts(date.getTime(), zone);
  return new Date(fromZone(makeTime(c[0], c[1], 1, 0, 0, 0, 0), zone));
}

export function endOfMonth(date: Ref<Date>, options?: DateOptions): Date {
  const zone = options?.timeZone;
  const c = zonedParts(date.getTime(), zone);
  const lastDay = monthDays(c[0], c[1] + 1);
  return new Date(
    fromZone(makeTime(c[0], c[1], lastDay, 23, 59, 59, 999), zone),
  );
}

export function startOfYear(date: Ref<Date>, options?: DateOptions): Date {
  const zone = options?.timeZone;
  const c = zonedParts(date.getTime(), zone);
  return new Date(fromZone(makeTime(c[0], 0, 1, 0, 0, 0, 0), zone));
}

export function endOfYear(date: Ref<Date>, options?: DateOptions): Date {
  const zone = options?.timeZone;
  const c = zonedParts(date.getTime(), zone);
  return new Date(fromZone(makeTime(c[0], 11, 31, 23, 59, 59, 999), zone));
}

// Calendar days between two dates in the target time zone, ignoring time of day and DST shifts.
export function differenceInCalendarDays(
  laterDate: Ref<Date>,
  earlierDate: Ref<Date>,
  options?: DateOptions,
): i64 {
  const zone = options?.timeZone;
  const l = zonedParts(laterDate.getTime(), zone);
  const e = zonedParts(earlierDate.getTime(), zone);
  const lDay = makeTime(l[0], l[1], l[2], 0, 0, 0, 0) / 86400000;
  const eDay = makeTime(e[0], e[1], e[2], 0, 0, 0, 0) / 86400000;
  return lDay - eDay;
}

// Full day periods between two dates in the target time zone, truncated toward zero and counting
// DST transition days as one full day, matching date-fns's differenceInDays.
export function differenceInDays(
  laterDate: Ref<Date>,
  earlierDate: Ref<Date>,
  options?: DateOptions,
): i64 {
  const zone = options?.timeZone;
  const l = zonedParts(laterDate.getTime(), zone);
  const e = zonedParts(earlierDate.getTime(), zone);
  const sign = compareCivil(l, e);
  if (sign === 0) return 0;
  const lDay = makeTime(l[0], l[1], l[2], 0, 0, 0, 0) / 86400000;
  const eDay = makeTime(e[0], e[1], e[2], 0, 0, 0, 0) / 86400000;
  const rawDiff = lDay - eDay;
  const difference = rawDiff < 0 ? -rawDiff : rawDiff;
  const shiftedMs = fromZone(
    makeTime(l[0], l[1], l[2] - sign * difference, l[4], l[5], l[6], l[7]),
    zone,
  );
  const shifted = zonedParts(shiftedMs, zone);
  const isLastDayNotFull = compareCivil(shifted, e) === -sign ? 1 : 0;
  return sign * (difference - isLastDayNotFull);
}

// Full 7-day periods between two dates in the target time zone, truncated toward zero.
export function differenceInWeeks(
  laterDate: Ref<Date>,
  earlierDate: Ref<Date>,
  options?: DateOptions,
): i64 {
  return differenceInDays(laterDate, earlierDate, options) / 7;
}

// Full calendar months between two dates in the target time zone, truncated toward zero and
// matching date-fns's month-end semantics.
export function differenceInMonths(
  laterDate: Ref<Date>,
  earlierDate: Ref<Date>,
  options?: DateOptions,
): i64 {
  const zone = options?.timeZone;
  const laterMs = laterDate.getTime();
  const earlierMs = earlierDate.getTime();
  const l = zonedParts(laterMs, zone);
  const e = zonedParts(earlierMs, zone);
  const sign = compareEpoch(laterMs, earlierMs);
  if (sign === 0) return 0;
  const rawDiff = (l[0] - e[0]) * 12 + (l[1] - e[1]);
  const difference = rawDiff < 0 ? -rawDiff : rawDiff;
  if (difference < 1) return 0;

  let wy = l[0];
  let wm = l[1];
  let wd = l[2];
  // Matches date-fns's end-of-February handling before stepping back by calendar months.
  if (wm === 1 && wd > 27) {
    const bumped = civilParts(makeTime(wy, wm, 30, l[4], l[5], l[6], l[7]));
    wy = bumped[0];
    wm = bumped[1];
    wd = bumped[2];
  }
  const shiftedMs = fromZone(
    makeTime(wy, wm - sign * difference, wd, l[4], l[5], l[6], l[7]),
    zone,
  );
  let isLastMonthNotFull = compareEpoch(shiftedMs, earlierMs) === -sign;
  const laterIsMonthEnd = l[2] === monthDays(l[0], l[1] + 1);
  if (laterIsMonthEnd && difference === 1 && sign === 1) {
    isLastMonthNotFull = false;
  }
  return sign * (difference - (isLastMonthNotFull ? 1 : 0));
}

// Full calendar years between two dates in the target time zone, truncated toward zero and
// handling leap days as date-fns's differenceInYears does.
export function differenceInYears(
  laterDate: Ref<Date>,
  earlierDate: Ref<Date>,
  options?: DateOptions,
): i64 {
  const zone = options?.timeZone;
  const laterMs = laterDate.getTime();
  const earlierMs = earlierDate.getTime();
  const l = zonedParts(laterMs, zone);
  const e = zonedParts(earlierMs, zone);
  const sign = compareEpoch(laterMs, earlierMs);
  if (sign === 0) return 0;
  const rawDiff = l[0] - e[0];
  const difference = rawDiff < 0 ? -rawDiff : rawDiff;
  if (difference < 1) return 0;
  const isLastYearNotFull = compareWithinYear(l, e) === -sign ? 1 : 0;
  return sign * (difference - isLastYearNotFull);
}

function isUtcZone(zone: string | undefined): boolean {
  if (zone === undefined) return false;
  const z = zone.toLowerCase();
  return z === "utc" || z === "etc/utc" || z === "gmt" || z === "etc/gmt";
}

function localOffsetMs(ms: i64): i64 {
  const seconds = (ms - (((ms % 1000) + 1000) % 1000)) / 1000;
  return 1000 * unsafe { fsh_rt_utc_offset(seconds) };
}

function ianaOffsetMs(zone: string, ms: i64): i64 {
  const name = new TextEncoder().encode(zone);
  const at = (ms - (((ms % 1000) + 1000) % 1000)) / 1000;
  const none: i64 = 1000000000;
  const seconds =
    name.length === 0
      ? none
      : unsafe { fsh_rt_zone_offset(ptrOf(name[0]), name.length as i64, at) };
  assert(seconds !== none, "Invalid time zone specified: " + zone);
  return seconds * 1000;
}

function resolveOffsetMs(ms: i64, zone: string | undefined): i64 {
  if (zone === undefined) return localOffsetMs(ms);
  if (isUtcZone(zone)) return 0;
  return ianaOffsetMs(zone, ms);
}

function zonedParts(
  ms: i64,
  zone: string | undefined,
): [i64, i64, i64, i64, i64, i64, i64, i64] {
  return civilParts(ms + resolveOffsetMs(ms, zone));
}

// Converts a wall-clock timestamp (as epoch ms in the target zone) back to UTC epoch ms.
// On a fall-back fold picks the earlier occurrence; on a spring-forward gap uses the pre-change
// offset, matching ECMAScript Date and date-fns.
function fromZone(wall: i64, zone: string | undefined): i64 {
  if (isUtcZone(zone)) return wall;
  const before = resolveOffsetMs(wall - 86400000, zone);
  const after = resolveOffsetMs(wall + 86400000, zone);
  const early = wall - before;
  const late = wall - after;
  const earlyFits = resolveOffsetMs(early, zone) === before;
  if (resolveOffsetMs(late, zone) === after && (!earlyFits || late < early))
    return late;
  return early;
}

function makeTime(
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

function civilParts(ms: i64): [i64, i64, i64, i64, i64, i64, i64, i64] {
  let days = ms / 86400000;
  let rest = ms % 86400000;
  if (rest < 0) {
    days -= 1;
    rest += 86400000;
  }
  const z = days + 719468;
  const era = (z >= 0 ? z : z - 146096) / 146097;
  const doe = z - era * 146097;
  const yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
  const doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
  const mp = (5 * doy + 2) / 153;
  const day = doy - (153 * mp + 2) / 5 + 1;
  const month = mp < 10 ? mp + 3 : mp - 9;
  const year = yoe + era * 400 + (month <= 2 ? 1 : 0);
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

function monthDays(year: i64, month: i64): i64 {
  if (month === 2)
    return year % 4 === 0 && (year % 100 !== 0 || year % 400 === 0) ? 29 : 28;
  return month === 4 || month === 6 || month === 9 || month === 11 ? 30 : 31;
}

function checkWeekStartsOn(day: i64): i64 {
  assert(
    day >= 0 && day <= 6,
    "weekStartsOn must be between 0 (Sunday) and 6 (Saturday), not " +
      String(day),
  );
  return day;
}

function compareEpoch(a: i64, b: i64): i64 {
  if (a < b) return -1;
  if (a > b) return 1;
  return 0;
}

function compareCivil(
  a: Ref<[i64, i64, i64, i64, i64, i64, i64, i64]>,
  b: Ref<[i64, i64, i64, i64, i64, i64, i64, i64]>,
): i64 {
  if (a[0] !== b[0]) return a[0] < b[0] ? -1 : 1;
  if (a[1] !== b[1]) return a[1] < b[1] ? -1 : 1;
  if (a[2] !== b[2]) return a[2] < b[2] ? -1 : 1;
  if (a[4] !== b[4]) return a[4] < b[4] ? -1 : 1;
  if (a[5] !== b[5]) return a[5] < b[5] ? -1 : 1;
  if (a[6] !== b[6]) return a[6] < b[6] ? -1 : 1;
  if (a[7] !== b[7]) return a[7] < b[7] ? -1 : 1;
  return 0;
}

function compareWithinYear(
  a: Ref<[i64, i64, i64, i64, i64, i64, i64, i64]>,
  b: Ref<[i64, i64, i64, i64, i64, i64, i64, i64]>,
): i64 {
  if (a[1] !== b[1]) return a[1] < b[1] ? -1 : 1;
  if (a[2] !== b[2]) return a[2] < b[2] ? -1 : 1;
  if (a[4] !== b[4]) return a[4] < b[4] ? -1 : 1;
  if (a[5] !== b[5]) return a[5] < b[5] ? -1 : 1;
  if (a[6] !== b[6]) return a[6] < b[6] ? -1 : 1;
  if (a[7] !== b[7]) return a[7] < b[7] ? -1 : 1;
  return 0;
}

function field(
  parts: Ref<[i64, i64, i64, i64, i64, i64, i64, i64]>,
  offMs: i64,
  c: string,
  n: i64,
): string {
  switch (c) {
    case "y": {
      const year = parts[0];
      return n === 2 ? pad(year % 100, 2) : pad(year, n);
    }
    case "M": {
      const month = parts[1];
      return n === 3
        ? MONTHS[month as usize].slice(0, 3)
        : n === 4
          ? MONTHS[month as usize]
          : n === 5
            ? MONTHS[month as usize].slice(0, 1)
            : pad(month + 1, n);
    }
    case "d":
      return pad(parts[2], n);
    case "E": {
      const day = WEEKDAYS[parts[3] as usize];
      return n === 4
        ? day
        : n === 5
          ? day.slice(0, 1)
          : n === 6
            ? day.slice(0, 2)
            : day.slice(0, 3);
    }
    case "H":
      return pad(parts[4], n);
    case "h":
      return pad(parts[4] % 12 === 0 ? 12 : parts[4] % 12, n);
    case "m":
      return pad(parts[5], n);
    case "s":
      return pad(parts[6], n);
    case "S":
      return pad(parts[7], 3)
        .padEnd(n as usize, "0")
        .slice(0, n);
    case "a":
      return parts[4] < 12 ? "AM" : "PM";
    case "X":
      return offset(offMs / 60000, n, true);
    case "x":
      return offset(offMs / 60000, n, false);
  }
  const code = c.charCodeAt(0);
  if ((code >= 65 && code <= 90) || (code >= 97 && code <= 122))
    panic(
      "format's pattern can't hold '" +
        c +
        "' unquoted; quote text in single quotes, as in \"h 'o''clock'\"",
    );
  return c.repeat(n as usize);
}

// An offset east of UTC in minutes: X writes Z for UTC, x +00; one letter leaves out zero
// minutes, two write +HHmm and three or more +HH:mm.
function offset(minutes: i64, n: i64, zulu: boolean): string {
  if (zulu && minutes === 0) return "Z";
  const size = minutes < 0 ? -minutes : minutes;
  const sign = minutes < 0 ? "-" : "+";
  const hours = pad(size / 60, 2);
  const rest = pad(size % 60, 2);
  if (n === 1) return sign + hours + (size % 60 === 0 ? "" : rest);
  return sign + hours + (n === 2 ? "" : ":") + rest;
}

function pad(n: i64, width: i64): string {
  return n < 0
    ? "-" + String(-n).padStart(width as usize, "0")
    : String(n).padStart(width as usize, "0");
}
