// case: date_parse_iso
// env: TZ=UTC
// expect: 2026-01-01T00:00:00.000Z
// expect: 2026-02-01T00:00:00.000Z
// expect: 2026-12-08T00:00:00.000Z
// expect: 2026-12-08T10:20:00.000Z
// expect: 2026-12-08T04:50:30.123Z
// expect: 2026-12-08T11:20:30.100Z
// expect: 2026-12-09T00:00:00.000Z
// expect: +275760-09-13T00:00:00.000Z
// expect: -000001-01-01T00:00:00.000Z
// expect: 2024-02-29T00:00:00.000Z
// ECMAScript's date time string format: a date alone, a time with Z or an offset, a fraction cut to
// milliseconds, 24:00 as the next day's start, and six-digit years.
function main() {
  for (const s of ["2026", "2026-02", "2026-12-08", "2026-12-08T10:20Z", "2026-12-08T10:20:30.123456789+05:30", "2026-12-08T10:20:30.1-01:00", "2026-12-08T24:00:00Z", "+275760-09-13T00:00:00.000Z", "-000001-01-01T00:00:00Z", "2024-02-29"]) {
    console.log(new Date(Date.parse(s)!).toISOString());
  }
}
// case: date_parse_local
// env: TZ=America/New_York
// expect: 2026-12-08T15:20:30.000Z
// expect: 2026-12-08T00:00:00.000Z
// A date and time without an offset is local time; a date alone is UTC.
function main() {
  console.log(new Date("2026-12-08T10:20:30").toISOString());
  console.log(new Date("2026-12-08").toISOString());
}
// case: date_parse_http
// expect: 784111777000
// expect: 784111777000
// expect: 784111777000
// expect: 785062177000
// IMF-fixdate, RFC 850 and asctime, the three forms RFC 9110 has recipients read.
function main() {
  console.log(Date.parse("Sun, 06 Nov 1994 08:49:37 GMT")!);
  console.log(Date.parse("Sunday, 06-Nov-94 08:49:37 GMT")!);
  console.log(Date.parse("Sun Nov  6 08:49:37 1994")!);
  console.log(Date.parse("Thu Nov 17 08:49:37 1994")!);
}
// case: date_parse_refused
// expect: 0
// Only those forms are read: anything else, or a date or time out of its range, is undefined.
function main() {
  const refused = ["", "hello", "2026-02-29", "2026-13-01", "2026-12-08T24:00:01Z", "2026-12-08T10:60Z", "-000000-01-01", "2026-12-08 10:00", "2026-12-08T10:20:30.Z", "2026-12-08T10:20+0530", "Sun, 6 Nov 1994 08:49:37 GMT", "Foo, 06 Nov 1994 08:49:37 GMT", "+275760-09-13T00:00:00.001Z", "12/8/2026"];
  console.log(refused.filter((s) => Date.parse(s) !== undefined).length);
}
// case: date_parse_option
// expect: none
// Date.parse gives an Option where JavaScript gives NaN.
function main() {
  const t = Date.parse("not a date");
  console.log(t === undefined ? "none" : String(t));
}
// case: date_from_text
// expect: 1796725230000 2026
// new Date(text) reads what Date.parse reads, and a year written as text is a year.
function main() {
  console.log(new Date("2026-12-08T10:20:30Z").getTime(), new Date("2026", 0).getFullYear());
}
// case: date_from_bad_text
// panic: Invalid Date: 'nope' is neither ISO 8601 nor an HTTP date
function main() {
  const d = new Date("nope");
  console.log(d.getTime());
}
// case: date_format
// env: TZ=Europe/Paris
// expect: 2026-03-05T07:08:09.045+01:00
// expect: 26 2026 3 03 Mar March M
// expect: 5 05 Thu Thu Thursday T Th
// expect: 7 07 7 AM
// expect: 0 04 045 0450
// expect: +01 +0100 +01:00 +01 +0100 +01:00
// expect: 7 o'clock '
// expect: [2026] / - :
// expect: 6:08 PM
import { format } from "std:date";
function main() {
  const d = new Date("2026-03-05T07:08:09.045");
  for (const p of ["yyyy-MM-dd'T'HH:mm:ss.SSSXXX", "yy y M MM MMM MMMM MMMMM", "d dd E EEE EEEE EEEEE EEEEEE", "h hh H a", "S SS SSS SSSS", "X XX XXX x xx xxx", "h 'o''clock' ''", "[yyyy] / - :"]) console.log(format(d, p));
  console.log(format(new Date("2026-03-05T17:08:09Z"), "h:mm a"));
}
// case: date_format_utc
// env: TZ=UTC
// expect: Z +00 Tue, 08 Dec 2026
import { format } from "std:date";
function main() {
  console.log(format(new Date("2026-12-08T00:00:00Z"), "X x EEE, dd MMM yyyy"));
}
// case: date_format_unquoted_letter
// panic: format's pattern can't hold 'Q' unquoted
import { format } from "std:date";
function main() {
  console.log(format(new Date(0), "yyyy Q"));
}
