// Dates written by a pattern, imported as std:date: date-fns's format and its Unicode tokens, in
// local time with en-US's names.

const MONTHS =
  "January,February,March,April,May,June,July,August,September,October,November,December".split(
    ",",
  );
const WEEKDAYS =
  "Sunday,Monday,Tuesday,Wednesday,Thursday,Friday,Saturday".split(",");

// date written by pattern, as date-fns's format writes it: a run of one token letter is a field,
// as "yyyy-MM-dd HH:mm" is, text in single quotes is written as it is, and '' is a quote. Any other
// ASCII letter panics, where date-fns throws a RangeError, so a letter meant as text is quoted.
export function format(date: Ref<Date>, pattern: string): string {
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
    out += field(date, c, run);
    i += run;
  }
  return out;
}

function field(date: Ref<Date>, c: string, n: i64): string {
  switch (c) {
    case "y": {
      const year = date.getFullYear();
      return n === 2 ? pad(year % 100, 2) : pad(year, n);
    }
    case "M": {
      const month = date.getMonth();
      return n === 3
        ? MONTHS[month as usize].slice(0, 3)
        : n === 4
          ? MONTHS[month as usize]
          : n === 5
            ? MONTHS[month as usize].slice(0, 1)
            : pad(month + 1, n);
    }
    case "d":
      return pad(date.getDate(), n);
    case "E": {
      const day = WEEKDAYS[date.getDay() as usize];
      return n === 4
        ? day
        : n === 5
          ? day.slice(0, 1)
          : n === 6
            ? day.slice(0, 2)
            : day.slice(0, 3);
    }
    case "H":
      return pad(date.getHours(), n);
    case "h":
      return pad(date.getHours() % 12 === 0 ? 12 : date.getHours() % 12, n);
    case "m":
      return pad(date.getMinutes(), n);
    case "s":
      return pad(date.getSeconds(), n);
    case "S":
      return pad(date.getMilliseconds(), 3)
        .padEnd(n as usize, "0")
        .slice(0, n);
    case "a":
      return date.getHours() < 12 ? "AM" : "PM";
    case "X":
      return offset(-date.getTimezoneOffset(), n, true);
    case "x":
      return offset(-date.getTimezoneOffset(), n, false);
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
