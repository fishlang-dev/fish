// Date arithmetic in std:date: add/sub, startOf/endOf, differenceIn* in local time, UTC, and
// named IANA time zones, checked against date-fns semantics for month ends, leap years, and DST.
import { spawnSync } from "std:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import {
  addDays,
  addMonths,
  addWeeks,
  addYears,
  differenceInCalendarDays,
  differenceInDays,
  differenceInMonths,
  differenceInWeeks,
  differenceInYears,
  endOfDay,
  endOfMonth,
  endOfWeek,
  endOfYear,
  format,
  startOfDay,
  startOfMonth,
  startOfWeek,
  startOfYear,
  subDays,
  subMonths,
  subWeeks,
  subYears,
} from "../../src/std/modules/date.fsh";
import { same } from "./support.fsh";

function decode(bytes: Ref<u8[]>): string {
  return new TextDecoder().decode(bytes);
}

function iso(d: Ref<Date>): string {
  return d.toISOString();
}

test("addDays, subDays, addWeeks, subWeeks in UTC", () => {
  const base = new Date("2024-02-28T15:30:45.123Z");
  same(
    iso(addDays(base, 1, { timeZone: "UTC" })),
    "2024-02-29T15:30:45.123Z",
    "leap day",
  );
  same(
    iso(addDays(base, 2, { timeZone: "UTC" })),
    "2024-03-01T15:30:45.123Z",
    "past leap day",
  );
  same(
    iso(addDays(base, 0, { timeZone: "UTC" })),
    "2024-02-28T15:30:45.123Z",
    "zero days",
  );
  same(
    iso(subDays(base, 28, { timeZone: "UTC" })),
    "2024-01-31T15:30:45.123Z",
    "subDays across month",
  );
  same(
    iso(addDays(base, -59, { timeZone: "UTC" })),
    "2023-12-31T15:30:45.123Z",
    "negative addDays across year",
  );

  const nonLeap = new Date("2023-02-28T10:00:00.000Z");
  same(
    iso(addDays(nonLeap, 1, { timeZone: "UTC" })),
    "2023-03-01T10:00:00.000Z",
    "non-leap Feb 28 + 1",
  );

  same(
    iso(addWeeks(base, 2, { timeZone: "UTC" })),
    "2024-03-13T15:30:45.123Z",
    "addWeeks",
  );
  same(
    iso(subWeeks(base, 4, { timeZone: "UTC" })),
    "2024-01-31T15:30:45.123Z",
    "subWeeks",
  );
  same(
    iso(addWeeks(base, -1, { timeZone: "UTC" })),
    "2024-02-21T15:30:45.123Z",
    "negative addWeeks",
  );
});

test("addMonths, subMonths, addYears, subYears with month-end clamping and leap years", () => {
  const jan31_2024 = new Date("2024-01-31T12:34:56.789Z");
  same(
    iso(addMonths(jan31_2024, 1, { timeZone: "UTC" })),
    "2024-02-29T12:34:56.789Z",
    "Jan 31 + 1m in leap year -> Feb 29",
  );
  same(
    iso(addMonths(jan31_2024, 3, { timeZone: "UTC" })),
    "2024-04-30T12:34:56.789Z",
    "Jan 31 + 3m -> Apr 30",
  );
  same(
    iso(addMonths(jan31_2024, 13, { timeZone: "UTC" })),
    "2025-02-28T12:34:56.789Z",
    "Jan 31 2024 + 13m -> Feb 28 2025",
  );
  same(
    iso(addMonths(jan31_2024, -1, { timeZone: "UTC" })),
    "2023-12-31T12:34:56.789Z",
    "Jan 31 2024 - 1m -> Dec 31 2023",
  );
  same(
    iso(addMonths(jan31_2024, 0, { timeZone: "UTC" })),
    "2024-01-31T12:34:56.789Z",
    "zero months",
  );

  const jan31_2023 = new Date("2023-01-31T08:00:00.000Z");
  same(
    iso(addMonths(jan31_2023, 1, { timeZone: "UTC" })),
    "2023-02-28T08:00:00.000Z",
    "Jan 31 + 1m in non-leap year -> Feb 28",
  );

  const mar31_2024 = new Date("2024-03-31T23:59:59.000Z");
  same(
    iso(subMonths(mar31_2024, 1, { timeZone: "UTC" })),
    "2024-02-29T23:59:59.000Z",
    "Mar 31 - 1m in leap year -> Feb 29",
  );
  const mar31_2023 = new Date("2023-03-31T23:59:59.000Z");
  same(
    iso(subMonths(mar31_2023, 1, { timeZone: "UTC" })),
    "2023-02-28T23:59:59.000Z",
    "Mar 31 - 1m in non-leap year -> Feb 28",
  );
  const may31 = new Date("2024-05-31T00:00:00.000Z");
  same(
    iso(subMonths(may31, 1, { timeZone: "UTC" })),
    "2024-04-30T00:00:00.000Z",
    "May 31 - 1m -> Apr 30",
  );

  const feb29 = new Date("2024-02-29T18:00:00.000Z");
  same(
    iso(addYears(feb29, 1, { timeZone: "UTC" })),
    "2025-02-28T18:00:00.000Z",
    "Feb 29 2024 + 1y -> Feb 28 2025",
  );
  same(
    iso(addYears(feb29, 4, { timeZone: "UTC" })),
    "2028-02-29T18:00:00.000Z",
    "Feb 29 2024 + 4y -> Feb 29 2028",
  );
  same(
    iso(subYears(feb29, 1, { timeZone: "UTC" })),
    "2023-02-28T18:00:00.000Z",
    "Feb 29 2024 - 1y -> Feb 28 2023",
  );
  same(
    iso(subYears(feb29, 4, { timeZone: "UTC" })),
    "2020-02-29T18:00:00.000Z",
    "Feb 29 2024 - 4y -> Feb 29 2020",
  );
  const feb29_2096 = new Date("2096-02-29T00:00:00.000Z");
  same(
    iso(addYears(feb29_2096, 4, { timeZone: "UTC" })),
    "2100-02-28T00:00:00.000Z",
    "2100 is not a leap year",
  );
});

test("startOf and endOf day, week, month, year in UTC and named zones", () => {
  // 2024-03-13 is a Wednesday.
  const wed = new Date("2024-03-13T14:25:36.789Z");
  same(
    iso(startOfDay(wed, { timeZone: "UTC" })),
    "2024-03-13T00:00:00.000Z",
    "startOfDay UTC",
  );
  same(
    iso(endOfDay(wed, { timeZone: "UTC" })),
    "2024-03-13T23:59:59.999Z",
    "endOfDay UTC",
  );

  // Default weekStartsOn = 0 (Sunday): Sun Mar 10 .. Sat Mar 16.
  same(
    iso(startOfWeek(wed, { timeZone: "UTC" })),
    "2024-03-10T00:00:00.000Z",
    "startOfWeek Sunday",
  );
  same(
    iso(endOfWeek(wed, { timeZone: "UTC" })),
    "2024-03-16T23:59:59.999Z",
    "endOfWeek Sunday",
  );

  // weekStartsOn = 1 (Monday): Mon Mar 11 .. Sun Mar 17.
  same(
    iso(startOfWeek(wed, { weekStartsOn: 1, timeZone: "UTC" })),
    "2024-03-11T00:00:00.000Z",
    "startOfWeek Monday",
  );
  same(
    iso(endOfWeek(wed, { weekStartsOn: 1, timeZone: "UTC" })),
    "2024-03-17T23:59:59.999Z",
    "endOfWeek Monday",
  );

  // weekStartsOn = 4 (Thursday): Thu Mar 7 .. Wed Mar 13.
  same(
    iso(startOfWeek(wed, { weekStartsOn: 4, timeZone: "UTC" })),
    "2024-03-07T00:00:00.000Z",
    "startOfWeek Thursday",
  );
  same(
    iso(endOfWeek(wed, { weekStartsOn: 4, timeZone: "UTC" })),
    "2024-03-13T23:59:59.999Z",
    "endOfWeek Thursday",
  );

  same(
    iso(startOfMonth(wed, { timeZone: "UTC" })),
    "2024-03-01T00:00:00.000Z",
    "startOfMonth UTC",
  );
  same(
    iso(endOfMonth(wed, { timeZone: "UTC" })),
    "2024-03-31T23:59:59.999Z",
    "endOfMonth UTC",
  );
  same(
    iso(endOfMonth(new Date("2024-02-10T00:00:00Z"), { timeZone: "UTC" })),
    "2024-02-29T23:59:59.999Z",
    "endOfMonth leap Feb",
  );
  same(
    iso(endOfMonth(new Date("2023-02-10T00:00:00Z"), { timeZone: "UTC" })),
    "2023-02-28T23:59:59.999Z",
    "endOfMonth non-leap Feb",
  );

  same(
    iso(startOfYear(wed, { timeZone: "UTC" })),
    "2024-01-01T00:00:00.000Z",
    "startOfYear UTC",
  );
  same(
    iso(endOfYear(wed, { timeZone: "UTC" })),
    "2024-12-31T23:59:59.999Z",
    "endOfYear UTC",
  );

  // Zone boundary: 2025-01-01T03:00:00Z is 2024-12-31 22:00:00 EST in America/New_York.
  const nyEve = new Date("2025-01-01T03:00:00.000Z");
  same(
    iso(startOfYear(nyEve, { timeZone: "America/New_York" })),
    "2024-01-01T05:00:00.000Z",
    "startOfYear in America/New_York is 2024",
  );
  same(
    iso(endOfYear(nyEve, { timeZone: "America/New_York" })),
    "2025-01-01T04:59:59.999Z",
    "endOfYear in America/New_York",
  );
  same(
    iso(startOfMonth(nyEve, { timeZone: "America/New_York" })),
    "2024-12-01T05:00:00.000Z",
    "startOfMonth in America/New_York is Dec 2024",
  );
  same(
    iso(endOfMonth(nyEve, { timeZone: "America/New_York" })),
    "2025-01-01T04:59:59.999Z",
    "endOfMonth in America/New_York",
  );
});

test("DST spring forward and fall back in America/New_York and Europe/London", () => {
  // America/New_York 2024-03-10: 02:00 EST (-05:00) jumps to 03:00 EDT (-04:00).
  const nySpringStart = new Date("2024-03-10T05:00:00.000Z"); // 00:00 EST
  const nySpringNext = addDays(nySpringStart, 1, {
    timeZone: "America/New_York",
  });
  same(
    iso(nySpringNext),
    "2024-03-11T04:00:00.000Z",
    "NY spring forward addDays(1) is 23h later",
  );
  assert(
    nySpringNext.getTime() - nySpringStart.getTime() === 23 * 3600000,
    "23h elapsed across NY spring forward",
  );

  // Adding 1 day from 2024-03-09 02:30 EST lands in the 02:30 gap -> 03:30 EDT (07:30Z).
  const nyBeforeGap = new Date("2024-03-09T07:30:00.000Z");
  same(
    iso(addDays(nyBeforeGap, 1, { timeZone: "America/New_York" })),
    "2024-03-10T07:30:00.000Z",
    "NY spring forward gap resolves to 03:30 EDT",
  );

  // startOfDay / endOfDay on NY spring forward day: 23h - 1ms.
  const nySpringMid = new Date("2024-03-10T16:00:00.000Z");
  const nySpringDayStart = startOfDay(nySpringMid, {
    timeZone: "America/New_York",
  });
  const nySpringDayEnd = endOfDay(nySpringMid, {
    timeZone: "America/New_York",
  });
  same(iso(nySpringDayStart), "2024-03-10T05:00:00.000Z", "NY spring startOfDay");
  same(iso(nySpringDayEnd), "2024-03-11T03:59:59.999Z", "NY spring endOfDay");
  assert(
    nySpringDayEnd.getTime() - nySpringDayStart.getTime() ===
      23 * 3600000 - 1,
    "NY spring day length is 23h - 1ms",
  );

  // differenceInDays across NY spring forward counts 23h midnight-to-midnight as 1 full day.
  assert(
    differenceInDays(nySpringNext, nySpringStart, {
      timeZone: "America/New_York",
    }) === 1,
    "differenceInDays NY spring forward = 1",
  );
  assert(
    differenceInDays(nySpringStart, nySpringNext, {
      timeZone: "America/New_York",
    }) === -1,
    "differenceInDays NY spring forward reversed = -1",
  );
  assert(
    differenceInCalendarDays(nySpringNext, nySpringDayEnd, {
      timeZone: "America/New_York",
    }) === 1,
    "differenceInCalendarDays across midnight = 1",
  );
  assert(
    differenceInDays(nySpringNext, nySpringDayEnd, {
      timeZone: "America/New_York",
    }) === 0,
    "differenceInDays 1ms across midnight = 0",
  );

  // America/New_York 2024-11-03: 02:00 EDT (-04:00) falls back to 01:00 EST (-05:00).
  const nyFallStart = new Date("2024-11-03T04:00:00.000Z"); // 00:00 EDT
  const nyFallNext = addDays(nyFallStart, 1, { timeZone: "America/New_York" });
  same(
    iso(nyFallNext),
    "2024-11-04T05:00:00.000Z",
    "NY fall back addDays(1) is 25h later",
  );
  assert(
    nyFallNext.getTime() - nyFallStart.getTime() === 25 * 3600000,
    "25h elapsed across NY fall back",
  );

  const nyFallLateSameDay = new Date("2024-11-04T04:30:00.000Z"); // 2024-11-03 23:30 EST (24.5h after 00:00 EDT)
  assert(
    differenceInDays(nyFallLateSameDay, nyFallStart, {
      timeZone: "America/New_York",
    }) === 0,
    "24.5h on fall-back day is still 0 full calendar days",
  );
  assert(
    differenceInCalendarDays(nyFallLateSameDay, nyFallStart, {
      timeZone: "America/New_York",
    }) === 0,
    "same calendar day on fall-back day",
  );
  assert(
    differenceInDays(nyFallNext, nyFallStart, {
      timeZone: "America/New_York",
    }) === 1,
    "25h midnight-to-midnight on fall-back day is 1 full day",
  );

  // Europe/London 2024-03-31: 01:00 GMT (+00:00) -> 02:00 BST (+01:00).
  const lonSpringStart = new Date("2024-03-31T00:00:00.000Z");
  const lonSpringNext = addDays(lonSpringStart, 1, {
    timeZone: "Europe/London",
  });
  same(
    iso(lonSpringNext),
    "2024-03-31T23:00:00.000Z",
    "London spring forward addDays(1) is 23h later",
  );
  assert(
    differenceInDays(lonSpringNext, lonSpringStart, {
      timeZone: "Europe/London",
    }) === 1,
    "London spring forward differenceInDays = 1",
  );

  // Europe/London 2024-10-27: 02:00 BST (+01:00) -> 01:00 GMT (+00:00).
  const lonFallStart = new Date("2024-10-26T23:00:00.000Z"); // 2024-10-27 00:00 BST
  const lonFallNext = addDays(lonFallStart, 1, { timeZone: "Europe/London" });
  same(
    iso(lonFallNext),
    "2024-10-28T00:00:00.000Z",
    "London fall back addDays(1) is 25h later",
  );
  assert(
    differenceInDays(lonFallNext, lonFallStart, {
      timeZone: "Europe/London",
    }) === 1,
    "London fall back differenceInDays = 1",
  );

  // format with timeZone option
  same(
    format(nyFallStart, "yyyy-MM-dd HH:mm XXX", {
      timeZone: "America/New_York",
    }),
    "2024-11-03 00:00 -04:00",
    "format in America/New_York EDT",
  );
  same(
    format(nyFallNext, "yyyy-MM-dd HH:mm XXX", {
      timeZone: "America/New_York",
    }),
    "2024-11-04 00:00 -05:00",
    "format in America/New_York EST",
  );
  same(
    format(nyFallStart, "yyyy-MM-dd HH:mm X", { timeZone: "UTC" }),
    "2024-11-03 04:00 Z",
    "format in UTC",
  );

  // Positive fractional offset (Asia/Kolkata +05:30) and Southern Hemisphere DST (Australia/Sydney).
  const kolkata = new Date("2024-06-15T20:00:00.000Z"); // 2024-06-16 01:30 +05:30
  same(
    iso(startOfDay(kolkata, { timeZone: "Asia/Kolkata" })),
    "2024-06-15T18:30:00.000Z",
    "Asia/Kolkata startOfDay",
  );
  same(
    iso(endOfDay(kolkata, { timeZone: "Asia/Kolkata" })),
    "2024-06-16T18:29:59.999Z",
    "Asia/Kolkata endOfDay",
  );
  // Australia/Sydney 2024-04-07 falls back from AEDT (+11:00) to AEST (+10:00) at 03:00 -> 02:00.
  const sydFallStart = new Date("2024-04-06T13:00:00.000Z"); // 2024-04-07 00:00 AEDT
  const sydFallNext = addDays(sydFallStart, 1, {
    timeZone: "Australia/Sydney",
  });
  same(
    iso(sydFallNext),
    "2024-04-07T14:00:00.000Z",
    "Sydney fall back addDays(1) is 25h later",
  );
  assert(
    differenceInDays(sydFallNext, sydFallStart, {
      timeZone: "Australia/Sydney",
    }) === 1,
    "Sydney fall back differenceInDays = 1",
  );
});

test("differenceInWeeks, differenceInMonths, differenceInYears match date-fns", () => {
  const utc = "UTC";

  // differenceInWeeks truncates toward zero.
  assert(
    differenceInWeeks(
      new Date("2024-03-14T00:00:00Z"),
      new Date("2024-03-01T00:00:00Z"),
      { timeZone: utc },
    ) === 1,
    "13 days -> 1 week",
  );
  assert(
    differenceInWeeks(
      new Date("2024-03-01T00:00:00Z"),
      new Date("2024-03-14T00:00:00Z"),
      { timeZone: utc },
    ) === -1,
    "-13 days -> -1 week",
  );
  assert(
    differenceInWeeks(
      new Date("2024-03-15T00:00:00Z"),
      new Date("2024-03-01T00:00:00Z"),
      { timeZone: utc },
    ) === 2,
    "14 days -> 2 weeks",
  );
  assert(
    differenceInWeeks(
      new Date("2024-03-01T00:00:00Z"),
      new Date("2024-03-15T00:00:00Z"),
      { timeZone: utc },
    ) === -2,
    "-14 days -> -2 weeks",
  );

  // differenceInMonths: month-end semantics matching date-fns.
  assert(
    differenceInMonths(
      new Date("2024-02-29T00:00:00Z"),
      new Date("2024-01-31T00:00:00Z"),
      { timeZone: utc },
    ) === 1,
    "Feb 29 2024 - Jan 31 2024 = 1 month",
  );
  assert(
    differenceInMonths(
      new Date("2023-02-28T00:00:00Z"),
      new Date("2023-01-31T00:00:00Z"),
      { timeZone: utc },
    ) === 1,
    "Feb 28 2023 - Jan 31 2023 = 1 month",
  );
  assert(
    differenceInMonths(
      new Date("2023-04-30T00:00:00Z"),
      new Date("2023-03-31T00:00:00Z"),
      { timeZone: utc },
    ) === 1,
    "Apr 30 - Mar 31 = 1 month",
  );
  assert(
    differenceInMonths(
      new Date("2023-04-30T00:00:00Z"),
      new Date("2023-01-31T00:00:00Z"),
      { timeZone: utc },
    ) === 2,
    "Apr 30 - Jan 31 = 2 months",
  );
  assert(
    differenceInMonths(
      new Date("2024-02-29T00:00:00Z"),
      new Date("2023-03-31T00:00:00Z"),
      { timeZone: utc },
    ) === 11,
    "Feb 29 2024 - Mar 31 2023 = 11 months",
  );
  assert(
    differenceInMonths(
      new Date("2023-02-28T00:00:00Z"),
      new Date("2022-03-31T00:00:00Z"),
      { timeZone: utc },
    ) === 11,
    "Feb 28 2023 - Mar 31 2022 = 11 months",
  );
  assert(
    differenceInMonths(
      new Date("2023-02-27T00:00:00Z"),
      new Date("2022-03-31T00:00:00Z"),
      { timeZone: utc },
    ) === 10,
    "Feb 27 2023 - Mar 31 2022 = 10 months",
  );
  assert(
    differenceInMonths(
      new Date("2023-01-31T00:00:00Z"),
      new Date("2023-02-28T00:00:00Z"),
      { timeZone: utc },
    ) === 0,
    "Jan 31 - Feb 28 = 0 months",
  );
  assert(
    differenceInMonths(
      new Date("2023-01-31T00:00:00Z"),
      new Date("2023-03-31T00:00:00Z"),
      { timeZone: utc },
    ) === -2,
    "Jan 31 - Mar 31 = -2 months",
  );
  assert(
    differenceInMonths(
      new Date("2024-03-31T00:00:00Z"),
      new Date("2024-01-31T00:00:00Z"),
      { timeZone: utc },
    ) === 2,
    "Mar 31 - Jan 31 = 2 months",
  );

  // differenceInYears: leap-day and sub-millisecond boundary semantics.
  assert(
    differenceInYears(
      new Date("2025-02-28T00:00:00Z"),
      new Date("2024-02-29T00:00:00Z"),
      { timeZone: utc },
    ) === 0,
    "2025-02-28 - 2024-02-29 = 0 years",
  );
  assert(
    differenceInYears(
      new Date("2025-03-01T00:00:00Z"),
      new Date("2024-02-29T00:00:00Z"),
      { timeZone: utc },
    ) === 1,
    "2025-03-01 - 2024-02-29 = 1 year",
  );
  assert(
    differenceInYears(
      new Date("2028-02-29T00:00:00Z"),
      new Date("2024-02-29T00:00:00Z"),
      { timeZone: utc },
    ) === 4,
    "2028-02-29 - 2024-02-29 = 4 years",
  );
  assert(
    differenceInYears(
      new Date("2024-02-29T00:00:00Z"),
      new Date("2025-02-28T00:00:00Z"),
      { timeZone: utc },
    ) === 0,
    "2024-02-29 - 2025-02-28 = 0 years",
  );
  assert(
    differenceInYears(
      new Date("2024-02-28T00:00:00Z"),
      new Date("2025-02-28T00:00:00Z"),
      { timeZone: utc },
    ) === -1,
    "2024-02-28 - 2025-02-28 = -1 year",
  );
  assert(
    differenceInYears(
      new Date("2025-01-01T00:00:00.000Z"),
      new Date("2024-01-01T00:00:00.001Z"),
      { timeZone: utc },
    ) === 0,
    "1ms short of 1 year = 0",
  );
  assert(
    differenceInYears(
      new Date("2025-01-01T00:00:00.001Z"),
      new Date("2024-01-01T00:00:00.001Z"),
      { timeZone: utc },
    ) === 1,
    "exact 1 year = 1",
  );
});

test("local time default under TZ and zero leaks under FISH_LEAKS=1", () => {
  const fishc = process.env.FISHC ?? "../../build/fishc";
  const src = `import {
  addDays,
  subDays,
  addWeeks,
  subWeeks,
  addMonths,
  subMonths,
  addYears,
  subYears,
  startOfDay,
  endOfDay,
  startOfWeek,
  endOfWeek,
  startOfMonth,
  endOfMonth,
  startOfYear,
  endOfYear,
  differenceInDays,
  differenceInCalendarDays,
  differenceInWeeks,
  differenceInMonths,
  differenceInYears,
  format,
} from "./date.fsh";

function main(): void {
  const spring = new Date("2024-03-10T05:00:00.000Z");
  const next = addDays(spring, 1);
  console.log(next.toISOString());
  console.log(differenceInDays(next, spring));
  console.log(differenceInCalendarDays(next, spring));
  console.log(startOfDay(next).toISOString());
  console.log(endOfDay(spring).toISOString());
  console.log(startOfWeek(next, { weekStartsOn: 1 }).toISOString());
  console.log(endOfWeek(next, { weekStartsOn: 1 }).toISOString());
  console.log(startOfMonth(next).toISOString());
  console.log(endOfMonth(next).toISOString());
  console.log(startOfYear(next).toISOString());
  console.log(endOfYear(next).toISOString());
  console.log(addMonths(new Date("2024-01-31T05:00:00.000Z"), 1).toISOString());
  console.log(subMonths(new Date("2024-03-31T04:00:00.000Z"), 1).toISOString());
  console.log(addYears(new Date("2024-02-29T05:00:00.000Z"), 1).toISOString());
  console.log(subYears(new Date("2024-02-29T05:00:00.000Z"), 1).toISOString());
  console.log(addWeeks(spring, 1).toISOString());
  console.log(subWeeks(next, 1).toISOString());
  console.log(subDays(next, 1).toISOString());
  console.log(differenceInWeeks(addWeeks(spring, 2), spring));
  console.log(differenceInMonths(new Date("2024-02-29T05:00:00.000Z"), new Date("2024-01-31T05:00:00.000Z")));
  console.log(differenceInYears(new Date("2025-03-01T05:00:00.000Z"), new Date("2024-02-29T05:00:00.000Z")));
  console.log(format(next, "yyyy-MM-dd HH:mm XXX", { timeZone: "Europe/London" }));
}
`;
  let dir = "";
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-std-date-"));
    writeFileSync(
      join(dir, "date.fsh"),
      readFileSync("../../src/std/modules/date.fsh"),
    );
    const program = join(dir, "main.fsh");
    writeFileSync(program, src);
    const out = join(dir, "main");
    const built = spawnSync(fishc, ["build", program, "-o", out]);
    assert(
      built.status === 0,
      `build failed: ${decode(built.stderr)} ${decode(built.stdout)}`,
    );
    const ran = spawnSync("env", [
      "TZ=America/New_York",
      "FISH_LEAKS=1",
      out,
    ]);
    same(decode(ran.stderr), "", "FISH_LEAKS=1 stderr");
    assert(ran.status === 0, `exited with ${ran.status ?? -1}`);
    const lines = decode(ran.stdout).trim().split("\n");
    same(lines[0]!, "2024-03-11T04:00:00.000Z", "local TZ NY addDays spring");
    same(lines[1]!, "1", "local TZ NY differenceInDays");
    same(lines[2]!, "1", "local TZ NY differenceInCalendarDays");
    same(lines[3]!, "2024-03-11T04:00:00.000Z", "local TZ NY startOfDay");
    same(lines[4]!, "2024-03-11T03:59:59.999Z", "local TZ NY endOfDay");
    same(lines[5]!, "2024-03-11T04:00:00.000Z", "local TZ NY startOfWeek Mon");
    same(lines[6]!, "2024-03-18T03:59:59.999Z", "local TZ NY endOfWeek Mon");
    same(lines[7]!, "2024-03-01T05:00:00.000Z", "local TZ NY startOfMonth");
    same(lines[8]!, "2024-04-01T03:59:59.999Z", "local TZ NY endOfMonth");
    same(lines[9]!, "2024-01-01T05:00:00.000Z", "local TZ NY startOfYear");
    same(lines[10]!, "2025-01-01T04:59:59.999Z", "local TZ NY endOfYear");
    same(lines[11]!, "2024-02-29T05:00:00.000Z", "local TZ NY addMonths clamp");
    same(lines[12]!, "2024-02-29T05:00:00.000Z", "local TZ NY subMonths clamp");
    same(lines[13]!, "2025-02-28T05:00:00.000Z", "local TZ NY addYears clamp");
    same(lines[14]!, "2023-02-28T05:00:00.000Z", "local TZ NY subYears clamp");
    same(lines[15]!, "2024-03-17T04:00:00.000Z", "local TZ NY addWeeks");
    same(lines[16]!, "2024-03-04T05:00:00.000Z", "local TZ NY subWeeks");
    same(lines[17]!, "2024-03-10T05:00:00.000Z", "local TZ NY subDays");
    same(lines[18]!, "2", "local TZ NY differenceInWeeks");
    same(lines[19]!, "1", "local TZ NY differenceInMonths");
    same(lines[20]!, "1", "local TZ NY differenceInYears");
    same(lines[21]!, "2024-03-11 04:00 Z", "named zone Europe/London");
  } catch (e) {
    assert(false, e.message);
  } finally {
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
});
