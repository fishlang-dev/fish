// Named IANA time zones for schedule() and its cron next-run helpers, including DST
// spring-forward (skipped minute) and fall-back (repeated minute) behavior, unknown timezone
// refusal, and zero leaks under FISH_LEAKS=1.
import { spawnSync } from "std:child_process";
import { writeFileSync } from "std:fs";
import { join } from "std:path";
import { CompileError, formatError } from "../../src/diag.fsh";
import { build } from "../../src/main.fsh";
import { cachedSession } from "../../src/mathlib.fsh";
import { removed, same, scratch, text } from "./support.fsh";

const CRON_PROGRAM = `function nextIso(expression: string, after: i64, timezone: string | undefined): string throws TypeError {
  const cron = __cronParse(expression);
  return new Date(__cronNextIn(cron, after, timezone)).toISOString();
}

function nextTwo(expression: string, after: i64, timezone: string | undefined): string throws TypeError {
  const cron = __cronParse(expression);
  const first = __cronNextIn(cron, after, timezone);
  const second = __cronNextIn(cron, first, timezone);
  return new Date(first).toISOString() + " " + new Date(second).toISOString();
}

function main(): void throws TypeError {
  // Valid IANA zones and UTC / omitted / local.
  // 2024-01-15T00:00:00Z
  const winter: i64 = 1705276800000;
  // 2024-07-15T00:00:00Z
  const summer: i64 = 1721001600000;

  console.log("lagos:", nextTwo("0 9 * * *", winter, "Africa/Lagos"));
  console.log("utc-upper:", nextIso("0 9 * * *", winter, "UTC"));
  console.log("utc-lower:", nextIso("0 9 * * *", winter, "utc"));
  console.log("utc-default:", nextIso("0 9 * * *", winter, undefined));
  console.log("ny-winter:", nextIso("0 9 * * *", winter, "America/New_York"));
  console.log("ny-summer:", nextIso("0 9 * * *", summer, "America/New_York"));
  console.log("london-winter:", nextIso("0 9 * * *", winter, "Europe/London"));
  console.log("london-summer:", nextIso("0 9 * * *", summer, "Europe/London"));
  console.log("kolkata:", nextIso("0 9 * * *", winter, "Asia/Kolkata"));

  const now = Date.now();
  const localNext = __cronNextIn(__cronParse("0 * * * *"), now, "local");
  console.log("local-ok:", localNext > now && localNext - now <= 3600000 && localNext % 60000 === 0);

  // Unknown timezone refusal in __cronNextIn.
  let refused = "";
  try {
    __cronNextIn(__cronParse("0 9 * * *"), winter, "Mars/Olympus");
  } catch (e) {
    refused = e.message;
  }
  console.log("refused-helper:", refused.includes("Mars/Olympus"));

  // DST spring-forward in America/New_York on 2024-03-10 (02:00 EST -> 03:00 EDT at 07:00Z).
  // 2024-03-10T06:00:00Z = 01:00 EST.
  const nySpringBefore: i64 = 1710050400000;
  console.log("ny-spring-0230:", nextTwo("30 2 * * *", nySpringBefore, "America/New_York"));
  console.log("ny-spring-0200:", nextTwo("0 2 * * *", nySpringBefore, "America/New_York"));
  // Multi-month jump from summer 2023 into the March 2024 spring-forward gap.
  // 2023-06-01T00:00:00Z
  const summer2023: i64 = 1685577600000;
  console.log("ny-spring-far:", nextIso("30 2 10 3 *", summer2023, "America/New_York"));

  // DST spring-forward in Europe/London on 2024-03-31 (01:00 GMT -> 02:00 BST at 01:00Z).
  // 2024-03-31T00:00:00Z = 00:00 GMT.
  const lonSpringBefore: i64 = 1711843200000;
  console.log("london-spring-0130:", nextTwo("30 1 * * *", lonSpringBefore, "Europe/London"));

  // DST fall-back in America/New_York on 2024-11-03 (02:00 EDT -> 01:00 EST at 06:00Z).
  // 2024-11-03T04:00:00Z = 00:00 EDT.
  const nyFallBefore: i64 = 1730606400000;
  console.log("ny-fall-0130:", nextTwo("30 1 * * *", nyFallBefore, "America/New_York"));
  // Starting inside the repeated second hour (2024-11-03T06:05:00Z = 01:05 EST) must not run
  // 01:30 a second time on the same day.
  const nyFallSecondHour: i64 = 1730613900000;
  console.log("ny-fall-second:", nextIso("30 1 * * *", nyFallSecondHour, "America/New_York"));

  // DST fall-back in Europe/London on 2024-10-27 (02:00 BST -> 01:00 GMT at 01:00Z).
  // 2024-10-26T23:00:00Z = 00:00 BST.
  const lonFallBefore: i64 = 1729983600000;
  console.log("london-fall-0130:", nextTwo("30 1 * * *", lonFallBefore, "Europe/London"));
}
`;

const USER_PROGRAM = `async function job(_signal: AbortSignal): Promise<void> {}

async function main(): Promise<void> {
  const c = new AbortController();
  c.abort();

  for (const tz of ["Africa/Lagos", "UTC", "utc", "local", "America/New_York", "Europe/London"]) {
    try {
      await schedule("0 9 * * *", job, { timezone: tz, signal: c.signal });
      console.log("ok:", tz);
    } catch (e) {
      console.log("unexpected:", tz, e.message);
    }
  }

  for (const bad of ["Mars/Olympus", "", "../etc/passwd", "Not/A_Zone"]) {
    try {
      await schedule("0 9 * * *", job, { timezone: bad, signal: c.signal });
      console.log("missed:", bad);
    } catch (e) {
      console.log("rejected:", bad, e.message.includes("unknown timezone"));
    }
  }
}
`;

function compileAndRun(
  name: string,
  source: string,
  engineHook: boolean,
): { stdout: string; stderr: string; status: i64 } {
  const dir = scratch("fish-schedule-tz-");
  const file = join(dir, name + ".fsh");
  const out = join(dir, name);
  let session = cachedSession();
  session.engineHook = engineHook;
  try {
    writeFileSync(file, source);
    const _warnings = build(session, file, out);
  } catch (e) {
    removed(dir);
    assert(
      false,
      e instanceof CompileError
        ? formatError(e, file, source)
        : (e as { message: string }).message,
    );
  }
  const run = spawnSync("env", ["FISH_LEAKS=1", out]);
  const stdout = text(run.stdout);
  const stderr = text(run.stderr);
  const status = run.status ?? -1;
  removed(dir);
  return { stdout, stderr, status };
}

test(
  "cron next-run computation across IANA zones and DST transitions under FISH_LEAKS=1",
  () => {
    const res = compileAndRun("cron_tz", CRON_PROGRAM, true);
    same(String(res.status), "0", "exit status");
    same(res.stderr, "", "stderr (including FISH_LEAKS=1)");
    same(
      res.stdout,
      `lagos: 2024-01-15T08:00:00.000Z 2024-01-16T08:00:00.000Z
utc-upper: 2024-01-15T09:00:00.000Z
utc-lower: 2024-01-15T09:00:00.000Z
utc-default: 2024-01-15T09:00:00.000Z
ny-winter: 2024-01-15T14:00:00.000Z
ny-summer: 2024-07-15T13:00:00.000Z
london-winter: 2024-01-15T09:00:00.000Z
london-summer: 2024-07-15T08:00:00.000Z
kolkata: 2024-01-15T03:30:00.000Z
local-ok: true
refused-helper: true
ny-spring-0230: 2024-03-10T07:00:00.000Z 2024-03-11T06:30:00.000Z
ny-spring-0200: 2024-03-10T07:00:00.000Z 2024-03-11T06:00:00.000Z
ny-spring-far: 2024-03-10T07:00:00.000Z
london-spring-0130: 2024-03-31T01:00:00.000Z 2024-04-01T00:30:00.000Z
ny-fall-0130: 2024-11-03T05:30:00.000Z 2024-11-04T06:30:00.000Z
ny-fall-second: 2024-11-04T06:30:00.000Z
london-fall-0130: 2024-10-27T00:30:00.000Z 2024-10-28T01:30:00.000Z
`,
      "cron next-run output",
    );
  },
  { timeout: 240_000 },
);

test(
  "schedule() accepts valid IANA zones and refuses unknown ones under FISH_LEAKS=1",
  () => {
    const res = compileAndRun("schedule_tz_user", USER_PROGRAM, false);
    same(String(res.status), "0", "exit status");
    same(res.stderr, "", "stderr (including FISH_LEAKS=1)");
    same(
      res.stdout,
      `ok: Africa/Lagos
ok: UTC
ok: utc
ok: local
ok: America/New_York
ok: Europe/London
rejected: Mars/Olympus true
rejected:  true
rejected: ../etc/passwd true
rejected: Not/A_Zone true
`,
      "schedule() timezone validation output",
    );
  },
  { timeout: 240_000 },
);
