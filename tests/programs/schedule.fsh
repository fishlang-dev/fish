// case: schedule_next_times
// expect: */5 * * * * 2024-01-01T00:05:00.000Z 2024-01-01T00:10:00.000Z 2024-01-01T00:15:00.000Z
// expect: 0 9 * * MON-FRI 2024-01-01T09:00:00.000Z 2024-01-02T09:00:00.000Z 2024-01-03T09:00:00.000Z
// expect: 30 2 29 2 * 2024-02-29T02:30:00.000Z 2028-02-29T02:30:00.000Z 2032-02-29T02:30:00.000Z
// expect: 0 0 1,15 * 0 2024-01-07T00:00:00.000Z 2024-01-14T00:00:00.000Z 2024-01-15T00:00:00.000Z
// expect: 0 12 * JAN,mar 7 2024-01-07T12:00:00.000Z 2024-01-14T12:00:00.000Z 2024-01-21T12:00:00.000Z
// expect: 15 10-12/2 * * * 2024-01-01T10:15:00.000Z 2024-01-01T12:15:00.000Z 2024-01-02T10:15:00.000Z
// expect: 5/20 * * * * 2024-01-01T00:05:00.000Z 2024-01-01T00:25:00.000Z 2024-01-01T00:45:00.000Z
// expect: 0 0 31 * * 2024-01-31T00:00:00.000Z 2024-03-31T00:00:00.000Z 2024-05-31T00:00:00.000Z
// expect: * * * * * 2024-01-01T00:01:00.000Z 2024-01-01T00:02:00.000Z 2024-01-01T00:03:00.000Z
// expect: 0 0 * * sun 2024-01-07T00:00:00.000Z 2024-01-14T00:00:00.000Z 2024-01-21T00:00:00.000Z
function show(expression: string): void throws TypeError {
  // 2024-01-01T00:00:30Z, a Monday.
  let t: i64 = 1704067230000;
  let out = expression.replaceAll("\t", " ");
  const cron = __cronParse(expression);
  for (let i = 0; i < 3; i++) {
    t = __cronNext(cron, t, false);
    out = out + " " + new Date(t).toISOString();
  }
  console.log(out);
}
function main(): void throws TypeError {
  for (const e of ["*/5 * * * *", "0 9 * * MON-FRI", "30 2 29 2 *", "0 0 1,15 * 0", "0 12 * JAN,mar 7", "15 10-12/2 * * *", "5/20 * * * *", "0 0 31 * *", "* * * * *", "0\t0 * * sun"]) show(e);
}
// case: schedule_invalid
// expect: in the cron expression "60 * * * *", the minute field takes values from 0 to 59, so "60" isn't one
// expect: a cron expression has five fields, minute hour day-of-month month weekday, as in "*/5 * * * *", so "* * * *" isn't one
// expect: in the cron expression "0 0 0 * *", the day-of-month field takes values from 1 to 31, so "0" isn't one
// expect: in the cron expression "*/0 * * * *", the minute field takes values from 0 to 59, so "*/0" isn't one
// expect: in the cron expression "5-1 * * * *", the minute field takes values from 0 to 59, so "5-1" isn't one
// expect: in the cron expression "0 0 * * 8", the weekday field takes values from 0 to 7, so "8" isn't one
// expect: in the cron expression "0 0 * FOO *", the month field takes values from 1 to 12, so "FOO" isn't one
// expect: the cron expression "0 0 30 2 *" never runs: no month it chooses has day 30
async function job(signal: AbortSignal) {
  console.log("ran");
}
async function main() {
  for (const e of ["60 * * * *", "* * * *", "0 0 0 * *", "*/0 * * * *", "5-1 * * * *", "0 0 * * 8", "0 0 * FOO *", "0 0 30 2 *"]) {
    try {
      await schedule(e, job);
    } catch (err) {
      console.log(err.message);
    }
  }
}
// case: schedule_signal_stops
// expect: stopped
async function job(signal: AbortSignal) {
  console.log("ran");
}
async function watch(signal: AbortSignal) {
  try {
    await schedule("0 0 1 1 *", job, { signal });
    console.log("stopped");
  } catch (e) {
    console.log("not stopped:", e.message);
  }
}
async function main() {
  const c = new AbortController();
  const watching = spawn(watch(c.signal));
  await sleep(20);
  c.abort();
  await watching;
}
// case: schedule_local_time
// expect: runs on time
async function job(signal: AbortSignal) {
  console.log("ran");
}
async function main(): Promise<void> throws TypeError {
  const c = new AbortController();
  c.abort();
  try {
    await schedule("*/5 * * * *", job, { timezone: "local", signal: c.signal });
  } catch (e) {
    console.log("refused:", e.message);
  }
  const cron = __cronParse("0 * * * *");
  const now = Date.now();
  const next = __cronNext(cron, now, true);
  if (next > now && next - now <= 3600000 && next % 60000 === 0) console.log("runs on time");
}
