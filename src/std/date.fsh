declare function fsh_rt_utc_offset(at: i64): i64;

// A point in time as JavaScript's Date holds one, in milliseconds since 1970-01-01T00:00:00Z,
// read in UTC or in the host's local time, as TZ and the system's zoneinfo give it. A time JavaScript would make an Invalid Date of panics where it is made, as Fish
// panics where JavaScript throws a RangeError, so every Date can be written out.
class Date {
  #time: i64;

  // One argument is milliseconds since the epoch; a year and month and any later parts are a local
  // date and time, carried and read as Date.UTC reads them.
  constructor(value?: i64, monthIndex?: i64, day?: i64, hours?: i64, minutes?: i64, seconds?: i64, ms?: i64) {
    this.#time = __dateClip(monthIndex === undefined ? value ?? Date.now() : __dateFromLocal(__dateMake(__dateYear(value ?? 0), monthIndex, day ?? 1, hours ?? 0, minutes ?? 0, seconds ?? 0, ms ?? 0)));
  }

  getTime(): i64 { return this.#time; }
  valueOf(): i64 { return this.#time; }
  equals(other: Ref<Date>): boolean { return this.#time === other.getTime(); }

  getUTCFullYear(): i64 { return __dateCivil(this.#time)[0]; }
  getUTCMonth(): i64 { return __dateCivil(this.#time)[1]; }
  getUTCDate(): i64 { return __dateCivil(this.#time)[2]; }
  getUTCDay(): i64 { return __dateCivil(this.#time)[3]; }
  getUTCHours(): i64 { return __dateCivil(this.#time)[4]; }
  getUTCMinutes(): i64 { return __dateCivil(this.#time)[5]; }
  getUTCSeconds(): i64 { return __dateCivil(this.#time)[6]; }
  getUTCMilliseconds(): i64 { return __dateCivil(this.#time)[7]; }

  getFullYear(): i64 { return __dateLocal(this.#time)[0]; }
  getMonth(): i64 { return __dateLocal(this.#time)[1]; }
  getDate(): i64 { return __dateLocal(this.#time)[2]; }
  getDay(): i64 { return __dateLocal(this.#time)[3]; }
  getHours(): i64 { return __dateLocal(this.#time)[4]; }
  getMinutes(): i64 { return __dateLocal(this.#time)[5]; }
  getSeconds(): i64 { return __dateLocal(this.#time)[6]; }
  getMilliseconds(): i64 { return __dateLocal(this.#time)[7]; }

  // UTC minus local time in whole minutes, positive west of Greenwich.
  getTimezoneOffset(): i64 { return -__dateLocalOffset(this.#time) / 60000; }

  // The time of a UTC date and time, a month past 11 or a day past the month's end carried into
  // the next, as JavaScript's Date.UTC counts them; a year from 0 to 99 is one in the 1900s.
  static UTC(year: i64, monthIndex: i64, day?: i64, hours?: i64, minutes?: i64, seconds?: i64, ms?: i64): i64 {
    return __dateClip(__dateMake(__dateYear(year), monthIndex, day ?? 1, hours ?? 0, minutes ?? 0, seconds ?? 0, ms ?? 0));
  }

  // The setters change the date in place and give its new time, as JavaScript's do; a part not
  // given keeps its value.
  setTime(this: Mut<this>, ms: i64): i64 {
    this.#time = __dateClip(ms);
    return this.#time;
  }

  setUTCFullYear(this: Mut<this>, year: i64, month?: i64, day?: i64): i64 {
    const c = __dateCivil(this.#time);
    return this.setParts(year, month ?? c[1], day ?? c[2], c[4], c[5], c[6], c[7]);
  }

  setUTCMonth(this: Mut<this>, month: i64, day?: i64): i64 {
    const c = __dateCivil(this.#time);
    return this.setParts(c[0], month, day ?? c[2], c[4], c[5], c[6], c[7]);
  }

  setUTCDate(this: Mut<this>, day: i64): i64 {
    const c = __dateCivil(this.#time);
    return this.setParts(c[0], c[1], day, c[4], c[5], c[6], c[7]);
  }

  setUTCHours(this: Mut<this>, hours: i64, minutes?: i64, seconds?: i64, ms?: i64): i64 {
    const c = __dateCivil(this.#time);
    return this.setParts(c[0], c[1], c[2], hours, minutes ?? c[5], seconds ?? c[6], ms ?? c[7]);
  }

  setUTCMinutes(this: Mut<this>, minutes: i64, seconds?: i64, ms?: i64): i64 {
    const c = __dateCivil(this.#time);
    return this.setParts(c[0], c[1], c[2], c[4], minutes, seconds ?? c[6], ms ?? c[7]);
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
    return this.setLocalParts(year, month ?? c[1], day ?? c[2], c[4], c[5], c[6], c[7]);
  }

  setMonth(this: Mut<this>, month: i64, day?: i64): i64 {
    const c = __dateLocal(this.#time);
    return this.setLocalParts(c[0], month, day ?? c[2], c[4], c[5], c[6], c[7]);
  }

  setDate(this: Mut<this>, day: i64): i64 {
    const c = __dateLocal(this.#time);
    return this.setLocalParts(c[0], c[1], day, c[4], c[5], c[6], c[7]);
  }

  setHours(this: Mut<this>, hours: i64, minutes?: i64, seconds?: i64, ms?: i64): i64 {
    const c = __dateLocal(this.#time);
    return this.setLocalParts(c[0], c[1], c[2], hours, minutes ?? c[5], seconds ?? c[6], ms ?? c[7]);
  }

  setMinutes(this: Mut<this>, minutes: i64, seconds?: i64, ms?: i64): i64 {
    const c = __dateLocal(this.#time);
    return this.setLocalParts(c[0], c[1], c[2], c[4], minutes, seconds ?? c[6], ms ?? c[7]);
  }

  setSeconds(this: Mut<this>, seconds: i64, ms?: i64): i64 {
    const c = __dateLocal(this.#time);
    return this.setLocalParts(c[0], c[1], c[2], c[4], c[5], seconds, ms ?? c[7]);
  }

  setMilliseconds(this: Mut<this>, ms: i64): i64 {
    const c = __dateLocal(this.#time);
    return this.setLocalParts(c[0], c[1], c[2], c[4], c[5], c[6], ms);
  }

  private setLocalParts(this: Mut<this>, year: i64, month: i64, day: i64, hours: i64, minutes: i64, seconds: i64, ms: i64): i64 {
    return this.setTime(__dateFromLocal(__dateMake(year, month, day, hours, minutes, seconds, ms)));
  }

  private setParts(this: Mut<this>, year: i64, month: i64, day: i64, hours: i64, minutes: i64, seconds: i64, ms: i64): i64 {
    return this.setTime(__dateMake(year, month, day, hours, minutes, seconds, ms));
  }

  // Years outside 0000 to 9999 take a sign and six digits, as ECMAScript's expanded years do.
  toISOString(): string {
    const c = __dateCivil(this.#time);
    const y = c[0];
    const year = y >= 0 && y <= 9999 ? __datePad(y, 4) : (y < 0 ? "-" : "+") + __datePad(y < 0 ? -y : y, 6);
    return year + "-" + __datePad(c[1] + 1, 2) + "-" + __datePad(c[2], 2) + "T" + __datePad(c[4], 2) + ":" + __datePad(c[5], 2) + ":" + __datePad(c[6], 2) + "." + __datePad(c[7], 3) + "Z";
  }

  toJSON(): string { return this.toISOString(); }

  // en-US's forms, as "12/8/2026, 3:04:05 PM", in local time or the IANA zone timeZone names; any
  // other locale falls back to en-US, as in a Node built with small-icu. A zone that is no IANA
  // zone panics.
  toLocaleString(_locales?: string, options?: { timeZone?: string }): string {
    const c = __dateZoned(this.#time, options?.timeZone);
    return __dateLocaleDay(c) + ", " + __dateLocaleTime(c);
  }

  toLocaleDateString(_locales?: string, options?: { timeZone?: string }): string {
    return __dateLocaleDay(__dateZoned(this.#time, options?.timeZone));
  }

  toLocaleTimeString(_locales?: string, options?: { timeZone?: string }): string {
    return __dateLocaleTime(__dateZoned(this.#time, options?.timeZone));
  }

  // The IMF-fixdate HTTP writes, with a year past four digits or before zero written as
  // ECMAScript's toUTCString writes it.
  toUTCString(): string {
    const c = __dateCivil(this.#time);
    const y = c[0];
    return "Sun,Mon,Tue,Wed,Thu,Fri,Sat".split(",")[c[3] as usize] + ", " + __datePad(c[2], 2) + " " + "Jan,Feb,Mar,Apr,May,Jun,Jul,Aug,Sep,Oct,Nov,Dec".split(",")[c[1] as usize] + " " + (y < 0 ? "-" : "") + __datePad(y < 0 ? -y : y, 4) + " " + __datePad(c[4], 2) + ":" + __datePad(c[5], 2) + ":" + __datePad(c[6], 2) + " GMT";
  }
}

// ECMAScript's MakeDate(MakeDay(year, month, day), MakeTime(...)) in integers: the month carried
// into the year, then the day and each time part added however far past its range it is.
function __dateMake(year: i64, month: i64, day: i64, hours: i64, minutes: i64, seconds: i64, ms: i64): i64 {
  const m = ((month % 12) + 12) % 12;
  let y = year + (month - m) / 12;
  // Howard Hinnant's days_from_civil: the day count from 1970-01-01 of the month's first day.
  if (m < 2) y -= 1;
  const era = (y >= 0 ? y : y - 399) / 400;
  const yoe = y - era * 400;
  const doy = (153 * (m >= 2 ? m - 2 : m + 10) + 2) / 5;
  const days = era * 146097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719468 + day - 1;
  return days * 86400000 + hours * 3600000 + minutes * 60000 + seconds * 1000 + ms;
}

// A year as Date's constructor and Date.UTC read one, 0 to 99 in the 1900s.
function __dateYear(year: i64): i64 {
  return year >= 0 && year <= 99 ? 1900 + year : year;
}

// The host's local time minus UTC in milliseconds at a time.
function __dateLocalOffset(ms: i64): i64 {
  const seconds = (ms - ((ms % 1000) + 1000) % 1000) / 1000;
  return 1000 * unsafe { fsh_rt_utc_offset(seconds) };
}

function __dateLocal(ms: i64): [i64, i64, i64, i64, i64, i64, i64, i64] {
  return __dateCivil(ms + __dateLocalOffset(ms));
}

// A time's parts in local time, or in the IANA zone named.
function __dateZoned(ms: i64, zone: string | undefined): [i64, i64, i64, i64, i64, i64, i64, i64] {
  if (zone === undefined) return __dateLocal(ms);
  return __dateCivil(ms + __dateZoneOffset(zone, ms));
}

// ECMAScript's UTC(t): the time a local date and time names, the earlier of the two when the
// clocks went back over it, and read with the offset from before the change when they skipped it.
function __dateFromLocal(wall: i64): i64 {
  const before = __dateLocalOffset(wall - 86400000);
  const after = __dateLocalOffset(wall + 86400000);
  const early = wall - before;
  const late = wall - after;
  const earlyFits = __dateLocalOffset(early) === before;
  if (__dateLocalOffset(late) === after && (!earlyFits || late < early)) return late;
  return early;
}

function __dateLocaleDay(c: Ref<[i64, i64, i64, i64, i64, i64, i64, i64]>): string {
  return String(c[1] + 1) + "/" + String(c[2]) + "/" + String(c[0]);
}

function __dateLocaleTime(c: Ref<[i64, i64, i64, i64, i64, i64, i64, i64]>): string {
  const h = c[4] % 12 === 0 ? 12 : c[4] % 12;
  return String(h) + ":" + __datePad(c[5], 2) + ":" + __datePad(c[6], 2) + (c[4] < 12 ? " AM" : " PM");
}

// A time a Date can hold, or a panic where JavaScript would make an Invalid Date.
function __dateClip(time: i64): i64 {
  assert(time >= -8640000000000000 && time <= 8640000000000000, "a Date holds a time within 8640000000000000 milliseconds of 1970-01-01, so " + String(time) + " can't be one");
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
  return [year, month - 1, day, weekday, seconds / 3600, seconds / 60 % 60, seconds % 60, rest % 1000];
}
