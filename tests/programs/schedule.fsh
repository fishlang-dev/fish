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
// mode: sim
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
// expect: taken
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
  console.log("taken");
}
