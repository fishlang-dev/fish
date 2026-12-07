
// A point in time as JavaScript's Date holds one, in milliseconds since 1970-01-01T00:00:00Z,
// read in UTC. A time JavaScript would make an Invalid Date of panics where it is made, as Fish
// panics where JavaScript throws a RangeError, so every Date can be written out.
class Date {
  #time: i64;

  constructor(ms?: i64) {
    this.#time = __dateClip(ms ?? Date.now());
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

  // The time of a UTC date and time, a month past 11 or a day past the month's end carried into
  // the next, as JavaScript's Date.UTC counts them; a year from 0 to 99 is one in the 1900s.
  static UTC(year: i64, monthIndex: i64, day?: i64, hours?: i64, minutes?: i64, seconds?: i64, ms?: i64): i64 {
    return __dateClip(__dateMake(year >= 0 && year <= 99 ? 1900 + year : year, monthIndex, day ?? 1, hours ?? 0, minutes ?? 0, seconds ?? 0, ms ?? 0));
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
