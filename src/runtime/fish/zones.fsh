// IANA time zones in Fish: TZif v1/v2/v3 binary reader (RFC 8536), POSIX TZ footer evaluator,
// runtime zoneinfo file lookup (TZDIR / /usr/share/zoneinfo), and comptime-embedded tzdata
// fallback. Matches src/runtime/zones.c's exact semantics and exported C ABI.
import { readText } from "std:comptime";
import { readFileSync } from "std:fs";

// Sentinel returned by fsh_rt_zone_offset / tzOffsetAt when a zone name or TZif payload is invalid.
// No real UTC offset is anywhere near a billion seconds.
export const FSH_NO_ZONE: i64 = 1000000000;

// Maximum TZif file size read from disk (1 MiB); real zoneinfo files are a few kilobytes.
const MAX_ZONE_FILE_BYTES: usize = 1048576;

// Comptime-embedded IANA tzdata table (generated from the system's zoneinfo into tzdata.c).
// Lives in read-only data with no startup copy.
const EMBEDDED_TZDATA = readText("src/runtime/tzdata.c");

export type TzifTypeInfo = {
  utoff: i64;
  isDst: boolean;
  abbrIndex: u8;
};

export type TzifLeap = {
  time: i64;
  correction: i64;
};

export type PosixRuleKind = "M" | "J" | "n";

export type PosixRule = {
  kind: PosixRuleKind;
  month: i64;
  week: i64;
  day: i64;
  time: i64;
};

// Offsets are seconds east of UTC, the opposite of the POSIX TZ string's sign.
export type PosixTz = {
  std: i64;
  dst: i64;
  hasDst: boolean;
  start: PosixRule;
  end: PosixRule;
};

export type TzifData = {
  version: u8;
  transitions: i64[];
  typeIndices: u8[];
  types: TzifTypeInfo[];
  abbrs: u8[];
  leaps: TzifLeap[];
  isStd: u8[];
  isUt: u8[];
  footer: string;
};

// Howard Hinnant's days_from_civil, with month in 1..12, returning days since 1970-01-01.
export function zoneDays(y: i64, m: i64, d: i64): i64 {
  const adjY: i64 = y - (m <= 2 ? 1 : 0);
  const era: i64 = (adjY >= 0 ? adjY : adjY - 399) / 400;
  const yoe: i64 = adjY - era * 400;
  const doy: i64 = (153 * (m > 2 ? m - 3 : m + 9) + 2) / 5 + d - 1;
  return era * 146097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719468;
}

// The civil year a Unix timestamp in seconds falls in.
export function zoneYear(at: i64): i64 {
  const z: i64 = (at >= 0 ? at / 86400 : (at - 86399) / 86400) + 719468;
  const era: i64 = (z >= 0 ? z : z - 146096) / 146097;
  const doe: i64 = z - era * 146097;
  const yoe: i64 = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
  const doy: i64 = doe - (365 * yoe + yoe / 4 - yoe / 100);
  const mp: i64 = (5 * doy + 2) / 153;
  return yoe + era * 400 + (mp >= 10 ? 1 : 0);
}

function isDigitByte(c: i64): boolean {
  return c >= 48 && c <= 57;
}

function isAlphaByte(c: i64): boolean {
  return (c >= 97 && c <= 122) || (c >= 65 && c <= 90);
}

function byteAt(bytes: Ref<u8[]>, pos: i64): i64 {
  if (pos < 0 || pos >= (bytes.length as i64)) return -1;
  return bytes[pos as usize]! as i64;
}

function parseAbbr(bytes: Ref<u8[]>, start: i64): i64 {
  let p = start;
  if (byteAt(bytes, p) === 60) {
    // '<...>' quoted abbreviation
    while (p < (bytes.length as i64) && byteAt(bytes, p) !== 62) p++;
    return byteAt(bytes, p) === 62 ? p + 1 : -1;
  }
  while (isAlphaByte(byteAt(bytes, p))) p++;
  return p - start >= 3 ? p : -1;
}

type NumResult = {
  ok: boolean;
  value: i64;
  next: i64;
};

function parseNumber(bytes: Ref<u8[]>, start: i64): NumResult {
  let p = start;
  if (!isDigitByte(byteAt(bytes, p))) return { ok: false, value: 0, next: p };
  let v: i64 = 0;
  while (isDigitByte(byteAt(bytes, p)) && v < 100000) {
    v = v * 10 + (byteAt(bytes, p) - 48);
    p++;
  }
  return { ok: true, value: v, next: p };
}

// Parses [+-]h[:mm[:ss]] in seconds.
function parseHms(bytes: Ref<u8[]>, start: i64): NumResult {
  let p = start;
  let sign: i64 = 1;
  const first = byteAt(bytes, p);
  if (first === 43 || first === 45) {
    sign = first === 45 ? -1 : 1;
    p++;
  }
  const hRes = parseNumber(bytes, p);
  if (!hRes.ok) return { ok: false, value: 0, next: p };
  p = hRes.next;
  let m: i64 = 0;
  let s: i64 = 0;
  if (byteAt(bytes, p) === 58) {
    const mRes = parseNumber(bytes, p + 1);
    if (!mRes.ok) return { ok: false, value: 0, next: p };
    m = mRes.value;
    p = mRes.next;
  }
  if (byteAt(bytes, p) === 58) {
    const sRes = parseNumber(bytes, p + 1);
    if (!sRes.ok) return { ok: false, value: 0, next: p };
    s = sRes.value;
    p = sRes.next;
  }
  return { ok: true, value: sign * (hRes.value * 3600 + m * 60 + s), next: p };
}

function emptyRule(): PosixRule {
  return { kind: "M", month: 0, week: 0, day: 0, time: 7200 };
}

type RuleResult = {
  ok: boolean;
  rule: PosixRule;
  next: i64;
};

function parseDateRule(bytes: Ref<u8[]>, start: i64): RuleResult {
  let p = start;
  let kind: PosixRuleKind = "n";
  let month: i64 = 0;
  let week: i64 = 0;
  let day: i64 = 0;
  let time: i64 = 7200;
  const c = byteAt(bytes, p);
  if (c === 77) {
    // 'M' -> Mm.w.d
    kind = "M";
    const mRes = parseNumber(bytes, p + 1);
    if (!mRes.ok || byteAt(bytes, mRes.next) !== 46)
      return { ok: false, rule: emptyRule(), next: p };
    const wRes = parseNumber(bytes, mRes.next + 1);
    if (!wRes.ok || byteAt(bytes, wRes.next) !== 46)
      return { ok: false, rule: emptyRule(), next: p };
    const dRes = parseNumber(bytes, wRes.next + 1);
    if (!dRes.ok) return { ok: false, rule: emptyRule(), next: p };
    month = mRes.value;
    week = wRes.value;
    day = dRes.value;
    p = dRes.next;
    if (month < 1 || month > 12 || week < 1 || week > 5 || day > 6)
      return { ok: false, rule: emptyRule(), next: p };
  } else {
    kind = c === 74 ? "J" : "n";
    const dRes = parseNumber(bytes, kind === "J" ? p + 1 : p);
    if (!dRes.ok || dRes.value > 365 || (kind === "J" && dRes.value < 1))
      return { ok: false, rule: emptyRule(), next: p };
    day = dRes.value;
    p = dRes.next;
  }
  if (byteAt(bytes, p) === 47) {
    const tRes = parseHms(bytes, p + 1);
    if (!tRes.ok) return { ok: false, rule: emptyRule(), next: p };
    time = tRes.value;
    p = tRes.next;
  }
  return {
    ok: true,
    rule: { kind, month, week, day, time },
    next: p,
  };
}

// Parses a POSIX TZ string (such as "EST5EDT,M3.2.0,M11.1.0", "CET-1CEST,M3.5.0,M10.5.0/3",
// "UTC0", or "<+0530>-5:30") into standard/DST offsets (seconds east of UTC) and transition rules.
export function parsePosixTz(text: string): PosixTz | undefined {
  const bytes = new TextEncoder().encode(text);
  const len = bytes.length as i64;
  let p = parseAbbr(bytes, 0);
  if (p < 0) return undefined;
  const stdRes = parseHms(bytes, p);
  if (!stdRes.ok) return undefined;
  const std = -stdRes.value;
  p = stdRes.next;
  if (p === len) {
    return {
      std,
      dst: std,
      hasDst: false,
      start: emptyRule(),
      end: emptyRule(),
    };
  }
  p = parseAbbr(bytes, p);
  if (p < 0) return undefined;
  let dst = std + 3600;
  if (p < len && byteAt(bytes, p) !== 44) {
    const dstRes = parseHms(bytes, p);
    if (!dstRes.ok) return undefined;
    dst = -dstRes.value;
    p = dstRes.next;
  }
  // POSIX leaves a DST zone with no explicit rules to the implementation; match US rules.
  const ruleBytes =
    p === len ? new TextEncoder().encode(",M3.2.0,M11.1.0") : bytes;
  let rp: i64 = p === len ? 0 : p;
  const rlen = ruleBytes.length as i64;
  if (byteAt(ruleBytes, rp) !== 44) return undefined;
  const startRes = parseDateRule(ruleBytes, rp + 1);
  if (!startRes.ok || byteAt(ruleBytes, startRes.next) !== 44) return undefined;
  const endRes = parseDateRule(ruleBytes, startRes.next + 1);
  if (!endRes.ok || endRes.next !== rlen) return undefined;
  return {
    std,
    dst,
    hasDst: true,
    start: startRes.rule,
    end: endRes.rule,
  };
}

// Local seconds since 1970-01-01 when a POSIX transition rule fires in `year`.
export function posixRuleAt(rule: Ref<PosixRule>, year: i64): i64 {
  let day: i64 = 0;
  if (rule.kind === "M") {
    const first = zoneDays(year, rule.month, 1);
    // 1970-01-01 was a Thursday (4); ((first % 7) + 11) % 7 yields 0=Sun..6=Sat for all signs.
    const weekday = ((first % 7) + 11) % 7;
    const next =
      rule.month === 12
        ? zoneDays(year + 1, 1, 1)
        : zoneDays(year, rule.month + 1, 1);
    day = first + ((rule.day - weekday + 7) % 7) + (rule.week - 1) * 7;
    while (day >= next) day -= 7;
  } else if (rule.kind === "J") {
    const leap = (year % 4 === 0 && year % 100 !== 0) || year % 400 === 0;
    const leapAdj: i64 = leap && rule.day >= 60 ? 1 : 0;
    day = zoneDays(year, 1, 1) + rule.day - 1 + leapAdj;
  } else {
    day = zoneDays(year, 1, 1) + rule.day;
  }
  return day * 86400 + rule.time;
}

// Offset east of UTC in seconds for a parsed POSIX TZ at Unix timestamp `at` (seconds).
export function posixOffsetAt(posix: Ref<PosixTz>, at: i64): i64 {
  if (!posix.hasDst) return posix.std;
  const year = zoneYear(at + posix.std);
  // Daylight time starts at a standard-time wall clock and ends at a daylight-time one.
  const start = posixRuleAt(posix.start, year) - posix.std;
  const end = posixRuleAt(posix.end, year) - posix.dst;
  const inDst =
    start < end ? at >= start && at < end : !(at >= end && at < start);
  return inDst ? posix.dst : posix.std;
}

function readU32BE(bytes: Ref<u8[]>, off: usize): i64 {
  return (
    ((bytes[off]! as i64) << 24) |
    ((bytes[off + 1]! as i64) << 16) |
    ((bytes[off + 2]! as i64) << 8) |
    (bytes[off + 3]! as i64)
  );
}

function readI32BE(bytes: Ref<u8[]>, off: usize): i64 {
  const u = readU32BE(bytes, off);
  return u >= 2147483648 ? u - 4294967296 : u;
}

function readI64BE(bytes: Ref<u8[]>, off: usize): i64 {
  let v: u64 = 0;
  for (let i: usize = 0; i < 8; i++) {
    v = (v << 8) | (bytes[off + i]! as u64);
  }
  return v as i64;
}

function readSignedBE(bytes: Ref<u8[]>, off: usize, width: i64): i64 {
  return width === 8 ? readI64BE(bytes, off) : readI32BE(bytes, off);
}

// Parses a TZif v1/v2/v3/v4 binary payload (RFC 8536). For v2+ payloads, advances past the
// 32-bit v1 block and returns the 64-bit block along with any trailing POSIX TZ footer.
// Returns undefined on bad magic, truncated data, out-of-bounds counts, or invalid type indices.
export function parseTzif(bytes: Ref<u8[]>): TzifData | undefined {
  const n = bytes.length as i64;
  let h: i64 = 0;
  let width: i64 = 4;
  const topVersion: u8 = n >= 5 ? bytes[4]! : 0;

  for (let pass: i64 = 0; pass < 2; pass++) {
    if (n - h < 44) return undefined;
    const hu = h as usize;
    if (
      bytes[hu]! !== 84 ||
      bytes[hu + 1]! !== 90 ||
      bytes[hu + 2]! !== 105 ||
      bytes[hu + 3]! !== 102
    )
      return undefined;

    const isut = readU32BE(bytes, hu + 20);
    const isstd = readU32BE(bytes, hu + 24);
    const leap = readU32BE(bytes, hu + 28);
    const timecnt = readU32BE(bytes, hu + 32);
    const typecnt = readU32BE(bytes, hu + 36);
    const charcnt = readU32BE(bytes, hu + 40);

    // Guard against absurd counts and integer overflow in section offset math.
    if (
      timecnt > 1048576 ||
      typecnt > 256 ||
      charcnt > 65536 ||
      leap > 65536 ||
      isut > 256 ||
      isstd > 256
    )
      return undefined;

    const timesOff = h + 44;
    const indexOff = timesOff + timecnt * width;
    const typesOff = indexOff + timecnt;
    const charsOff = typesOff + typecnt * 6;
    const leapsOff = charsOff + charcnt;
    const isstdOff = leapsOff + leap * (width + 4);
    const isutOff = isstdOff + isstd;
    const after = isutOff + isut;
    if (after > n) return undefined;

    // A version 2+ file repeats its data with 64-bit timestamps, followed by a POSIX TZ footer.
    if (pass === 0 && topVersion >= 50) {
      h = after;
      width = 8;
      continue;
    }

    if (typecnt === 0) return undefined;

    let transitions: i64[] = [];
    for (let i: i64 = 0; i < timecnt; i++) {
      transitions.push(
        readSignedBE(bytes, (timesOff + i * width) as usize, width),
      );
    }

    let typeIndices: u8[] = [];
    for (let i: i64 = 0; i < timecnt; i++) {
      const idx = bytes[(indexOff + i) as usize]!;
      if ((idx as i64) >= typecnt) return undefined;
      typeIndices.push(idx);
    }

    let types: TzifTypeInfo[] = [];
    for (let i: i64 = 0; i < typecnt; i++) {
      const off = (typesOff + i * 6) as usize;
      const utoff = readI32BE(bytes, off);
      const isDst = bytes[off + 4]! !== 0;
      const abbrIndex = bytes[off + 5]!;
      types.push({ utoff, isDst, abbrIndex });
    }

    let abbrs: u8[] = [];
    for (let i: i64 = 0; i < charcnt; i++) {
      abbrs.push(bytes[(charsOff + i) as usize]!);
    }

    let leaps: TzifLeap[] = [];
    for (let i: i64 = 0; i < leap; i++) {
      const off = (leapsOff + i * (width + 4)) as usize;
      const time = readSignedBE(bytes, off, width);
      const correction = readI32BE(bytes, off + (width as usize));
      leaps.push({ time, correction });
    }

    let isStdArr: u8[] = [];
    for (let i: i64 = 0; i < isstd; i++) {
      isStdArr.push(bytes[(isstdOff + i) as usize]!);
    }

    let isUtArr: u8[] = [];
    for (let i: i64 = 0; i < isut; i++) {
      isUtArr.push(bytes[(isutOff + i) as usize]!);
    }

    let footer = "";
    if (width === 8 && after < n && bytes[after as usize]! === 10) {
      let close: i64 = -1;
      for (let i = after + 1; i < n; i++) {
        if (bytes[i as usize]! === 10) {
          close = i;
          break;
        }
      }
      const flen = close >= 0 ? close - (after + 1) : 0;
      if (flen > 0 && flen < 128) {
        let fbytes: u8[] = [];
        for (let i = after + 1; i < close; i++) fbytes.push(bytes[i as usize]!);
        footer = new TextDecoder().decode(fbytes);
      }
    }

    return {
      version: topVersion,
      transitions,
      typeIndices,
      types,
      abbrs,
      leaps,
      isStd: isStdArr,
      isUt: isUtArr,
      footer,
    };
  }
  return undefined;
}

// Offset east of UTC in seconds at Unix timestamp `at` from a parsed TzifData.
// Times past the last transition follow the footer's POSIX TZ string; times before the first
// transition use type 0, matching RFC 8536 and src/runtime/zones.c.
export function tzOffsetAt(data: Ref<TzifData>, at: i64): i64 {
  if (data.types.length === 0) return FSH_NO_ZONE;
  const n = data.transitions.length;
  const pastLast = n === 0 || at >= data.transitions[n - 1]!;
  if (data.footer.length > 0 && pastLast) {
    const posix = parsePosixTz(data.footer);
    if (posix !== undefined) return posixOffsetAt(posix!, at);
  }
  let typeIdx: usize = 0;
  if (n > 0 && at >= data.transitions[0]!) {
    let lo: usize = 0;
    let hi: usize = n;
    while (hi - lo > 1) {
      const mid = lo + (hi - lo) / 2;
      if (at >= data.transitions[mid]!) lo = mid;
      else hi = mid;
    }
    typeIdx = data.typeIndices[lo]! as usize;
    if (typeIdx >= data.types.length) return FSH_NO_ZONE;
  }
  return data.types[typeIdx]!.utoff;
}

// Parses raw TZif bytes and evaluates the UTC offset in seconds at `at`, or FSH_NO_ZONE.
export function tzifOffsetAt(bytes: Ref<u8[]>, at: i64): i64 {
  const parsed = parseTzif(bytes);
  if (parsed === undefined) return FSH_NO_ZONE;
  return tzOffsetAt(parsed!, at);
}

function isValidZoneByte(b: u8): boolean {
  const c = b as i64;
  return (
    isAlphaByte(c) ||
    isDigitByte(c) ||
    c === 95 || // '_'
    c === 43 || // '+'
    c === 45 || // '-'
    c === 47
  ); // '/'
}

// Validates an IANA time zone name: 1..200 ASCII bytes of [A-Za-z0-9_+-/] with no leading '/'.
// Rejecting '.' prevents '..' path traversal outside the zoneinfo directory.
export function isValidZoneName(name: string): boolean {
  const bytes = new TextEncoder().encode(name);
  const len = bytes.length as i64;
  if (len <= 0 || len > 200 || bytes[0]! === 47) return false;
  for (let i: usize = 0; i < bytes.length; i++) {
    if (!isValidZoneByte(bytes[i]!)) return false;
  }
  return true;
}

function decodeBase64Char(c: i64): i64 {
  if (c >= 65 && c <= 90) return c - 65;
  if (c >= 97 && c <= 122) return c - 97 + 26;
  if (c >= 48 && c <= 57) return c - 48 + 52;
  if (c === 43) return 62;
  if (c === 47) return 63;
  return -1;
}

function asciiLowerCode(c: i64): i64 {
  return c >= 65 && c <= 90 ? c + 32 : c;
}

// Looks up an IANA zone in the comptime-embedded tzdata table, case-insensitively.
export function embeddedZoneBytes(name: string): u8[] | undefined {
  if (!isValidZoneName(name)) return undefined;
  const tablePos = EMBEDDED_TZDATA.indexOf("fsh_tzdata[] = {\n");
  if (tablePos < 0) return undefined;

  const targetLen = name.length as i64;
  const dataLen = EMBEDDED_TZDATA.length as i64;
  let pos = tablePos + 17;
  let sym = "";

  while (pos < dataLen) {
    const q1 = EMBEDDED_TZDATA.indexOf('{"', pos);
    if (q1 < 0) break;
    const nameStart = q1 + 2;
    const q2 = EMBEDDED_TZDATA.indexOf('", ', nameStart);
    if (q2 < 0) break;
    const entryLen = q2 - nameStart;
    if (entryLen === targetLen) {
      let matched = true;
      for (let j: i64 = 0; j < targetLen; j++) {
        const a = asciiLowerCode(
          EMBEDDED_TZDATA.charCodeAt((nameStart + j) as usize) as i64,
        );
        const b = asciiLowerCode(name.charCodeAt(j as usize) as i64);
        if (a !== b) {
          matched = false;
          break;
        }
      }
      if (matched) {
        const symStart = q2 + 3;
        const closeBrace = EMBEDDED_TZDATA.indexOf("}", symStart);
        if (closeBrace < 0) return undefined;
        sym = EMBEDDED_TZDATA.slice(symStart, closeBrace);
        break;
      }
    }
    pos = q2 + 3;
  }

  if (sym === "") return undefined;
  const marker = `static const char ${sym}[] =`;
  const defPos = EMBEDDED_TZDATA.indexOf(marker);
  if (defPos < 0) return undefined;

  let p = defPos + (marker.length as i64);
  let out: u8[] = [];
  let inQuote = false;
  let acc: u64 = 0;
  let bits: u64 = 0;
  while (p < dataLen) {
    const c = EMBEDDED_TZDATA.charCodeAt(p as usize) as i64;
    p++;
    if (c === 34) {
      inQuote = !inQuote;
      continue;
    }
    if (!inQuote) {
      if (c === 59) break; // ';' ends the array initializer
      continue;
    }
    if (c === 61) break; // '=' padding
    const val = decodeBase64Char(c);
    if (val < 0) continue;
    acc = (acc << 6) | (val as u64);
    bits += 6;
    if (bits >= 8) {
      bits -= 8;
      out.push(((acc >> bits) & 255) as u8);
    }
  }
  return out.length > 0 ? out : undefined;
}

function readZoneFile(path: string): u8[] | undefined {
  try {
    const bytes = readFileSync(path);
    if (bytes.length === 0 || bytes.length >= MAX_ZONE_FILE_BYTES)
      return undefined;
    return bytes;
  } catch (_e) {
    return undefined;
  }
}

// Resolves a zone's TZif bytes from TZDIR (when set), then /usr/share/zoneinfo, then the
// comptime-embedded tzdata table.
export function resolveZoneBytes(name: string): u8[] | undefined {
  if (!isValidZoneName(name)) return undefined;
  const tzdir = process.env["TZDIR"] ?? "";
  if (tzdir.length > 0) {
    const fromEnv = readZoneFile(`${tzdir}/${name}`);
    if (fromEnv !== undefined) return fromEnv;
  }
  const fromSystem = readZoneFile(`/usr/share/zoneinfo/${name}`);
  if (fromSystem !== undefined) return fromSystem;
  return embeddedZoneBytes(name);
}

// Returns the zone's offset east of UTC in seconds at Unix timestamp `at`, or FSH_NO_ZONE.
export function zoneOffset(name: string, at: i64): i64 {
  const bytes = resolveZoneBytes(name);
  if (bytes === undefined) return FSH_NO_ZONE;
  return tzifOffsetAt(bytes!, at);
}

// Exported C ABI matching src/runtime/zones.c:
//   int64_t fsh_rt_zone_offset(const uint8_t *name, int64_t len, int64_t at);
export function fsh_rt_zone_offset(name: Ptr<u8>, len: i64, at: i64): i64 {
  if (len <= 0 || len > 200 || unsafe { name.isNull() }) return FSH_NO_ZONE;
  let bytes: u8[] = [];
  for (let i: i64 = 0; i < len; i++) {
    const b = unsafe { name.offset(i).read() };
    if (!isValidZoneByte(b)) return FSH_NO_ZONE;
    if (i === 0 && b === 47) return FSH_NO_ZONE;
    bytes.push(b);
  }
  const zone = new TextDecoder().decode(bytes);
  return zoneOffset(zone, at);
}
