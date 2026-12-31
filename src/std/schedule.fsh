// 'timezone' is the clock the expression reads: UTC when omitted or "utc"/"UTC", "local" for the
// host's local time, or any IANA time zone name such as "Africa/Lagos".
type ScheduleOptions = { timezone?: string; signal?: AbortSignal };

// What a cron expression selects, each field indexed by value: minutes, hours, days of the month,
// months from 1 and weekdays from Sunday. The flags are whether the day-of-month and weekday
// fields began with '*'.
type __Cron = {
  minutes: boolean[];
  hours: boolean[];
  days: boolean[];
  months: boolean[];
  weekdays: boolean[];
  dayStar: boolean;
  weekdayStar: boolean;
};

// Runs 'job' at each minute a five-field cron expression selects until the signal, or with none
// the first SIGINT or SIGTERM, stops it. Each run is awaited before the next time is found, so
// runs never overlap and a time a long run covers is skipped. A run takes the signal, and one in
// progress when it stops is awaited.
async function schedule(
  expression: string,
  job: (signal: AbortSignal) => Promise<void>,
  given?: ScheduleOptions,
): Promise<void> throws TypeError {
  let options: ScheduleOptions = {};
  if (given !== null) options = given;
  const cron = __cronParse(expression);
  const zone = __cronCheckZone(options.timezone);
  const signal = options.signal;
  const stop = signal ?? shutdownSignal();
  // The time last run, so a sleep that wakes a little early can't run the same minute twice.
  let last: i64 = 0;
  while (!stop.aborted) {
    const now = Date.now();
    const next = __cronNextChecked(cron, now > last ? now : last, zone);
    try {
      await sleep(next - now, stop.clone());
    } catch (e) {
      return;
    }
    last = next;
    await job(stop.clone());
  }
}

// Validates a schedule's timezone option, returning "utc", "local", or the verified IANA name.
function __cronCheckZone(timezone: string | undefined): string throws TypeError {
  if (timezone === undefined || __dateIsUtc(timezone)) return "utc";
  if (timezone === "local") return "local";
  if (__dateZoneOffsetMaybe(timezone, 0) === undefined)
    throw new TypeError(
      'unknown timezone "' +
        timezone +
        '": expected "utc", "local", or an IANA time zone name',
    );
  return timezone;
}

// The first minute after 'after', in milliseconds since the epoch, that the expression selects,
// read in UTC or in the host's local time.
function __cronNext(cron: Ref<__Cron>, after: i64, local: boolean): i64 {
  return __cronNextChecked(cron, after, local ? "local" : "utc");
}

// The first minute after 'after', in milliseconds since the epoch, that the expression selects,
// read in UTC, the host's local time ("local"), or a named IANA time zone.
function __cronNextIn(
  cron: Ref<__Cron>,
  after: i64,
  timezone: string | undefined,
): i64 throws TypeError {
  const zone = __cronCheckZone(timezone);
  return __cronNextChecked(cron, after, zone);
}

// The first minute after 'after' that 'cron' selects in a validated timezone.
function __cronNextChecked(cron: Ref<__Cron>, after: i64, zone: string): i64 {
  if (zone === "utc") return __cronWall(cron, after);
  let cursor = after + __cronZoneOffset(zone, after);
  while (true) {
    const wall = __cronWall(cron, cursor);
    const at = __cronResolveWall(wall, zone);
    if (at > after) return at;
    cursor = wall;
  }
}

// Resolves a wall-clock minute (represented as UTC ms of that civil date and time) to its
// canonical UTC instant in 'zone':
// - Normal minute: its unique UTC instant.
// - Repeated minute (DST fall-back): its first occurrence, so the job runs once, never twice.
// - Skipped minute (DST spring-forward): the transition instant (or next valid minute after it),
//   so the job runs once at the next valid minute after the gap.
function __cronResolveWall(wall: i64, zone: string): i64 {
  const o0 = __cronZoneOffset(zone, wall);
  const t0 = wall - o0;
  const halfDay: i64 = 43200000;
  const oBefore = __cronZoneOffset(zone, t0 - halfDay);
  const oAfter = __cronZoneOffset(zone, t0 + halfDay);
  if (oBefore === oAfter) return wall - oBefore;
  const tBefore = wall - oBefore;
  const tAfter = wall - oAfter;
  const validBefore = __cronZoneOffset(zone, tBefore) === oBefore;
  const validAfter = __cronZoneOffset(zone, tAfter) === oAfter;
  if (validBefore && validAfter) return tBefore < tAfter ? tBefore : tAfter;
  if (validBefore) return tBefore;
  if (validAfter) return tAfter;
  let lo = (tAfter < tBefore ? tAfter : tBefore) / 1000;
  let hi = (tAfter < tBefore ? tBefore : tAfter) / 1000;
  const startOffset = __cronZoneOffset(zone, lo * 1000);
  while (hi - lo > 1) {
    const mid = lo + (hi - lo) / 2;
    if (__cronZoneOffset(zone, mid * 1000) === startOffset) lo = mid;
    else hi = mid;
  }
  const trans = hi * 1000;
  const rem = ((trans % 60000) + 60000) % 60000;
  return rem === 0 ? trans : trans + (60000 - rem);
}

// The timezone's offset from UTC at 'ms', both in milliseconds.
function __cronZoneOffset(zone: string, ms: i64): i64 {
  if (zone === "utc") return 0;
  if (zone === "local") return 1000 * unsafe { fsh_rt_utc_offset(ms / 1000) };
  return __dateZoneOffset(zone, ms);
}

// The first minute after 'after' that the expression selects, both read as UTC.
function __cronWall(cron: Ref<__Cron>, after: i64): i64 {
  let t = (after / 60000 + 1) * 60000;
  // Ends: parsing refused a day of the month no chosen month has.
  while (true) {
    const c = __dateCivil(t);
    if (!cron.months[(c[1] + 1) as usize] || !__cronDay(cron, c[2], c[3]))
      t = (t / 86400000 + 1) * 86400000;
    else if (!cron.hours[c[4] as usize]) t = (t / 3600000 + 1) * 3600000;
    else if (!cron.minutes[c[5] as usize]) t += 60000;
    else return t;
  }
}

// As cron: when both day fields are restricted, a day either selects is enough.
function __cronDay(cron: Ref<__Cron>, day: i64, weekday: i64): boolean {
  const byDay = cron.days[day as usize];
  const byWeekday = cron.weekdays[weekday as usize];
  return cron.dayStar || cron.weekdayStar
    ? byDay && byWeekday
    : byDay || byWeekday;
}

function __cronParse(expression: string): __Cron throws TypeError {
  const fields = expression
    .replaceAll("\t", " ")
    .split(" ")
    .filter((f) => f.length > 0);
  if (fields.length !== 5)
    throw new TypeError(
      'a cron expression has five fields, minute hour day-of-month month weekday, as in "*/5 * * * *", so "' +
        expression +
        "\" isn't one",
    );
  const minutes = __cronField(expression, fields[0], "minute", 0, 59, []);
  const hours = __cronField(expression, fields[1], "hour", 0, 23, []);
  const days = __cronField(expression, fields[2], "day-of-month", 1, 31, []);
  const months = __cronField(
    expression,
    fields[3],
    "month",
    1,
    12,
    "JAN,FEB,MAR,APR,MAY,JUN,JUL,AUG,SEP,OCT,NOV,DEC".split(","),
  );
  let weekdays = __cronField(
    expression,
    fields[4],
    "weekday",
    0,
    7,
    "SUN,MON,TUE,WED,THU,FRI,SAT".split(","),
  );
  if (weekdays[7]) weekdays[0] = true;
  const dayStar = fields[2].startsWith("*");
  const weekdayStar = fields[4].startsWith("*");
  if (!dayStar && weekdayStar) {
    let first: i64 = 1;
    while (!days[first as usize]) first++;
    const lengths = [0, 31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
    let comes = false;
    for (let m: i64 = 1; m <= 12; m++)
      if (months[m as usize] && lengths[m as usize] >= first) comes = true;
    if (!comes)
      throw new TypeError(
        'the cron expression "' +
          expression +
          '" never runs: no month it chooses has day ' +
          String(first),
      );
  }
  return { minutes, hours, days, months, weekdays, dayStar, weekdayStar };
}

// One field's values: a comma-separated list of '*', a value or a range 'a-b', each optionally
// followed by '/step'; 'a/step' runs from a to the field's end. Months and weekdays may be named.
function __cronField(
  expression: Ref<string>,
  field: string,
  what: string,
  min: i64,
  max: i64,
  names: Ref<string[]>,
): boolean[] throws TypeError {
  let out: boolean[] = new Array(max + 1).fill(false);
  for (const part of field.split(",")) {
    const slash = part.indexOf("/");
    const range = slash < 0 ? part : part.slice(0, slash);
    const step = slash < 0 ? 1 : __cronValue(part.slice(slash + 1), [], 0);
    let lo = min;
    let hi = max;
    if (range !== "*") {
      const dash = range.indexOf("-");
      lo = __cronValue(dash < 0 ? range : range.slice(0, dash), names, min);
      hi =
        dash >= 0
          ? __cronValue(range.slice(dash + 1), names, min)
          : slash >= 0
            ? max
            : lo;
    }
    if (lo < min || hi > max || lo > hi || step < 1)
      throw new TypeError(
        'in the cron expression "' +
          expression +
          '", the ' +
          what +
          " field takes values from " +
          String(min) +
          " to " +
          String(max) +
          ', so "' +
          part +
          "\" isn't one",
      );
    for (let v = lo; v <= hi; v += step) out[v as usize] = true;
  }
  return out;
}

// A field's value as a number, or as a name, the first of 'names' being 'first'; -1 for neither.
function __cronValue(text: string, names: Ref<string[]>, first: i64): i64 {
  const named = names.indexOf(text.toUpperCase());
  if (named >= 0) return named + first;
  if (text.length === 0 || text.length > 4) return -1;
  let n: i64 = 0;
  for (let i = 0; i < text.length; i++) {
    const c = text.charCodeAt(i) as i64;
    if (c < 48 || c > 57) return -1;
    n = n * 10 + c - 48;
  }
  return n;
}
