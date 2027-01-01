// Standalone unit tests for the Fish time zone runtime (src/runtime/fish/zones.fsh):
// TZif v1/v2/v3 binary parsing, malformed/truncated input rejection, POSIX TZ footer evaluation,
// system and comptime-embedded zoneinfo lookup, TZDIR override, path traversal rejection, and
// the exported fsh_rt_zone_offset C ABI.
import { mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { fsh_rt_zone_offset } from "../../src/runtime/fish/zones.fsh";
import {
  embeddedZoneBytes,
  FSH_NO_ZONE,
  isValidZoneName,
  parsePosixTz,
  parseTzif,
  posixOffsetAt,
  resolveZoneBytes,
  tzifOffsetAt,
  tzOffsetAt,
  zoneDays,
  zoneOffset,
  zoneYear,
} from "../../src/runtime/fish/zones_core.fsh";

function pushU32BE(out: Mut<u8[]>, v: i64): void {
  out.push(((v >> 24) & 255) as u8);
  out.push(((v >> 16) & 255) as u8);
  out.push(((v >> 8) & 255) as u8);
  out.push((v & 255) as u8);
}

function pushI64BE(out: Mut<u8[]>, v: i64): void {
  const u = v as u64;
  out.push(((u >> 56) & 255) as u8);
  out.push(((u >> 48) & 255) as u8);
  out.push(((u >> 40) & 255) as u8);
  out.push(((u >> 32) & 255) as u8);
  out.push(((u >> 24) & 255) as u8);
  out.push(((u >> 16) & 255) as u8);
  out.push(((u >> 8) & 255) as u8);
  out.push((u & 255) as u8);
}

type SyntheticType = {
  utoff: i64;
  isDst: boolean;
  abbrIndex: u8;
};

type SyntheticLeap = {
  time: i64;
  correction: i64;
};

function appendTzifBlock(
  out: Mut<u8[]>,
  version: u8,
  width: i64,
  transitions: Ref<i64[]>,
  typeIndices: Ref<u8[]>,
  types: Ref<SyntheticType[]>,
  abbrs: Ref<u8[]>,
  leaps: Ref<SyntheticLeap[]>,
  isStd: Ref<u8[]>,
  isUt: Ref<u8[]>,
): void {
  // Magic "TZif"
  out.push(84);
  out.push(90);
  out.push(105);
  out.push(102);
  // Version byte
  out.push(version);
  // 15 reserved zero bytes
  for (let i: i64 = 0; i < 15; i++) out.push(0);
  // Counts: isutcnt, isstdcnt, leapcnt, timecnt, typecnt, charcnt
  pushU32BE(out, isUt.length as i64);
  pushU32BE(out, isStd.length as i64);
  pushU32BE(out, leaps.length as i64);
  pushU32BE(out, transitions.length as i64);
  pushU32BE(out, types.length as i64);
  pushU32BE(out, abbrs.length as i64);
  // Transitions
  for (const t of transitions) {
    if (width === 8) pushI64BE(out, t);
    else pushU32BE(out, t);
  }
  // Type indices
  for (const idx of typeIndices) out.push(idx);
  // ttinfo records (6 bytes each)
  for (const ti of types) {
    pushU32BE(out, ti.utoff);
    out.push(ti.isDst ? 1 : 0);
    out.push(ti.abbrIndex);
  }
  // Abbreviation strings
  for (const b of abbrs) out.push(b);
  // Leap seconds
  for (const lp of leaps) {
    if (width === 8) pushI64BE(out, lp.time);
    else pushU32BE(out, lp.time);
    pushU32BE(out, lp.correction);
  }
  // isstd and isut flags
  for (const b of isStd) out.push(b);
  for (const b of isUt) out.push(b);
}

function buildTzifV1(
  transitions: Ref<i64[]>,
  typeIndices: Ref<u8[]>,
  types: Ref<SyntheticType[]>,
  abbrs: string,
  leaps: Ref<SyntheticLeap[]>,
): u8[] {
  let out: u8[] = [];
  const abbrBytes = new TextEncoder().encode(abbrs);
  appendTzifBlock(
    out,
    0,
    4,
    transitions,
    typeIndices,
    types,
    abbrBytes,
    leaps,
    [],
    [],
  );
  return out;
}

function buildTzifV2OrV3(
  version: u8,
  transitions: Ref<i64[]>,
  typeIndices: Ref<u8[]>,
  types: Ref<SyntheticType[]>,
  abbrs: string,
  leaps: Ref<SyntheticLeap[]>,
  footer: string,
): u8[] {
  let out: u8[] = [];
  const abbrBytes = new TextEncoder().encode(abbrs);
  // Minimal v1 header counting nothing (same slim layout as embedded tzdata)
  appendTzifBlock(out, version, 4, [], [], [], [], [], [], []);
  // Full 64-bit v2/v3 block
  appendTzifBlock(
    out,
    version,
    8,
    transitions,
    typeIndices,
    types,
    abbrBytes,
    leaps,
    [],
    [],
  );
  if (footer.length > 0) {
    out.push(10); // '\n'
    for (const b of new TextEncoder().encode(footer)) out.push(b);
    out.push(10); // '\n'
  }
  return out;
}

function utcSeconds(
  year: i64,
  month: i64,
  day: i64,
  hour: i64 = 0,
  minute: i64 = 0,
  second: i64 = 0,
): i64 {
  return (
    zoneDays(year, month, day) * 86400 + hour * 3600 + minute * 60 + second
  );
}

test("civil calendar helpers handle epoch, leap years, and pre-1970 dates", () => {
  assert(zoneDays(1970, 1, 1) === 0, "1970-01-01 is day 0");
  assert(zoneDays(1969, 12, 31) === -1, "1969-12-31 is day -1");
  assert(zoneDays(2000, 2, 29) === 11016, "2000-02-29 leap day");
  assert(zoneYear(0) === 1970, "epoch is 1970");
  assert(zoneYear(-1) === 1969, "-1s is 1969");
  assert(zoneYear(utcSeconds(2050, 7, 15, 12, 0, 0)) === 2050, "2050 year");
  assert(zoneYear(utcSeconds(1900, 1, 1, 0, 0, 0)) === 1900, "1900 year");
});

test("TZif v1 binary parsing with transitions, negative offsets, and leap seconds", () => {
  const bytes = buildTzifV1(
    [1000, 2000],
    [1, 0],
    [
      { utoff: -18000, isDst: false, abbrIndex: 0 },
      { utoff: -14400, isDst: true, abbrIndex: 4 },
    ],
    "EST\0EDT\0",
    [{ time: 78796800, correction: 1 }],
  );
  const parsed = parseTzif(bytes);
  assert(parsed !== undefined, "v1 payload should parse");
  const data = parsed!;
  assert(data.version === 0, "version byte 0 for v1");
  assert(data.transitions.length === 2, "2 transitions");
  assert(data.transitions[0]! === 1000, "first transition");
  assert(data.transitions[1]! === 2000, "second transition");
  assert(data.types.length === 2, "2 ttinfo records");
  assert(data.types[0]!.utoff === -18000, "EST offset");
  assert(!data.types[0]!.isDst, "EST not DST");
  assert(data.types[1]!.utoff === -14400, "EDT offset");
  assert(data.types[1]!.isDst, "EDT is DST");
  assert(data.leaps.length === 1, "1 leap second");
  assert(data.leaps[0]!.time === 78796800, "leap time");
  assert(data.leaps[0]!.correction === 1, "leap correction");
  assert(data.footer === "", "v1 has no POSIX footer");

  // Before first transition uses type 0
  assert(tzOffsetAt(data, -500) === -18000, "before first transition");
  assert(tzOffsetAt(data, 999) === -18000, "just before first transition");
  // At and after first transition uses typeIndices[0] = 1
  assert(tzOffsetAt(data, 1000) === -14400, "at first transition");
  assert(tzOffsetAt(data, 1999) === -14400, "just before second transition");
  // At and after second transition uses typeIndices[1] = 0
  assert(tzOffsetAt(data, 2000) === -18000, "at second transition");
  assert(tzOffsetAt(data, 999999) === -18000, "after last transition");
});

test("TZif v2 and v3 binary parsing with 64-bit timestamps and POSIX footers", () => {
  const pre1970: i64 = -2208988800; // 1900-01-01T00:00:00Z
  const trans2026: i64 = utcSeconds(2026, 3, 8, 7, 0, 0);
  const v2 = buildTzifV2OrV3(
    50, // '2'
    [pre1970, trans2026],
    [0, 1],
    [
      { utoff: -18000, isDst: false, abbrIndex: 0 },
      { utoff: -14400, isDst: true, abbrIndex: 4 },
    ],
    "EST\0EDT\0",
    [{ time: 1483228800, correction: 27 }],
    "EST5EDT,M3.2.0,M11.1.0",
  );
  const parsed2 = parseTzif(v2);
  assert(parsed2 !== undefined, "v2 payload should parse");
  assert(parsed2!.version === 50, "version 2");
  assert(parsed2!.transitions[0]! === pre1970, "negative 64-bit timestamp");
  assert(
    parsed2!.leaps.length === 1 && parsed2!.leaps[0]!.correction === 27,
    "v2 leap",
  );
  assert(parsed2!.footer === "EST5EDT,M3.2.0,M11.1.0", "v2 POSIX footer");

  // Past last transition falls through to POSIX footer
  assert(
    tzOffsetAt(parsed2!, utcSeconds(2050, 1, 15, 12, 0, 0)) === -18000,
    "2050 winter EST",
  );
  assert(
    tzOffsetAt(parsed2!, utcSeconds(2050, 7, 15, 12, 0, 0)) === -14400,
    "2050 summer EDT",
  );

  // Version 3 with CET-1CEST,M3.5.0,M10.5.0/3
  const v3 = buildTzifV2OrV3(
    51, // '3'
    [],
    [],
    [{ utoff: 3600, isDst: false, abbrIndex: 0 }],
    "CET\0",
    [],
    "CET-1CEST,M3.5.0,M10.5.0/3",
  );
  const parsed3 = parseTzif(v3);
  assert(parsed3 !== undefined, "v3 payload should parse");
  assert(parsed3!.version === 51, "version 3");
  // 2026-03-29 00:59:59Z is 01:59:59 CET (+3600); 01:00:00Z springs to CEST (+7200)
  assert(
    tzOffsetAt(parsed3!, utcSeconds(2026, 3, 29, 0, 59, 59)) === 3600,
    "CET before spring forward",
  );
  assert(
    tzOffsetAt(parsed3!, utcSeconds(2026, 3, 29, 1, 0, 0)) === 7200,
    "CEST at spring forward",
  );
  // 2026-10-25 00:59:59Z is 02:59:59 CEST (+7200); 01:00:00Z falls back to CET (+3600)
  assert(
    tzOffsetAt(parsed3!, utcSeconds(2026, 10, 25, 0, 59, 59)) === 7200,
    "CEST before fall back",
  );
  assert(
    tzOffsetAt(parsed3!, utcSeconds(2026, 10, 25, 1, 0, 0)) === 3600,
    "CET at fall back",
  );
});

test("POSIX TZ parser handles fixed offsets, quoted abbrs, J/n rules, and southern hemisphere", () => {
  // Fixed UTC0
  const utc = parsePosixTz("UTC0");
  assert(utc !== undefined && !utc!.hasDst && utc!.std === 0, "UTC0");
  assert(posixOffsetAt(utc!, 1700000000) === 0, "UTC0 offset 0");

  // Quoted offset-only abbreviation like India / Nepal
  const ist = parsePosixTz("<+0530>-5:30");
  assert(ist !== undefined && !ist!.hasDst && ist!.std === 19800, "+0530");
  const npt = parsePosixTz("<+0545>-5:45");
  assert(npt !== undefined && npt!.std === 20700, "+0545");

  // Negative sign (west of UTC)
  const brt = parsePosixTz("<-03>3");
  assert(brt !== undefined && brt!.std === -10800, "-03");

  // Default US rules when DST abbr has no explicit rules
  const usDefault = parsePosixTz("EST5EDT");
  assert(usDefault !== undefined && usDefault!.hasDst, "EST5EDT default rules");
  assert(
    posixOffsetAt(usDefault!, utcSeconds(2026, 7, 1, 12, 0, 0)) === -14400,
    "EST5EDT summer",
  );
  assert(
    posixOffsetAt(usDefault!, utcSeconds(2026, 1, 1, 12, 0, 0)) === -18000,
    "EST5EDT winter",
  );

  // Southern hemisphere (Sydney: DST in Oct..Apr)
  const syd = parsePosixTz("AEST-10AEDT,M10.1.0,M4.1.0/3");
  assert(syd !== undefined && syd!.hasDst, "Sydney POSIX rule");
  assert(
    posixOffsetAt(syd!, utcSeconds(2026, 1, 15, 0, 0, 0)) === 39600,
    "Sydney Jan is AEDT (+11h)",
  );
  assert(
    posixOffsetAt(syd!, utcSeconds(2026, 7, 15, 0, 0, 0)) === 36000,
    "Sydney Jul is AEST (+10h)",
  );

  // Julian J rule (1..365, skips Feb 29) and zero-based n rule (0..365, counts Feb 29)
  const jRule = parsePosixTz("STD0DST,J60/0,J300/0");
  assert(jRule !== undefined && jRule!.hasDst, "J rule parses");
  // In leap year 2024, J60 is Mar 1 (day index 60 from Jan 1 = 0)
  assert(
    posixOffsetAt(jRule!, utcSeconds(2024, 2, 29, 23, 59, 59)) === 0,
    "J60 before Mar 1 in leap year",
  );
  assert(
    posixOffsetAt(jRule!, utcSeconds(2024, 3, 1, 0, 0, 0)) === 3600,
    "J60 at Mar 1 in leap year",
  );

  const nRule = parsePosixTz("STD0DST,59/0,300/0");
  assert(nRule !== undefined && nRule!.hasDst, "n rule parses");
  // In leap year 2024, day 59 (0-based) is Feb 29
  assert(
    posixOffsetAt(nRule!, utcSeconds(2024, 2, 29, 0, 0, 0)) === 3600,
    "n=59 is Feb 29 in leap year",
  );

  // Malformed POSIX strings rejected
  assert(parsePosixTz("") === undefined, "empty POSIX");
  assert(parsePosixTz("AB0") === undefined, "abbr too short");
  assert(parsePosixTz("<UNCLOSED0") === undefined, "unclosed angle abbr");
  assert(parsePosixTz("EST5EDT,M13.1.0,M11.1.0") === undefined, "month 13");
  assert(parsePosixTz("EST5EDT,M3.6.0,M11.1.0") === undefined, "week 6");
  assert(parsePosixTz("EST5EDT,M3.2.7,M11.1.0") === undefined, "day 7");
  assert(parsePosixTz("EST5EDT,M3.2.0,M11.1.0extra") === undefined, "trailing");
});

test("rejects truncated, malformed, and overflow-count TZif payloads", () => {
  // Empty and short payloads
  const emptyBytes: u8[] = [];
  assert(parseTzif(emptyBytes) === undefined, "empty bytes");
  assert(
    parseTzif([84, 90, 105, 102]) === undefined,
    "4-byte truncated header",
  );
  assert(
    tzifOffsetAt(emptyBytes, 0) === FSH_NO_ZONE,
    "empty returns FSH_NO_ZONE",
  );

  // Bad magic
  let badMagic: u8[] = new Array(60).fill(0 as u8);
  badMagic[0] = 84;
  badMagic[1] = 90;
  badMagic[2] = 120;
  badMagic[3] = 120;
  assert(parseTzif(badMagic) === undefined, "bad magic rejected");

  // Zero typecnt
  let zeroTypes: u8[] = new Array(44).fill(0 as u8);
  zeroTypes[0] = 84;
  zeroTypes[1] = 90;
  zeroTypes[2] = 105;
  zeroTypes[3] = 102;
  assert(parseTzif(zeroTypes) === undefined, "typecnt=0 rejected");

  // Out-of-bounds counts (overflow / DoS guards)
  let hugeTimecnt: u8[] = new Array(44).fill(0 as u8);
  hugeTimecnt[0] = 84;
  hugeTimecnt[1] = 90;
  hugeTimecnt[2] = 105;
  hugeTimecnt[3] = 102;
  hugeTimecnt[32] = 127; // timecnt > 1<<20
  hugeTimecnt[39] = 1; // typecnt = 1
  assert(parseTzif(hugeTimecnt) === undefined, "huge timecnt rejected");

  let hugeTypecnt: u8[] = new Array(44).fill(0 as u8);
  hugeTypecnt[0] = 84;
  hugeTypecnt[1] = 90;
  hugeTypecnt[2] = 105;
  hugeTypecnt[3] = 102;
  hugeTypecnt[38] = 1;
  hugeTypecnt[39] = 1; // typecnt = 257 > 256
  assert(parseTzif(hugeTypecnt) === undefined, "typecnt > 256 rejected");

  // Truncated body (claims 1 type = 6 bytes, but file ends at 44 bytes)
  let truncBody: u8[] = new Array(44).fill(0 as u8);
  truncBody[0] = 84;
  truncBody[1] = 90;
  truncBody[2] = 105;
  truncBody[3] = 102;
  truncBody[39] = 1; // typecnt = 1, needs 50 bytes
  assert(parseTzif(truncBody) === undefined, "truncated body rejected");

  // Out-of-bounds type index (index 2 when typecnt is 1)
  const badIndex = buildTzifV1(
    [1000],
    [2],
    [{ utoff: 0, isDst: false, abbrIndex: 0 }],
    "UTC\0",
    [],
  );
  assert(parseTzif(badIndex) === undefined, "type index >= typecnt rejected");

  // Truncated v2 second block
  let truncV2: u8[] = new Array(44).fill(0 as u8);
  truncV2[0] = 84;
  truncV2[1] = 90;
  truncV2[2] = 105;
  truncV2[3] = 102;
  truncV2[4] = 50; // version '2', missing second header
  assert(parseTzif(truncV2) === undefined, "v2 missing second header rejected");
});

test("real zoneinfo lookup matches expected offsets across regions, DST, pre-1970, and post-2038", () => {
  // UTC
  assert(zoneOffset("UTC", 0) === 0, "UTC at epoch");
  assert(
    zoneOffset("UTC", utcSeconds(2050, 6, 15, 0, 0, 0)) === 0,
    "UTC in 2050",
  );

  // America/New_York: EST (-18000) / EDT (-14400)
  // Spring forward 2026-03-08 02:00 EST = 07:00 UTC
  assert(
    zoneOffset("America/New_York", utcSeconds(2026, 3, 8, 6, 59, 59)) ===
      -18000,
    "NY before spring forward",
  );
  assert(
    zoneOffset("America/New_York", utcSeconds(2026, 3, 8, 7, 0, 0)) === -14400,
    "NY at spring forward",
  );
  // Fall back 2026-11-01 02:00 EDT = 06:00 UTC
  assert(
    zoneOffset("America/New_York", utcSeconds(2026, 11, 1, 5, 59, 59)) ===
      -14400,
    "NY before fall back",
  );
  assert(
    zoneOffset("America/New_York", utcSeconds(2026, 11, 1, 6, 0, 0)) === -18000,
    "NY at fall back",
  );
  // Negative / pre-1970 timestamp
  assert(zoneOffset("America/New_York", -1) === -18000, "NY 1969-12-31 EST");
  assert(
    zoneOffset("America/New_York", utcSeconds(1950, 7, 1, 12, 0, 0)) === -14400,
    "NY 1950 summer EDT",
  );
  // Post-2038 via POSIX footer
  assert(
    zoneOffset("America/New_York", utcSeconds(2050, 1, 15, 12, 0, 0)) ===
      -18000,
    "NY 2050 winter EST",
  );
  assert(
    zoneOffset("America/New_York", utcSeconds(2050, 7, 15, 12, 0, 0)) ===
      -14400,
    "NY 2050 summer EDT",
  );

  // Europe/London: GMT (0) / BST (+3600)
  assert(
    zoneOffset("Europe/London", utcSeconds(2026, 1, 15, 12, 0, 0)) === 0,
    "London winter GMT",
  );
  assert(
    zoneOffset("Europe/London", utcSeconds(2026, 7, 15, 12, 0, 0)) === 3600,
    "London summer BST",
  );
  assert(
    zoneOffset("Europe/London", utcSeconds(2050, 7, 15, 12, 0, 0)) === 3600,
    "London 2050 summer BST",
  );

  // Asia/Tokyo: JST (+32400), no DST
  assert(
    zoneOffset("Asia/Tokyo", utcSeconds(2026, 1, 15, 0, 0, 0)) === 32400,
    "Tokyo winter",
  );
  assert(
    zoneOffset("Asia/Tokyo", utcSeconds(2026, 7, 15, 0, 0, 0)) === 32400,
    "Tokyo summer",
  );

  // Australia/Sydney: AEDT (+39600) in Jan, AEST (+36000) in Jul
  assert(
    zoneOffset("Australia/Sydney", utcSeconds(2026, 1, 15, 0, 0, 0)) === 39600,
    "Sydney Jan AEDT",
  );
  assert(
    zoneOffset("Australia/Sydney", utcSeconds(2026, 7, 15, 0, 0, 0)) === 36000,
    "Sydney Jul AEST",
  );
  assert(
    zoneOffset("Australia/Sydney", utcSeconds(2050, 1, 15, 0, 0, 0)) === 39600,
    "Sydney 2050 Jan AEDT",
  );

  // Non-hour offsets: Asia/Kolkata (+5:30) and Asia/Kathmandu (+5:45)
  assert(
    zoneOffset("Asia/Kolkata", utcSeconds(2026, 11, 1, 6, 0, 0)) === 19800,
    "Kolkata +5:30",
  );
  assert(
    zoneOffset("Asia/Kathmandu", utcSeconds(2026, 11, 1, 6, 0, 0)) === 20700,
    "Kathmandu +5:45",
  );
});

test("comptime-embedded tzdata resolves zones case-insensitively and matches system files", () => {
  const nyEmb = embeddedZoneBytes("america/new_york");
  assert(nyEmb !== undefined, "embedded lookup finds america/new_york");
  assert(
    tzifOffsetAt(nyEmb!, utcSeconds(2026, 7, 15, 12, 0, 0)) === -14400,
    "embedded NY summer EDT",
  );
  assert(
    tzifOffsetAt(nyEmb!, utcSeconds(2026, 1, 15, 12, 0, 0)) === -18000,
    "embedded NY winter EST",
  );

  const tokyoEmb = embeddedZoneBytes("ASIA/TOKYO");
  assert(tokyoEmb !== undefined, "embedded lookup finds ASIA/TOKYO");
  assert(
    tzifOffsetAt(tokyoEmb!, utcSeconds(2026, 6, 1, 0, 0, 0)) === 32400,
    "embedded Tokyo +9h",
  );

  const sydneyEmb = embeddedZoneBytes("Australia/Sydney");
  assert(sydneyEmb !== undefined, "embedded lookup finds Australia/Sydney");
  assert(
    tzifOffsetAt(sydneyEmb!, utcSeconds(2026, 1, 15, 0, 0, 0)) === 39600,
    "embedded Sydney Jan AEDT",
  );

  assert(
    embeddedZoneBytes("Nope/Zone") === undefined,
    "embedded lookup rejects unknown zone",
  );
});

test("TZDIR environment variable overrides zoneinfo lookup directory", () => {
  let dir = "";
  const prev = process.env["TZDIR"];
  try {
    dir = mkdtempSync(join(tmpdir(), "fish-tzdir-"));
    const custom = buildTzifV2OrV3(
      50,
      [],
      [],
      [{ utoff: 12345, isDst: false, abbrIndex: 0 }],
      "CST\0",
      [],
      "",
    );
    writeFileSync(join(dir, "Custom_Test_Zone"), custom);
    process.env["TZDIR"] = dir;
    const resolved = resolveZoneBytes("Custom_Test_Zone");
    assert(resolved !== undefined, "TZDIR resolves custom zone");
    assert(
      zoneOffset("Custom_Test_Zone", 1700000000) === 12345,
      "TZDIR custom offset matches",
    );
  } catch (e) {
    assert(false, `unexpected IO error: ${e.message}`);
  } finally {
    if (prev === undefined) delete process.env["TZDIR"];
    else process.env["TZDIR"] = prev!;
    if (dir !== "") {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (_e) {}
    }
  }
});

test("rejects path traversal, absolute paths, NUL bytes, and invalid zone names", () => {
  assert(!isValidZoneName(""), "empty rejected");
  assert(!isValidZoneName("../etc/passwd"), "relative parent rejected");
  assert(!isValidZoneName("../../etc/passwd"), "double parent rejected");
  assert(!isValidZoneName("America/../UTC"), "embedded dotdot rejected");
  assert(!isValidZoneName("/etc/passwd"), "absolute path rejected");
  assert(
    !isValidZoneName("/usr/share/zoneinfo/UTC"),
    "absolute zoneinfo rejected",
  );
  assert(!isValidZoneName("UTC\0extra"), "NUL byte rejected");
  assert(!isValidZoneName("America/New York"), "space rejected");
  assert(!isValidZoneName("America\\New_York"), "backslash rejected");
  assert(!isValidZoneName("A".repeat(201)), "name > 200 chars rejected");
  assert(isValidZoneName("America/New_York"), "valid IANA name accepted");
  assert(isValidZoneName("Etc/GMT+5"), "Etc/GMT+5 accepted");
  assert(isValidZoneName("Etc/GMT-12"), "Etc/GMT-12 accepted");

  assert(
    zoneOffset("../etc/passwd", 0) === FSH_NO_ZONE,
    "traversal returns FSH_NO_ZONE",
  );
  assert(
    zoneOffset("/etc/passwd", 0) === FSH_NO_ZONE,
    "absolute path returns FSH_NO_ZONE",
  );
  assert(
    zoneOffset("Nope/Zone", 0) === FSH_NO_ZONE,
    "unknown zone returns FSH_NO_ZONE",
  );
});

test("fsh_rt_zone_offset C ABI matches zoneOffset and rejects invalid pointers/buffers", () => {
  const ny = new TextEncoder().encode("America/New_York");
  const summer = utcSeconds(2026, 7, 15, 12, 0, 0);
  const gotNy = unsafe {
    fsh_rt_zone_offset(ptrOf(ny[0]), ny.length as i64, summer)
  };
  assert(gotNy === -14400, "C ABI America/New_York summer EDT");

  const trav = new TextEncoder().encode("../etc/passwd");
  const gotTrav = unsafe {
    fsh_rt_zone_offset(ptrOf(trav[0]), trav.length as i64, 0)
  };
  assert(gotTrav === FSH_NO_ZONE, "C ABI rejects path traversal");

  const withNul: u8[] = [85, 84, 67, 0, 65]; // "UTC\0A"
  const gotNul = unsafe {
    fsh_rt_zone_offset(ptrOf(withNul[0]), withNul.length as i64, 0)
  };
  assert(gotNul === FSH_NO_ZONE, "C ABI rejects NUL byte");

  const gotZeroLen = unsafe { fsh_rt_zone_offset(ptrOf(ny[0]), 0, 0) };
  assert(gotZeroLen === FSH_NO_ZONE, "C ABI rejects zero length");

  const gotNegLen = unsafe { fsh_rt_zone_offset(ptrOf(ny[0]), -5, 0) };
  assert(gotNegLen === FSH_NO_ZONE, "C ABI rejects negative length");

  const gotNull = unsafe { fsh_rt_zone_offset(nullPtr<u8>(), 3, 0) };
  assert(gotNull === FSH_NO_ZONE, "C ABI rejects null pointer");
});

test("TZif v3 negative and extended transition hours and TZif v4 version byte", () => {
  // RFC 8536 TZif v3 extends POSIX transition times to -167:00:00..+167:00:00.
  const negHour = parsePosixTz("<-03>3<-02>,M3.5.0/-1,M10.5.0/26");
  assert(negHour !== undefined && negHour!.hasDst, "v3 /-1 and /26 parse");
  assert(negHour!.start.time === -3600, "start time -1h");
  assert(negHour!.end.time === 93600, "end time 26h");
  // M3.5.0 in 2026 is Sun Mar 29; local -1h = Mar 28 23:00 (-03) = Mar 29 02:00 UTC
  assert(
    posixOffsetAt(negHour!, utcSeconds(2026, 3, 29, 1, 59, 59)) === -10800,
    "before /-1 transition",
  );
  assert(
    posixOffsetAt(negHour!, utcSeconds(2026, 3, 29, 2, 0, 0)) === -7200,
    "at /-1 transition",
  );
  // M10.5.0 in 2026 is Sun Oct 25; local 26h = Oct 26 02:00 (-02) = Oct 26 04:00 UTC
  assert(
    posixOffsetAt(negHour!, utcSeconds(2026, 10, 26, 3, 59, 59)) === -7200,
    "before /26 transition",
  );
  assert(
    posixOffsetAt(negHour!, utcSeconds(2026, 10, 26, 4, 0, 0)) === -10800,
    "at /26 transition",
  );

  // Extreme RFC 8536 transition hours: /-167 and /167
  const extreme = parsePosixTz("STD0DST,M3.5.0/-167,M10.5.0/167");
  assert(extreme !== undefined && extreme!.hasDst, "v3 /-167 and /167 parse");
  assert(extreme!.start.time === -167 * 3600, "start time -167h");
  assert(extreme!.end.time === 167 * 3600, "end time +167h");
  // Mar 29 00:00Z - 167h = Mar 22 01:00Z
  assert(
    posixOffsetAt(extreme!, utcSeconds(2026, 3, 22, 0, 59, 59)) === 0,
    "before /-167 transition",
  );
  assert(
    posixOffsetAt(extreme!, utcSeconds(2026, 3, 22, 1, 0, 0)) === 3600,
    "at /-167 transition",
  );

  // TZif v4 (version byte '4' = 52)
  const v4 = buildTzifV2OrV3(
    52,
    [utcSeconds(2026, 1, 1, 0, 0, 0)],
    [0],
    [{ utoff: 7200, isDst: false, abbrIndex: 0 }],
    "EET\0",
    [],
    "EET-2EEST,M3.5.0/3,M10.5.0/4",
  );
  const parsed4 = parseTzif(v4);
  assert(parsed4 !== undefined, "v4 payload parses");
  assert(parsed4!.version === 52, "version byte 52 for v4");
  assert(
    tzOffsetAt(parsed4!, utcSeconds(2026, 7, 15, 12, 0, 0)) === 10800,
    "v4 summer EEST (+3h)",
  );
  assert(
    tzOffsetAt(parsed4!, utcSeconds(2026, 1, 15, 12, 0, 0)) === 7200,
    "v4 winter EET (+2h)",
  );
});
