// case: intl_datetimeformat_utc_styles
// expect: 3/8/2026 | 12/25/2026
// expect: 3/8/2026 | 12/25/2026
// expect: 08/03/2026 | 25/12/2026
// expect: Sunday, March 8, 2026 | Friday, December 25, 2026
// expect: March 8, 2026 | December 25, 2026
// expect: Mar 8, 2026 | Dec 25, 2026
// expect: 3/8/26 | 12/25/26
// expect: Sunday, 8 March 2026 | Friday, 25 December 2026
// expect: 8 March 2026 | 25 December 2026
// expect: 8 Mar 2026 | 25 Dec 2026
// expect: 08/03/2026 | 25/12/2026
// expect: 7:30:05 AM Coordinated Universal Time | 3:04:09 PM Coordinated Universal Time
// expect: 7:30:05 AM UTC | 3:04:09 PM UTC
// expect: 7:30:05 AM | 3:04:09 PM
// expect: 7:30 AM | 3:04 PM
// expect: 07:30:05 Coordinated Universal Time | 15:04:09 Coordinated Universal Time
// expect: 07:30:05 UTC | 15:04:09 UTC
// expect: 07:30:05 | 15:04:09
// expect: 07:30 | 15:04
// expect: Sunday, March 8, 2026 at 7:30 AM | Friday, December 25, 2026 at 3:04 PM
// expect: 3/8/26, 7:30:05 AM | 12/25/26, 3:04:09 PM
// expect: 8 Mar 2026 at 07:30 | 25 Dec 2026 at 15:04
// expect: 08/03/2026, 07:30:05 am | 25/12/2026, 03:04:09 pm
// expect: Mar 8, 2026 at 07:30 | Dec 25, 2026 at 15:04
function main(): void {
  const d1 = new Date("2026-03-08T07:30:05.123Z");
  const d2 = new Date("2026-12-25T15:04:09.000Z");
  const show = (f: Intl.DateTimeFormat): void => {
    console.log(f.format(d1), "|", f.format(d2));
  };
  show(new Intl.DateTimeFormat("en-US", { timeZone: "UTC" }));
  show(new Intl.DateTimeFormat("en", { timeZone: "UTC" }));
  show(new Intl.DateTimeFormat("en-GB", { timeZone: "UTC" }));
  show(new Intl.DateTimeFormat("en-US", { timeZone: "UTC", dateStyle: "full" }));
  show(new Intl.DateTimeFormat("en-US", { timeZone: "UTC", dateStyle: "long" }));
  show(new Intl.DateTimeFormat("en-US", { timeZone: "UTC", dateStyle: "medium" }));
  show(new Intl.DateTimeFormat("en-US", { timeZone: "UTC", dateStyle: "short" }));
  show(new Intl.DateTimeFormat("en-GB", { timeZone: "UTC", dateStyle: "full" }));
  show(new Intl.DateTimeFormat("en-GB", { timeZone: "UTC", dateStyle: "long" }));
  show(new Intl.DateTimeFormat("en-GB", { timeZone: "UTC", dateStyle: "medium" }));
  show(new Intl.DateTimeFormat("en-GB", { timeZone: "UTC", dateStyle: "short" }));
  show(new Intl.DateTimeFormat("en-US", { timeZone: "UTC", timeStyle: "full" }));
  show(new Intl.DateTimeFormat("en-US", { timeZone: "UTC", timeStyle: "long" }));
  show(new Intl.DateTimeFormat("en-US", { timeZone: "UTC", timeStyle: "medium" }));
  show(new Intl.DateTimeFormat("en-US", { timeZone: "UTC", timeStyle: "short" }));
  show(new Intl.DateTimeFormat("en-GB", { timeZone: "UTC", timeStyle: "full" }));
  show(new Intl.DateTimeFormat("en-GB", { timeZone: "UTC", timeStyle: "long" }));
  show(new Intl.DateTimeFormat("en-GB", { timeZone: "UTC", timeStyle: "medium" }));
  show(new Intl.DateTimeFormat("en-GB", { timeZone: "UTC", timeStyle: "short" }));
  show(new Intl.DateTimeFormat("en-US", { timeZone: "UTC", dateStyle: "full", timeStyle: "short" }));
  show(new Intl.DateTimeFormat("en-US", { timeZone: "UTC", dateStyle: "short", timeStyle: "medium" }));
  show(new Intl.DateTimeFormat("en-GB", { timeZone: "UTC", dateStyle: "medium", timeStyle: "short" }));
  show(new Intl.DateTimeFormat("en-GB", { timeZone: "UTC", dateStyle: "short", timeStyle: "medium", hour12: true }));
  show(new Intl.DateTimeFormat("en-US", { timeZone: "UTC", dateStyle: "medium", timeStyle: "short", hour12: false }));
}
// case: intl_datetimeformat_utc_fields
// expect: March 8, 2026 | January 1, 2026 | July 4, 2026
// expect: 8 March 2026 | 1 January 2026 | 4 July 2026
// expect: Sunday, March 8, 2026 | Thursday, January 1, 2026 | Saturday, July 4, 2026
// expect: Sunday, 8 March 2026 | Thursday, 1 January 2026 | Saturday, 4 July 2026
// expect: Sun, Mar 8 | Thu, Jan 1 | Sat, Jul 4
// expect: Sun 8 Mar | Thu 1 Jan | Sat 4 Jul
// expect: 03/08/26 | 01/01/26 | 07/04/26
// expect: 08/03/26 | 01/01/26 | 04/07/26
// expect: Mar 8, 2026 at 7:30 AM | Jan 1, 2026 at 12:00 AM | Jul 4, 2026 at 12:00 PM
// expect: 8 Mar 2026 at 7:30 | 1 Jan 2026 at 0:00 | 4 Jul 2026 at 12:00
// expect: 07:30:05 | 00:00:00 | 12:00:00
// expect: 7:30 am | 12:00 am | 12:00 pm
// expect: S, M 8 | T, J 1 | S, J 4
// expect: 30:05 | 00:00 | 00:00
function main(): void {
  const d1 = new Date("2026-03-08T07:30:05.123Z");
  const d0 = new Date("2026-01-01T00:00:00.000Z");
  const d12 = new Date("2026-07-04T12:00:00.000Z");
  const show = (f: Intl.DateTimeFormat): void => {
    console.log(f.format(d1), "|", f.format(d0), "|", f.format(d12));
  };
  show(new Intl.DateTimeFormat("en-US", { timeZone: "UTC", year: "numeric", month: "long", day: "numeric" }));
  show(new Intl.DateTimeFormat("en-GB", { timeZone: "UTC", year: "numeric", month: "long", day: "numeric" }));
  show(new Intl.DateTimeFormat("en-US", { timeZone: "UTC", weekday: "long", year: "numeric", month: "long", day: "numeric" }));
  show(new Intl.DateTimeFormat("en-GB", { timeZone: "UTC", weekday: "long", year: "numeric", month: "long", day: "numeric" }));
  show(new Intl.DateTimeFormat("en-US", { timeZone: "UTC", weekday: "short", month: "short", day: "numeric" }));
  show(new Intl.DateTimeFormat("en-GB", { timeZone: "UTC", weekday: "short", month: "short", day: "numeric" }));
  show(new Intl.DateTimeFormat("en-US", { timeZone: "UTC", year: "2-digit", month: "2-digit", day: "2-digit" }));
  show(new Intl.DateTimeFormat("en-GB", { timeZone: "UTC", year: "2-digit", month: "2-digit", day: "2-digit" }));
  show(new Intl.DateTimeFormat("en-US", { timeZone: "UTC", year: "numeric", month: "short", day: "numeric", hour: "numeric", minute: "2-digit" }));
  show(new Intl.DateTimeFormat("en-GB", { timeZone: "UTC", year: "numeric", month: "short", day: "numeric", hour: "numeric", minute: "2-digit" }));
  show(new Intl.DateTimeFormat("en-US", { timeZone: "UTC", hour: "2-digit", minute: "2-digit", second: "2-digit", hour12: false }));
  show(new Intl.DateTimeFormat("en-GB", { timeZone: "UTC", hour: "numeric", minute: "2-digit", hour12: true }));
  show(new Intl.DateTimeFormat("en-US", { timeZone: "UTC", weekday: "narrow", month: "narrow", day: "numeric" }));
  show(new Intl.DateTimeFormat("en-US", { timeZone: "UTC", minute: "2-digit", second: "2-digit" }));
}
// case: intl_datetimeformat_local_and_zones
// env: TZ=America/New_York
// expect: Mar 8, 2026 at 3:30 AM
// expect: 8 Mar 2026 at 03:30
// expect: 12/31/25, 7:00:00 PM
// expect: Mar 8, 2026 at 1:00 PM
// expect: 08/03/2026, 21:30
// expect: 1/1/1970
// expect: 01/01/1970
function main(): void {
  const d1 = new Date("2026-03-08T07:30:05.123Z");
  const d0 = new Date("2026-01-01T00:00:00.000Z");
  console.log(new Intl.DateTimeFormat("en-US", { dateStyle: "medium", timeStyle: "short" }).format(d1));
  console.log(new Intl.DateTimeFormat("en-GB", { dateStyle: "medium", timeStyle: "short" }).format(d1));
  console.log(new Intl.DateTimeFormat("en-US", { dateStyle: "short", timeStyle: "medium" }).format(d0));
  console.log(new Intl.DateTimeFormat("en-US", { timeZone: "Asia/Kolkata", dateStyle: "medium", timeStyle: "short" }).format(d1));
  console.log(new Intl.DateTimeFormat("en-GB", { timeZone: "Pacific/Kiritimati", dateStyle: "short", timeStyle: "short" }).format(d1));
  // Accepts epoch milliseconds directly, undefined locale, and locale arrays.
  console.log(new Intl.DateTimeFormat(undefined, { timeZone: "UTC" }).format(0));
  console.log(new Intl.DateTimeFormat(["en-GB", "de"], { timeZone: "UTC" }).format(0));
}
// case: intl_datetimeformat_to_locale_date_string
// env: TZ=America/New_York
// expect: 3/8/2026
// expect: 08/03/2026
// expect: Sunday, March 8, 2026
// expect: 8 March 2026
// expect: Mar 8, 2026
// expect: Mar 8, 2026
// expect: 1/1/2026, 12 AM
function main(): void {
  const d1 = new Date("2026-03-08T07:30:05.123Z");
  const d0 = new Date("2026-01-01T00:00:00.000Z");
  console.log(d1.toLocaleDateString("en-US", { timeZone: "UTC" }));
  console.log(d1.toLocaleDateString("en-GB", { timeZone: "UTC" }));
  console.log(d1.toLocaleDateString("en-US", { timeZone: "UTC", dateStyle: "full" }));
  console.log(d1.toLocaleDateString("en-GB", { timeZone: "UTC", dateStyle: "long" }));
  console.log(d1.toLocaleDateString("en-US", { timeZone: "UTC", year: "numeric", month: "short", day: "numeric" }));
  console.log(d1.toLocaleDateString("en-US", { dateStyle: "medium" }));
  console.log(d0.toLocaleDateString("en-US", { timeZone: "UTC", hour: "numeric" }));
}
// case: intl_datetimeformat_options_type
// expect: March 8, 2026
function formatDate(d: Ref<Date>, options: Intl.DateTimeFormatOptions): string {
  return new Intl.DateTimeFormat("en-US", options).format(d);
}
function main(): void {
  const d = new Date("2026-03-08T07:30:05.123Z");
  console.log(formatDate(d, { timeZone: "UTC", dateStyle: "long" }));
}
// case: intl_datetimeformat_other_locale
// panic: Intl.DateTimeFormat formats English only, "en", "en-US" or "en-GB"; "fr-FR" isn't supported
function main(): void {
  console.log(new Intl.DateTimeFormat("fr-FR").format(0));
}
// case: intl_datetimeformat_style_and_field
// panic: Intl.DateTimeFormat's dateStyle and timeStyle can't be used with individual date or time fields
function main(): void {
  console.log(new Intl.DateTimeFormat("en-US", { dateStyle: "short", year: "numeric" }).format(0));
}
// case: intl_datetimeformat_bad_option
// panic: Intl.DateTimeFormat's dateStyle must be full, long, medium, short, not "huge"
function main(): void {
  console.log(new Intl.DateTimeFormat("en-US", { dateStyle: "huge" }).format(0));
}
// case: intl_datetimeformat_to_locale_date_time_style
// panic: Date.prototype.toLocaleDateString can't take timeStyle
function main(): void {
  console.log(new Date(0).toLocaleDateString("en-US", { timeStyle: "short" }));
}
