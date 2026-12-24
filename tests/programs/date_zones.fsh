// case: date_local_getters
// env: TZ=America/New_York
// expect: 2026 2 8 0 3 30 0 0 240
// expect: 300 19 31
// Local time reads TZ through the system's zoneinfo: 07:30Z on the day New York's clocks go forward is
// 03:30 EDT, and the epoch is the evening before in EST.
function main() {
  const d = new Date(1772955000000);
  console.log(d.getFullYear(), d.getMonth(), d.getDate(), d.getDay(), d.getHours(), d.getMinutes(), d.getSeconds(), d.getMilliseconds(), d.getTimezoneOffset());
  console.log(new Date(0).getTimezoneOffset(), new Date(0).getHours(), new Date(0).getDate());
}
// case: date_local_fields
// env: TZ=America/New_York
// expect: 2026-01-31T17:30:15.250Z
// expect: 2026-03-08T07:30:00.000Z
// expect: 2026-11-01T05:30:00.000Z
// expect: 1999-01-01T05:00:00.000Z 2027-01-01T05:00:00.000Z
// expect: 2026
// A year and month make a local date: a time the clocks skipped reads with the offset before the
// change, a repeated one is the earlier, years 0 to 99 are the 1900s, and one argument stays
// milliseconds.
function main() {
  console.log(new Date(2026, 0, 31, 12, 30, 15, 250).toISOString());
  console.log(new Date(2026, 2, 8, 2, 30).toISOString());
  console.log(new Date(2026, 10, 1, 1, 30).toISOString());
  console.log(new Date(99, 0).toISOString(), new Date(2026, 12, 1).toISOString());
  console.log(new Date(2026).getTime());
}
// case: date_local_setters
// env: TZ=America/New_York
// expect: 1772514000000 2 3
// expect: 1772604000000 2026-03-04T06:00:00.000Z
// expect: 1709186400000 2024-02-29T06:00:00.000Z
// expect: 1706680800000 2024-01-31T06:00:00.000Z
// expect: 1706686205007 2024-01-31T07:30:05.007Z
// expect: 1706686199007 1706686200000 2024-01-31T07:30:00.000Z
// The local setters carry a part past its range into the next, as the UTC ones do.
function main() {
  let d = new Date(2026, 0, 31);
  console.log(d.setMonth(1), d.getMonth(), d.getDate());
  console.log(d.setHours(25), d.toISOString());
  console.log(d.setFullYear(2024, 1, 29), d.toISOString());
  console.log(d.setDate(0), d.toISOString());
  console.log(d.setMinutes(90, 5, 7), d.toISOString());
  console.log(d.setSeconds(-1), d.setMilliseconds(1000), d.toISOString());
}
// case: date_locale_local
// env: TZ=America/New_York
// expect: 11/1/2026, 1:00:00 AM
// expect: 11/1/2026 1:00:00 AM
// expect: 7:00:00 AM 1/1/1970, 12:00:00 AM
// en-US's forms in local time, with no zone named.
function main() {
  const t = new Date(1793512800000);
  console.log(t.toLocaleString());
  console.log(t.toLocaleDateString(), t.toLocaleTimeString());
  console.log(new Date(43200000).toLocaleTimeString(), new Date(18000000).toLocaleString());
}
// case: date_locale_zones
// env: TZ=America/New_York
// expect: 11/1/2026, 11:30:00 AM
// expect: 11/1/2026, 6:00:00 AM | 11/1/2026, 6:00:00 AM
// expect: 11/1/2026 5:00:00 PM
// expect: 12/31/1969, 7:00:00 PM
// expect: 5:30:00 AM
// An IANA zone, named in any case, from the system's zoneinfo or the embedded table.
function main() {
  const t = new Date(1793512800000);
  console.log(t.toLocaleString("en-US", { timeZone: "Asia/Kolkata" }));
  console.log(t.toLocaleString("en-US", { timeZone: "UTC" }), "|", t.toLocaleString("en-US", { timeZone: "Europe/London" }));
  console.log(t.toLocaleDateString("en-US", { timeZone: "Pacific/Kiritimati" }), t.toLocaleTimeString("en-US", { timeZone: "Australia/Sydney" }));
  console.log(new Date(0).toLocaleString("en-US", { timeZone: "america/new_york" }));
  const options = { timeZone: "Asia/Kathmandu" };
  console.log(new Date(0).toLocaleTimeString("en-US", options));
}
// case: date_locale_bad_zone
// panic: Invalid time zone specified: ../../etc/passwd
// A name outside IANA's alphabet is refused before any file is read.
function main() {
  console.log(new Date(0).toLocaleString("en-US", { timeZone: "../../etc/passwd" }));
}
// case: date_locale_unknown_zone
// panic: Invalid time zone specified: Nope/Zone
function main() {
  console.log(new Date(0).toLocaleString("en-US", { timeZone: "Nope/Zone" }));
}
// case: date_zones_beside_children
// Children that share the program's output start while other tasks read time zones.
// mode: release
// expect: done
import { spawnSync } from "std:child_process";
async function format(): Promise<void> {
  for (let i = 0; i < 6000; i++) {
    const at = new Date(i * 86400000);
    at.toLocaleString("en-US", { timeZone: "Asia/Kolkata" });
    if (i % 50 === 0) await yieldNow();
  }
}
async function start(): Promise<void> {
  for (let i = 0; i < 150; i++) {
    spawnSync("true", [], { stdio: "inherit" });
    await yieldNow();
  }
}
async function main() {
  let tasks: JoinHandle<void>[] = [];
  for (let k = 0; k < 10; k++) tasks.push(spawn(format()));
  for (let k = 0; k < 2; k++) tasks.push(spawn(start()));
  while (tasks.length > 0) await tasks.pop()!;
  console.log("done");
}
